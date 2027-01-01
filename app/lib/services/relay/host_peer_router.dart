import 'dart:async';
import 'dart:convert';

import '../../infra/host_memory_governance.dart';
import '../../infra/hub_protocol.dart';

/// Fast-path [HubFrameChannel] extension implemented by in-process adapters
/// (such as the Desktop Relay Hub uplink) that already accept a [HubEnvelope]
/// directly without a redundant JSON decode round-trip (`PLG-41`).
abstract interface class HubEnvelopeFrameChannel implements HubFrameChannel {
  /// Sends an outbound [HubEnvelope] over this channel.
  void sendEnvelope(HubEnvelope envelope);
}

/// Lightweight [HubEnvelopeFrameChannel] adapter wrapping legacy callback-based
/// senders (the existing `HubClientTransport` Relay uplink and existing unit
/// tests) under the canonical [HubFrameChannel] contract (`PLG-41`).
final class CallbackHubFrameChannel implements HubEnvelopeFrameChannel {
  CallbackHubFrameChannel({
    required this.channelId,
    required this.kind,
    required this._sendEnvelope,
    required this._isOpen,
    this.pinnedNodeId,
    this._onClose,
    DateTime Function()? clock,
  }) : _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  @override
  final String channelId;

  @override
  final HubTransportKind kind;

  @override
  final String? pinnedNodeId;

  final void Function(HubEnvelope envelope) _sendEnvelope;
  final bool Function() _isOpen;
  final Future<void> Function([int? code, String? reason])? _onClose;
  final DateTime Function() _clock;

  final StreamController<HubEnvelope> _incomingController =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _healthController =
      StreamController<HubLinkHealth>.broadcast();
  bool _closed = false;

  @override
  bool get isOpen => !_closed && _isOpen();

  @override
  Stream<HubEnvelope> get incoming => _incomingController.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _healthController.stream;

  /// Pushes a decoded incoming [HubEnvelope] into [incoming] (useful for tests
  /// or callback bridges).
  void deliverIncoming(HubEnvelope envelope) {
    if (_closed || _incomingController.isClosed) return;
    _incomingController.add(envelope);
  }

  @override
  void sendEnvelope(HubEnvelope envelope) {
    if (!isOpen) return;
    _sendEnvelope(envelope);
  }

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {
    if (!isOpen) return;
    final byteLength = utf8.encode(encodedJson).length;
    if (maxFrameBytes > 0 && byteLength > maxFrameBytes) {
      throw HubRelayException(
        'Outbound frame ($byteLength bytes) exceeds maximum limit ($maxFrameBytes bytes).',
        code: 'payload_too_large',
      );
    }
    final decoded = jsonDecode(encodedJson);
    if (decoded is! Map) {
      throw const HubRelayException(
        'Encoded Hub frame must be a JSON object.',
        code: 'invalid_payload',
      );
    }
    final map = decoded.map((k, v) => MapEntry(k.toString(), v));
    _sendEnvelope(HubEnvelope.fromJson(map));
  }

  /// Marks this adapter closed and emits a disconnected [HubLinkHealth] event
  /// without throwing if already closed.
  Future<void> markClosed({String? reason}) async {
    if (_closed) return;
    _closed = true;
    if (!_healthController.isClosed) {
      _healthController.add(
        HubLinkHealth(
          kind: kind,
          connected: false,
          lastActivityAt: _clock(),
          failureReason: reason,
        ),
      );
      await _healthController.close();
    }
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    await _onClose?.call(code, reason);
    await markClosed(reason: reason);
  }
}

/// Snapshot metadata for a peer link currently registered in [HostPeerRouter].
final class HostPeerLinkInfo {
  const HostPeerLinkInfo({
    required this.linkId,
    required this.kind,
    required this.isOpen,
    required this.subscribedSessionCount,
    this.peerNodeId,
    this.peerDeviceId,
  });

  final String linkId;
  final HubTransportKind kind;
  final bool isOpen;
  final int subscribedSessionCount;
  final String? peerNodeId;
  final String? peerDeviceId;
}

/// Outcome returned when a link detaches from [HostPeerRouter] (`PLG-41`).
///
/// [orphanedSessionIds] contains ONLY those sessions that were subscribed by
/// [linkId] and now have zero remaining subscribers across all other active
/// links — ensuring a single link drop (such as the central Relay Hub WS)
/// never disrupts sessions still actively viewed over direct peer links.
final class HostPeerDetachResult {
  const HostPeerDetachResult({
    required this.linkId,
    required this.wasAttached,
    required this.orphanedSessionIds,
    required this.purgedCorrelationCount,
    required this.remainingActiveLinks,
  });

  final String linkId;
  final bool wasAttached;
  final Set<String> orphanedSessionIds;
  final int purgedCorrelationCount;
  final int remainingActiveLinks;
}

final class _PeerLinkEntry {
  _PeerLinkEntry({
    required this.linkId,
    required this.channel,
    required int maxSubscriptions,
    this.peerNodeId,
    this.peerDeviceId,
  }) : subscribedSessions = BoundedSet<String>(maxEntries: maxSubscriptions);

  final String linkId;
  final HubFrameChannel channel;
  final String? peerNodeId;
  final String? peerDeviceId;
  final BoundedSet<String> subscribedSessions;
  StreamSubscription<HubEnvelope>? incomingSub;
  StreamSubscription<HubLinkHealth>? healthSub;
}

/// Desktop Host multi-connection frame router (`PLG-41`).
///
/// Manages concurrent peer links (the central `polyglot-server` Relay Hub
/// uplink `'relay-hub'` alongside future `PLG-42` LAN direct peers and `PLG-43`
/// iroh P2P direct peers) behind the canonical [HubFrameChannel] contract:
/// - Tracks per-link subscribed session sets independently.
/// - Maintains a strictly bounded `(correlationId -> originLinkId)` map so
///   unicast replies (`ack`, `error`, `*.result`, correlated `session.snapshot`)
///   always return exclusively to the originating link with zero cross-link
///   leakage or orphan-request memory growth (`ADR 0015`).
/// - Multicasts `session.delta` and `session.branch.disposed` strictly to links
///   subscribed to that session, and broadcasts `approval.requested`,
///   `approval.resolved`, and `node.inventory` across all active links.
/// - Isolates link failures: detaching any single link purges ONLY that link's
///   subscriptions and pending correlation routes without touching any other
///   live link or resetting host process-level `wireSeq`.
final class HostPeerRouter implements HostMemoryParticipant {
  HostPeerRouter({
    this.onInboundEnvelope,
    this.onLinkDetached,
    this.onLog,
    this.maxPendingCorrelations = defaultMaxPendingCorrelations,
    this.maxSubscriptionsPerLink = defaultMaxSubscriptionsPerLink,
  }) : assert(maxPendingCorrelations > 0),
       assert(maxSubscriptionsPerLink > 0),
       _correlationOrigin = BoundedMap<String, String>(
         maxEntries: maxPendingCorrelations,
       );

  /// Canonical link identifier reserved for the central `polyglot-server`
  /// Relay WebSocket uplink.
  static const String relayHubLinkId = 'relay-hub';

  /// Hard memory bound on in-flight `(correlationId -> originLinkId)` unicast
  /// reply routes across all concurrent links (`ADR 0015`).
  static const int defaultMaxPendingCorrelations = 1024;

  /// Hard per-link ceiling on concurrently subscribed sessions (`ADR 0015`,
  /// aligned with `RelayHostHandler.maxRelayedSessions`).
  static const int defaultMaxSubscriptionsPerLink = 256;

  void Function(String linkId, HubEnvelope envelope)? onInboundEnvelope;
  void Function(HostPeerDetachResult result)? onLinkDetached;
  final void Function(String message)? onLog;
  final int maxPendingCorrelations;
  final int maxSubscriptionsPerLink;

  final Map<String, _PeerLinkEntry> _links = <String, _PeerLinkEntry>{};
  final BoundedMap<String, String> _correlationOrigin;
  bool _disposed = false;

  /// Number of currently attached links (open or closing).
  int get attachedLinkCount => _links.length;

  /// Number of currently attached links whose [HubFrameChannel.isOpen] is true.
  int get activeLinkCount {
    var count = 0;
    for (final entry in _links.values) {
      if (entry.channel.isOpen) count += 1;
    }
    return count;
  }

  /// Whether at least one attached link is currently open.
  bool get hasActiveLinks {
    for (final entry in _links.values) {
      if (entry.channel.isOpen) return true;
    }
    return false;
  }

  /// Whether at least one direct (`lanDirect` / `irohP2p`) link is currently
  /// attached and open.
  bool get hasActiveDirectLinks {
    for (final entry in _links.values) {
      if (entry.channel.kind.isDirect && entry.channel.isOpen) return true;
    }
    return false;
  }

  /// Whether [linkId] is currently attached and open.
  bool isLinkActive(String linkId) {
    final entry = _links[linkId];
    return entry != null && entry.channel.isOpen;
  }

  /// Number of pending unicast correlation routes currently tracked.
  int get pendingCorrelationCount => _correlationOrigin.length;

  /// Diagnostic snapshot of all currently attached links.
  List<HostPeerLinkInfo> get links => List<HostPeerLinkInfo>.unmodifiable(<HostPeerLinkInfo>[
    for (final entry in _links.values)
      HostPeerLinkInfo(
        linkId: entry.linkId,
        kind: entry.channel.kind,
        isOpen: entry.channel.isOpen,
        subscribedSessionCount: entry.subscribedSessions.length,
        peerNodeId: entry.peerNodeId,
        peerDeviceId: entry.peerDeviceId,
      ),
  ]);

  @override
  String get memoryParticipantId => 'host_peer_router';

  @override
  List<HostMemoryBudget> collectMemoryBudgets() {
    var totalSubs = 0;
    for (final entry in _links.values) {
      totalSubs += entry.subscribedSessions.length;
    }
    return <HostMemoryBudget>[
      HostMemoryBudget(metric: 'activePeerLinks', current: activeLinkCount),
      HostMemoryBudget(
        metric: 'pendingCorrelationRoutes',
        current: _correlationOrigin.length,
        maxAllowed: maxPendingCorrelations,
        evictions: _correlationOrigin.evictionCount,
      ),
      HostMemoryBudget(metric: 'totalLinkSubscriptions', current: totalSubs),
    ];
  }

  /// Attaches a [HubFrameChannel] under [linkId] (defaulting to
  /// [HubFrameChannel.channelId]).
  ///
  /// When [listenIncoming] is `true` (default for direct peer channels), the
  /// router automatically listens to `channel.incoming`, records inbound
  /// correlation IDs, forwards frames to [onInboundEnvelope], and detaches
  /// [linkId] when `channel.healthStream` reports disconnected or `incoming`
  /// closes. Set [listenIncoming] to `false` when an external driver (such as
  /// `HubClientTransport` for `'relay-hub'`) dispatches inbound frames
  /// explicitly.
  void attachLink(
    HubFrameChannel channel, {
    String? linkId,
    String? peerNodeId,
    String? peerDeviceId,
    bool listenIncoming = true,
  }) {
    if (_disposed) return;
    final effectiveId = (linkId ?? channel.channelId).trim();
    if (effectiveId.isEmpty) {
      throw ArgumentError.value(linkId, 'linkId', 'Link ID cannot be empty.');
    }

    // Replacing an existing link with the same ID cleanly cancels its prior
    // listeners and pending correlation routes without touching sibling links.
    if (_links.containsKey(effectiveId)) {
      detachLink(effectiveId, notifyCallback: false);
    }

    final entry = _PeerLinkEntry(
      linkId: effectiveId,
      channel: channel,
      maxSubscriptions: maxSubscriptionsPerLink,
      peerNodeId: peerNodeId ?? channel.pinnedNodeId,
      peerDeviceId: peerDeviceId,
    );
    _links[effectiveId] = entry;

    if (listenIncoming) {
      entry.incomingSub = channel.incoming.listen(
        (envelope) {
          if (_disposed || !identical(_links[effectiveId], entry)) return;
          recordInboundRequest(effectiveId, envelope);
          onInboundEnvelope?.call(effectiveId, envelope);
        },
        onError: (Object err) {
          onLog?.call('Peer link "$effectiveId" stream error: $err');
        },
        onDone: () {
          if (identical(_links[effectiveId], entry)) {
            detachLink(effectiveId);
          }
        },
      );
      entry.healthSub = channel.healthStream.listen(
        (health) {
          if (!health.connected && identical(_links[effectiveId], entry)) {
            detachLink(effectiveId);
          }
        },
        onDone: () {
          if (!channel.isOpen && identical(_links[effectiveId], entry)) {
            detachLink(effectiveId);
          }
        },
      );
    }
  }

  /// Detaches ONLY [linkId], cancelling its subscriptions and purging ONLY its
  /// pending unicast correlation entries without affecting any other link.
  HostPeerDetachResult detachLink(String linkId, {bool notifyCallback = true}) {
    final trimmed = linkId.trim();
    final removed = _links.remove(trimmed);
    if (removed == null) {
      return HostPeerDetachResult(
        linkId: trimmed,
        wasAttached: false,
        orphanedSessionIds: const <String>{},
        purgedCorrelationCount: 0,
        remainingActiveLinks: activeLinkCount,
      );
    }

    unawaited(removed.incomingSub?.cancel());
    removed.incomingSub = null;
    unawaited(removed.healthSub?.cancel());
    removed.healthSub = null;

    var purgedCorrs = 0;
    _correlationOrigin.removeWhere((_, origin) {
      if (origin == trimmed) {
        purgedCorrs += 1;
        return true;
      }
      return false;
    });

    final orphaned = <String>{};
    for (final sid in removed.subscribedSessions.values) {
      if (!isSessionSubscribed(sid)) {
        orphaned.add(sid);
      }
    }
    removed.subscribedSessions.clear();

    final result = HostPeerDetachResult(
      linkId: trimmed,
      wasAttached: true,
      orphanedSessionIds: Set<String>.unmodifiable(orphaned),
      purgedCorrelationCount: purgedCorrs,
      remainingActiveLinks: activeLinkCount,
    );
    if (notifyCallback && !_disposed) {
      onLinkDetached?.call(result);
    }
    return result;
  }

  /// Records `(correlationId -> linkId)` for an inbound request envelope so its
  /// unicast reply returns strictly to [linkId].
  void recordInboundRequest(String linkId, HubEnvelope envelope) {
    final trimmedLink = linkId.trim();
    if (trimmedLink.isEmpty || !_links.containsKey(trimmedLink)) return;
    final corr = _inboundCorrelationKey(envelope);
    if (corr.isEmpty) return;
    _correlationOrigin[corr] = trimmedLink;
  }

  /// Returns the currently tracked originating link ID for [correlationId], if any.
  String? originLinkForCorrelation(String correlationId) =>
      _correlationOrigin[correlationId.trim()];

  /// Marks [linkId] as subscribed to live updates for [sessionId].
  void subscribeSession(String linkId, String sessionId) {
    final trimmedSession = sessionId.trim();
    if (trimmedSession.isEmpty) return;
    final entry = _links[linkId.trim()];
    if (entry == null) return;
    entry.subscribedSessions.add(trimmedSession);
  }

  /// Removes [sessionId] from [linkId]'s subscription set.
  ///
  /// Returns `true` if at least one OTHER attached link is still subscribed to
  /// [sessionId], or `false` if [sessionId] now has zero active subscribers.
  bool unsubscribeSession(String linkId, String sessionId) {
    final trimmedSession = sessionId.trim();
    if (trimmedSession.isEmpty) return false;
    final entry = _links[linkId.trim()];
    entry?.subscribedSessions.remove(trimmedSession);
    return isSessionSubscribed(trimmedSession);
  }

  /// Removes [sessionId] from every link's subscription set (e.g. when a local
  /// session is deleted or closed on the host).
  void evictSession(String sessionId) {
    final trimmedSession = sessionId.trim();
    if (trimmedSession.isEmpty) return;
    for (final entry in _links.values) {
      entry.subscribedSessions.remove(trimmedSession);
    }
  }

  /// Whether ANY currently attached link is subscribed to [sessionId].
  bool isSessionSubscribed(String sessionId) {
    final trimmedSession = sessionId.trim();
    if (trimmedSession.isEmpty) return false;
    for (final entry in _links.values) {
      if (entry.subscribedSessions.contains(trimmedSession)) {
        return true;
      }
    }
    return false;
  }

  /// Returns the set of subscribed session IDs for [linkId].
  Set<String> subscribedSessionsForLink(String linkId) {
    final entry = _links[linkId.trim()];
    if (entry == null) return const <String>{};
    return Set<String>.unmodifiable(entry.subscribedSessions.values);
  }

  /// Returns all open link IDs currently subscribed to [sessionId].
  List<String> subscribedLinkIdsForSession(String sessionId) {
    final trimmedSession = sessionId.trim();
    if (trimmedSession.isEmpty) return const <String>[];
    final out = <String>[];
    for (final entry in _links.values) {
      if (entry.channel.isOpen &&
          entry.subscribedSessions.contains(trimmedSession)) {
        out.add(entry.linkId);
      }
    }
    return out;
  }

  /// Union of all sessions subscribed across all currently attached links.
  Set<String> get activeSubscribedSessions {
    final union = <String>{};
    for (final entry in _links.values) {
      union.addAll(entry.subscribedSessions.values);
    }
    return union;
  }

  /// Returns `true` when [envelope] is a unicast reply that MUST return only
  /// to the originating request link (`PLG-41`).
  static bool isUnicastReplyEnvelope(HubEnvelope envelope) {
    final type = envelope.type;
    if (type == HubMessageType.ack || type == HubMessageType.error) {
      return true;
    }
    if (type.endsWith('.result') || type.endsWith('.res')) {
      return true;
    }
    if (type == HubMessageType.sessionSnapshot) {
      final corr = envelope.correlationId?.trim();
      return corr != null && corr.isNotEmpty;
    }
    return false;
  }

  /// Routes an outbound host [envelope] to the exact destination link(s),
  /// returning the number of links that successfully accepted the frame.
  ///
  /// When [targetLinkId] is supplied, delivery is strictly pinned to that
  /// single link (used for targeted `fromSeq` delta replays and Relay-specific
  /// re-announcements).
  int routeOutbound(HubEnvelope envelope, {String? targetLinkId}) {
    if (_disposed || _links.isEmpty) return 0;

    final corr = envelope.correlationId?.trim() ?? '';
    final isUnicast = isUnicastReplyEnvelope(envelope);

    // 1. Explicit target link override (e.g., targeted `fromSeq` replay deltas).
    final explicitTarget = targetLinkId?.trim();
    if (explicitTarget != null && explicitTarget.isNotEmpty) {
      if (isUnicast && corr.isNotEmpty) {
        _correlationOrigin.remove(corr);
      }
      return _sendToLink(explicitTarget, envelope) ? 1 : 0;
    }

    // 2. Unicast replies (`ack`, `error`, `*.result`, correlated `session.snapshot`).
    if (isUnicast) {
      if (corr.isNotEmpty) {
        final origin = _correlationOrigin.remove(corr);
        if (origin != null) {
          return _sendToLink(origin, envelope) ? 1 : 0;
        }
        // Fail-closed on orphaned correlated replies: if the originating link
        // disconnected or its route was evicted, NEVER fall back to
        // `relayHubLinkId` (prevents cross-link reply leakage).
        return 0;
      }
      // Uncorrelated ack/error frames only may fall back to the Relay uplink.
      return _sendToLink(relayHubLinkId, envelope) ? 1 : 0;
    }

    // 3. All-active-links broadcasts (`approval.requested`, `approval.resolved`,
    //    `node.inventory`).
    if (envelope.type == HubMessageType.approvalRequested ||
        envelope.type == HubMessageType.approvalResolved ||
        envelope.type == HubMessageType.nodeInventory) {
      return _broadcastToAllActiveLinks(envelope);
    }

    // 4. Session-scoped multicasts (`session.delta`, unsolicited
    //    `session.snapshot`, `session.branch.disposed`).
    if (envelope.type == HubMessageType.sessionDelta ||
        envelope.type == HubMessageType.sessionSnapshot ||
        envelope.type == HubMessageType.sessionBranchDisposed) {
      final sessionId = _extractSessionId(envelope);
      final targets = <String>{
        if (sessionId.isNotEmpty) ...subscribedLinkIdsForSession(sessionId),
      };
      if (envelope.type == HubMessageType.sessionBranchDisposed &&
          corr.isNotEmpty) {
        final origin = _correlationOrigin.remove(corr);
        if (origin != null) {
          targets.add(origin);
        }
      }
      var delivered = 0;
      for (final linkId in targets) {
        if (_sendToLink(linkId, envelope)) delivered += 1;
      }
      return delivered;
    }

    // 5. Relay-Hub-only control/orchestration envelopes.
    if (envelope.type == HubMessageType.nodeRegister ||
        envelope.type == HubMessageType.nodeHeartbeat ||
        envelope.type == HubMessageType.orchestrationChildCompleted) {
      return _sendToLink(relayHubLinkId, envelope) ? 1 : 0;
    }

    // 6. Fallback: correlated origin if tracked, otherwise Relay Hub uplink.
    if (corr.isNotEmpty) {
      final origin = _correlationOrigin.remove(corr);
      if (origin != null) {
        return _sendToLink(origin, envelope) ? 1 : 0;
      }
    }
    return _sendToLink(relayHubLinkId, envelope) ? 1 : 0;
  }

  /// Detaches and closes attached peer links (used by `unpair()` to ensure
  /// old-tenant direct peers are severed immediately).
  Future<void> closeAllLinks({
    bool includeRelayHub = false,
    String? reason,
  }) async {
    final entries = _links.values.toList(growable: false);
    for (final entry in entries) {
      if (!includeRelayHub && entry.linkId == relayHubLinkId) continue;
      detachLink(entry.linkId);
      await _safeCloseChannel(entry.channel, reason: reason);
    }
  }

  /// Disposes all attached links' subscriptions, closes still-attached direct
  /// channels, and clears correlation state.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final entries = _links.values.toList(growable: false);
    for (final entry in entries) {
      detachLink(entry.linkId, notifyCallback: false);
      if (entry.channel.kind.isDirect) {
        unawaited(_safeCloseChannel(entry.channel, reason: 'host_disposed'));
      }
    }
    _correlationOrigin.clear();
  }

  static Future<void> _safeCloseChannel(
    HubFrameChannel channel, {
    String? reason,
  }) async {
    try {
      await channel.close(null, reason);
    } catch (_) {
      // Ignore close races during teardown.
    }
  }

  int _broadcastToAllActiveLinks(HubEnvelope envelope) {
    final ids = _links.keys.toList(growable: false);
    var delivered = 0;
    String? encodedCache;
    for (final linkId in ids) {
      final entry = _links[linkId];
      if (entry == null || !entry.channel.isOpen) continue;
      if (_sendToEntry(
        entry,
        envelope,
        getEncoded: () => encodedCache ??= jsonEncode(envelope.toJson()),
      )) {
        delivered += 1;
      }
    }
    return delivered;
  }

  bool _sendToLink(String linkId, HubEnvelope envelope) {
    final entry = _links[linkId];
    if (entry == null || !entry.channel.isOpen) return false;
    return _sendToEntry(
      entry,
      envelope,
      getEncoded: () => jsonEncode(envelope.toJson()),
    );
  }

  bool _sendToEntry(
    _PeerLinkEntry entry,
    HubEnvelope envelope, {
    required String Function() getEncoded,
  }) {
    try {
      final channel = entry.channel;
      if (channel is HubEnvelopeFrameChannel) {
        channel.sendEnvelope(envelope);
      } else {
        channel.sendEncoded(getEncoded());
      }
      return true;
    } catch (err) {
      onLog?.call(
        'Failed to deliver ${envelope.type} on peer link "${entry.linkId}": $err',
      );
      if (!entry.channel.isOpen && identical(_links[entry.linkId], entry)) {
        detachLink(entry.linkId);
      }
      return false;
    }
  }

  static String _inboundCorrelationKey(HubEnvelope envelope) {
    final corr = envelope.correlationId?.trim();
    if (corr != null && corr.isNotEmpty) return corr;
    return envelope.id.trim();
  }

  static String _extractSessionId(HubEnvelope envelope) {
    final direct = envelope.payload['sessionId'];
    if (direct is String && direct.trim().isNotEmpty) {
      return direct.trim();
    }
    final header = envelope.payload['header'];
    if (header is Map) {
      final id = header['id'];
      if (id is String && id.trim().isNotEmpty) {
        return id.trim();
      }
    }
    return '';
  }
}
