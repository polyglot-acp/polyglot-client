import 'dart:async';
import 'dart:collection';

import 'package:meta/meta.dart';

import 'hub_transport_channel.dart';

/// Handover readiness verifier executed before atomically switching outbound
/// writes onto [candidateLink] during Make-Before-Break routing (`PLG-41`).
///
/// Typical implementations run `session.subscribe(fromSeq: ...)` over
/// [candidateLink] while [previousLink] continues carrying live traffic;
/// returning `false` (or throwing) aborts the switch with zero disruption to
/// [previousLink].
typedef HandoverVerifier = Future<bool> Function(
  String nodeId,
  HubBoundLink candidateLink,
  HubBoundLink? previousLink,
);

/// Event emitted whenever `PeerRouteCoordinator` atomically switches a peer
/// node's active outbound route (`PLG-41`).
@immutable
final class PeerRouteSwitchedEvent {
  const PeerRouteSwitchedEvent({
    required this.nodeId,
    required this.previousKind,
    required this.activeKind,
    required this.previousChannelId,
    required this.activeChannelId,
    required this.trigger,
    this.networkId,
    required this.switchedAt,
  });

  /// Peer node whose active route changed.
  final String nodeId;

  /// Previous active transport tier, or `null` when establishing the first link.
  final HubTransportKind? previousKind;

  /// Newly active transport tier.
  final HubTransportKind activeKind;

  /// Previous channel identifier, or `null` if no link was active.
  final String? previousChannelId;

  /// Newly active channel identifier.
  final String activeChannelId;

  /// Event that triggered this route transition.
  final ProbeTrigger trigger;

  /// Optional OS network scope identifier active at switch time.
  final String? networkId;

  /// UTC timestamp when the route write pointer swapped atomically.
  final DateTime switchedAt;
}

/// Event-driven multi-transport route coordinator managing per-node active
/// links, always-warm Relay WS fallback, Happy Eyeballs direct probing,
/// per-network AP-isolation negative caching, and Make-Before-Break handover
/// (`PLG-40` / `PLG-41`).
///
/// Zero background polling: route probes execute strictly in response to
/// explicit triggers ([ProbeTrigger.startup], [ProbeTrigger.networkChanged],
/// [ProbeTrigger.manual], [ProbeTrigger.failover]).
final class PeerRouteCoordinator {
  PeerRouteCoordinator({
    Iterable<HubTransportConnector> connectors = const <HubTransportConnector>[],
    this.lanProbeBudget = defaultLanProbeBudget,
    this.irohDirectBudget = defaultIrohDirectBudget,
    this.maxNegativeCacheEntries = defaultMaxNegativeCacheEntries,
    this.verifyHandover,
    this.onLog,
    DateTime Function()? clock,
    String? initialNetworkId,
  }) : assert(maxNegativeCacheEntries > 0),
       _clock = clock ?? _utcNow,
       _currentNetworkId = _normalizeNetworkId(initialNetworkId) {
    for (final connector in connectors) {
      _connectors[connector.kind] = connector;
    }
  }

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Maximum LAN direct probe wait before assuming AP isolation or subnet
  /// mismatch and falling back (`PLG-41` / `PLG-42`).
  ///
  /// Healthy local Wi-Fi RTT is `< 10 ms`; `800 ms` accommodates ARP + TCP +
  /// TLS 1.3 + Ed25519 challenge-response without stalling UX behind hotel/corp
  /// client isolation.
  static const Duration defaultLanProbeBudget = Duration(milliseconds: 800);

  /// Maximum wait for iroh P2P QUIC hole-punching Direct upgrade before
  /// settling on Relay WS fallback (`PLG-41` / `PLG-43`).
  ///
  /// Accommodates real-world cellular/CGNAT hole-punching over a remote
  /// self-hosted `iroh-relay` (relay handshake + `CallMeMaybe` + UDP punch +
  /// QUIC path validation) without keeping connections trapped on Relay WS.
  static const Duration defaultIrohDirectBudget = Duration(milliseconds: 8000);

  /// Extra outer failsafe grace added above [irohDirectBudget] when arming the
  /// coordinator timer so `IrohHubTransportConnector` finishes closing its
  /// relay-only QUIC connection and surfaces structured stage/`observedPaths`
  /// timeout diagnostics into [onLog] before the outer timer fires (`PLG-43`).
  static const Duration defaultIrohOuterTimeoutGrace = Duration(
    milliseconds: 500,
  );

  /// Memory ceiling on negative-cached `(networkId, nodeId)` AP-isolation keys
  /// (`ADR 0015`).
  static const int defaultMaxNegativeCacheEntries = 256;

  static const String _defaultNetworkScope = '__default__';

  final Map<HubTransportKind, HubTransportConnector> _connectors =
      <HubTransportKind, HubTransportConnector>{};
  final Duration lanProbeBudget;
  final Duration irohDirectBudget;
  final int maxNegativeCacheEntries;
  final HandoverVerifier? verifyHandover;
  final void Function(String message)? onLog;
  final DateTime Function() _clock;

  final Map<String, HubBoundLink> _directLinks = <String, HubBoundLink>{};
  final Map<String, StreamSubscription<HubLinkHealth>> _directHealthSubs =
      <String, StreamSubscription<HubLinkHealth>>{};
  final Map<String, int> _routeGeneration = <String, int>{};
  final LinkedHashSet<String> _lanNegativeCache = LinkedHashSet<String>();
  final Set<void Function()> _activeProbeCancelers = <void Function()>{};
  final StreamController<PeerRouteSwitchedEvent> _routeSwitches =
      StreamController<PeerRouteSwitchedEvent>.broadcast();

  HubBoundLink? _fallbackLink;
  StreamSubscription<HubLinkHealth>? _fallbackHealthSub;
  Future<HubBoundLink?>? _inflightRelayDial;
  String? _currentNetworkId;
  int _networkEpoch = 0;
  bool _disposed = false;

  /// Broadcast stream of atomic route switch events.
  Stream<PeerRouteSwitchedEvent> get routeSwitches => _routeSwitches.stream;

  /// Currently tracked OS network identifier (updated by [markNetworkChanged]).
  String? get currentNetworkId => _currentNetworkId;

  /// Active shared Relay WS fallback link, or `null` when unavailable/closed.
  HubBoundLink? get fallbackLink =>
      (_fallbackLink != null && _fallbackLink!.isOpen) ? _fallbackLink : null;

  /// Number of currently cached AP-isolation LAN negative entries.
  int get lanNegativeCacheSize => _lanNegativeCache.length;

  /// Registers or replaces a transport connector for its [HubTransportKind].
  void registerConnector(HubTransportConnector connector) {
    _connectors[connector.kind] = connector;
  }

  /// Installs or clears the shared default Relay WS fallback link.
  ///
  /// The shared fallback link is never closed when upgrading an individual node
  /// onto a direct link; it stays warm for multiplexed nodes and instant
  /// failover.
  void setFallbackLink(HubBoundLink? link) {
    if (_disposed) return;
    if (identical(_fallbackLink, link)) return;
    unawaited(_fallbackHealthSub?.cancel());
    _fallbackHealthSub = null;
    _fallbackLink = link;
    if (link != null) {
      _fallbackHealthSub = link.frameChannel.healthStream.listen(
        (health) {
          if (!health.connected && identical(_fallbackLink, link)) {
            _fallbackLink = null;
            unawaited(_fallbackHealthSub?.cancel());
            _fallbackHealthSub = null;
          }
        },
        onDone: () {
          if (identical(_fallbackLink, link)) {
            _fallbackLink = null;
            _fallbackHealthSub = null;
          }
        },
      );
    }
  }

  /// Returns the currently active open [HubBoundLink] for [nodeId], preferring
  /// a peer-pinned direct link and falling back to [fallbackLink].
  HubBoundLink? activeLinkFor(String nodeId) {
    final trimmed = nodeId.trim();
    if (trimmed.isEmpty) return fallbackLink;
    final direct = _directLinks[trimmed];
    if (direct != null && direct.isOpen) {
      return direct;
    }
    return fallbackLink;
  }

  /// Returns the active [HubTransportKind] for [nodeId], or `null` if offline.
  HubTransportKind? activeKindFor(String nodeId) => activeLinkFor(nodeId)?.kind;

  /// Returns `true` if LAN probing for [nodeId] is negatively cached under
  /// [networkId] (or [currentNetworkId] when omitted) due to prior timeout or
  /// AP-isolation failure.
  bool isLanNegativelyCached(String nodeId, {String? networkId}) {
    final trimmedNodeId = nodeId.trim();
    if (trimmedNodeId.isEmpty) return false;
    final key = _negativeCacheKey(
      networkId: networkId ?? _currentNetworkId,
      nodeId: trimmedNodeId,
    );
    return _lanNegativeCache.contains(key);
  }

  /// Records a network transition (e.g. Wi-Fi SSID change or cellular handoff),
  /// advances the internal network epoch so any in-flight probes from the
  /// previous network are invalidated, and immediately clears all AP-isolation
  /// negative cache entries so the next probe can re-evaluate LAN reachability.
  void markNetworkChanged(String? networkId) {
    _networkEpoch += 1;
    _currentNetworkId = _normalizeNetworkId(networkId);
    _lanNegativeCache.clear();
  }

  /// Runs an event-driven Happy Eyeballs probe for [candidate]:
  /// 1. Attempts `lanDirect` within [lanProbeBudget] (`800 ms`) unless
  ///    negatively cached on the current network; failure/timeout records the
  ///    AP-isolation negative cache entry.
  /// 2. Ensures `relayWs` fallback is connected if no active link exists yet.
  /// 3. Attempts `irohP2p` Direct upgrade within [irohDirectBudget] (`8000 ms`).
  ///
  /// Any direct upgrade commits strictly via Make-Before-Break [verifyHandover],
  /// leaving the existing active link uninterrupted if verification fails.
  Future<HubBoundLink?> probeRoute(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    bool bypassNegativeCache = false,
    HandoverVerifier? verifyHandover,
  }) async {
    if (_disposed) return null;
    final nodeId = candidate.nodeId.trim();
    if (nodeId.isEmpty) {
      throw ArgumentError.value(
        candidate.nodeId,
        'candidate.nodeId',
        'Cannot be empty.',
      );
    }

    final effectiveNetworkId =
        _normalizeNetworkId(candidate.networkId) ?? _currentNetworkId;
    final startNetworkEpoch = _networkEpoch;
    final gen = _bumpGeneration(nodeId);

    bool isStale() =>
        _disposed ||
        _routeGeneration[nodeId] != gen ||
        _networkEpoch != startNetworkEpoch;

    // 1. Happy Eyeballs Stage 1: LAN Direct (800 ms budget, negative-cached on failure).
    final lanConnector = _connectors[HubTransportKind.lanDirect];
    final lanCanConnect = lanConnector != null && lanConnector.canConnect(candidate);
    final lanNegCached =
        !bypassNegativeCache &&
        isLanNegativelyCached(nodeId, networkId: effectiveNetworkId);
    final lanEligible = lanCanConnect && !lanNegCached;
    if (lanConnector != null && !lanEligible) {
      onLog?.call(
        'Skipping lan_direct probe for $nodeId '
        '(trigger=${trigger.wireValue}, canConnect=$lanCanConnect, '
        'negCached=$lanNegCached, lanAddrs=${candidate.lanAddrs.length}, '
        'hasCertFp=${candidate.certFingerprint?.isNotEmpty == true})',
      );
    }

    if (lanEligible) {
      final lanLink = await _connectWithBudget(
        lanConnector,
        candidate,
        trigger: trigger,
        budget: lanProbeBudget,
      );
      if (isStale()) {
        if (lanLink != null) {
          await _safeClose(lanLink);
        }
        return activeLinkFor(nodeId);
      }
      if (lanLink != null) {
        final switched = await _commitHandover(
          nodeId: nodeId,
          expectedGeneration: gen,
          expectedNetworkEpoch: startNetworkEpoch,
          newLink: lanLink,
          trigger: trigger,
          networkId: effectiveNetworkId,
          verifyHandover: verifyHandover,
        );
        if (switched) {
          return lanLink;
        }
        onLog?.call(
          'lan_direct handover verification rejected for $nodeId '
          '(trigger=${trigger.wireValue})',
        );
        if (isStale()) {
          return activeLinkFor(nodeId);
        }
        // Handover verification failed: keep existing link (if any) intact and
        // fall through so cold-start probes can still establish Relay/iroh.
      } else {
        _recordLanNegative(networkId: effectiveNetworkId, nodeId: nodeId);
      }
    }

    // 2. Ensure default Relay WS fallback is available before longer P2P dial
    //    (single-flight across concurrent cold-start node probes).
    if (activeLinkFor(nodeId) == null) {
      final relayLink = await _ensureRelayFallback(
        candidate,
        trigger: trigger,
        expectedNetworkEpoch: startNetworkEpoch,
      );
      if (isStale()) {
        return activeLinkFor(nodeId);
      }
      if (relayLink != null && !_routeSwitches.isClosed) {
        _routeSwitches.add(
          PeerRouteSwitchedEvent(
            nodeId: nodeId,
            previousKind: null,
            activeKind: relayLink.kind,
            previousChannelId: null,
            activeChannelId: relayLink.channelId,
            trigger: trigger,
            networkId: effectiveNetworkId,
            switchedAt: _clock(),
          ),
        );
      }
    }

    // 3. Happy Eyeballs Stage 2: iroh P2P Direct upgrade (8000 ms budget).
    final irohConnector = _connectors[HubTransportKind.irohP2p];
    final currentActive = activeLinkFor(nodeId);
    final irohCanConnect =
        irohConnector != null && irohConnector.canConnect(candidate);
    final shouldProbeIroh =
        irohCanConnect &&
        (currentActive == null ||
            currentActive.kind != HubTransportKind.lanDirect);

    if (irohConnector != null && !shouldProbeIroh) {
      onLog?.call(
        'Skipping iroh_p2p probe for $nodeId '
        '(trigger=${trigger.wireValue}, canConnect=$irohCanConnect, '
        'activeKind=${currentActive?.kind.wireValue}, '
        'hasIrohId=${candidate.irohEndpointId?.isNotEmpty == true}, '
        'hasRelayUrl=${candidate.irohRelayUrl?.isNotEmpty == true})',
      );
    }

    if (shouldProbeIroh) {
      final irohLink = await _connectWithBudget(
        irohConnector,
        candidate,
        trigger: trigger,
        budget: irohDirectBudget,
        outerTimeoutGrace: defaultIrohOuterTimeoutGrace,
      );
      if (isStale()) {
        if (irohLink != null) {
          await _safeClose(irohLink);
        }
        return activeLinkFor(nodeId);
      }
      if (irohLink != null) {
        final switched = await _commitHandover(
          nodeId: nodeId,
          expectedGeneration: gen,
          expectedNetworkEpoch: startNetworkEpoch,
          newLink: irohLink,
          trigger: trigger,
          networkId: effectiveNetworkId,
          verifyHandover: verifyHandover,
        );
        if (switched) {
          return irohLink;
        }
        onLog?.call(
          'iroh_p2p handover verification rejected for $nodeId '
          '(trigger=${trigger.wireValue})',
        );
      }
    }

    return activeLinkFor(nodeId);
  }

  /// Single-flight shared Relay WS dialer preventing concurrent cold-start
  /// `probeRoute()` calls from opening and leaking duplicate Relay sockets.
  Future<HubBoundLink?> _ensureRelayFallback(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    required int expectedNetworkEpoch,
  }) async {
    final existing = fallbackLink;
    if (existing != null) return existing;

    final inflight = _inflightRelayDial;
    if (inflight != null) {
      return inflight;
    }

    final relayConnector = _connectors[HubTransportKind.relayWs];
    if (relayConnector == null || !relayConnector.canConnect(candidate)) {
      return null;
    }

    final dialFuture = () async {
      final link = await _connectWithBudget(
        relayConnector,
        candidate,
        trigger: trigger,
        budget: irohDirectBudget,
      );
      if (link == null) return null;
      if (_disposed || _networkEpoch != expectedNetworkEpoch) {
        await _safeClose(link);
        return null;
      }
      final currentFallback = fallbackLink;
      if (currentFallback != null && currentFallback.channelId != link.channelId) {
        await _safeClose(link);
        return currentFallback;
      }
      setFallbackLink(link);
      return link;
    }();

    _inflightRelayDial = dialFuture;
    try {
      return await dialFuture;
    } finally {
      if (identical(_inflightRelayDial, dialFuture)) {
        _inflightRelayDial = null;
      }
    }
  }

  /// Executes a Make-Before-Break handover onto [newLink] for [nodeId].
  ///
  /// Runs [verifyHandover] (or the coordinator's default verifier) while the
  /// existing active link remains open and serving outbound writes. Only after
  /// verification succeeds does the write route swap atomically and the old
  /// peer-pinned direct link close. If verification fails or throws, [newLink]
  /// is closed and the previous link remains completely untouched.
  Future<bool> switchToLink({
    required String nodeId,
    required HubBoundLink newLink,
    required ProbeTrigger trigger,
    String? networkId,
    HandoverVerifier? verifyHandover,
  }) async {
    final trimmed = nodeId.trim();
    if (_disposed || trimmed.isEmpty) {
      await _safeClose(newLink);
      return false;
    }
    final gen = _bumpGeneration(trimmed);
    return _commitHandover(
      nodeId: trimmed,
      expectedGeneration: gen,
      expectedNetworkEpoch: _networkEpoch,
      newLink: newLink,
      trigger: trigger,
      networkId: _normalizeNetworkId(networkId) ?? _currentNetworkId,
      verifyHandover: verifyHandover,
    );
  }

  /// Drops any peer-pinned direct link for [nodeId], failing back to
  /// [fallbackLink] if open and emitting a failover [PeerRouteSwitchedEvent].
  Future<void> clearDirectLink(
    String nodeId, {
    ProbeTrigger trigger = ProbeTrigger.failover,
    bool closeLink = true,
  }) async {
    final trimmed = nodeId.trim();
    if (trimmed.isEmpty) return;
    _bumpGeneration(trimmed);
    final oldDirect = _directLinks.remove(trimmed);
    final sub = _directHealthSubs.remove(trimmed);
    await sub?.cancel();
    if (oldDirect == null) return;

    final fallback = fallbackLink;
    if (fallback != null && !_routeSwitches.isClosed) {
      _routeSwitches.add(
        PeerRouteSwitchedEvent(
          nodeId: trimmed,
          previousKind: oldDirect.kind,
          activeKind: fallback.kind,
          previousChannelId: oldDirect.channelId,
          activeChannelId: fallback.channelId,
          trigger: trigger,
          networkId: _currentNetworkId,
          switchedAt: _clock(),
        ),
      );
    }
    if (closeLink) {
      await _safeClose(oldDirect);
    }
  }

  /// Drops all peer-pinned direct links, cancels in-flight probes, clears
  /// AP-isolation negative caches, and clears [fallbackLink] without disposing
  /// this coordinator or removing registered [HubTransportConnector]s.
  ///
  /// Used on account `unpair()` so former-tenant direct connections and route
  /// state never survive into a subsequent pairing (`PLG-41`).
  Future<void> clearAllLinks({bool closeFallbackLink = true}) async {
    if (_disposed) return;
    _networkEpoch += 1;

    final cancelers = _activeProbeCancelers.toList(growable: false);
    _activeProbeCancelers.clear();
    for (final cancel in cancelers) {
      cancel();
    }

    final subs = _directHealthSubs.values.toList(growable: false);
    _directHealthSubs.clear();
    for (final sub in subs) {
      await sub.cancel();
    }

    final directLinks = _directLinks.values.toList(growable: false);
    _directLinks.clear();
    for (final link in directLinks) {
      await _safeClose(link);
    }

    await _fallbackHealthSub?.cancel();
    _fallbackHealthSub = null;
    final fb = _fallbackLink;
    _fallbackLink = null;
    if (closeFallbackLink && fb != null) {
      await _safeClose(fb);
    }

    _lanNegativeCache.clear();
    _routeGeneration.clear();
  }

  /// Disposes all subscriptions, cancels all active probe timers, and closes
  /// peer-pinned direct links.
  Future<void> dispose({bool closeFallbackLink = false}) async {
    if (_disposed) return;
    _disposed = true;

    final cancelers = _activeProbeCancelers.toList(growable: false);
    _activeProbeCancelers.clear();
    for (final cancel in cancelers) {
      cancel();
    }

    final subs = _directHealthSubs.values.toList(growable: false);
    _directHealthSubs.clear();
    for (final sub in subs) {
      await sub.cancel();
    }

    final directLinks = _directLinks.values.toList(growable: false);
    _directLinks.clear();
    for (final link in directLinks) {
      await _safeClose(link);
    }

    await _fallbackHealthSub?.cancel();
    _fallbackHealthSub = null;
    final fb = _fallbackLink;
    _fallbackLink = null;
    if (closeFallbackLink && fb != null) {
      await _safeClose(fb);
    }

    _lanNegativeCache.clear();
    _routeGeneration.clear();
    if (!_routeSwitches.isClosed) {
      await _routeSwitches.close();
    }
  }

  Future<bool> _commitHandover({
    required String nodeId,
    required int expectedGeneration,
    required int expectedNetworkEpoch,
    required HubBoundLink newLink,
    required ProbeTrigger trigger,
    required String? networkId,
    required HandoverVerifier? verifyHandover,
  }) async {
    bool invalidated() =>
        _disposed ||
        !newLink.isOpen ||
        _routeGeneration[nodeId] != expectedGeneration ||
        _networkEpoch != expectedNetworkEpoch;

    if (invalidated()) {
      await _safeClose(newLink);
      return false;
    }

    final previousAtStart = activeLinkFor(nodeId);
    final verifier = verifyHandover ?? this.verifyHandover;
    if (verifier != null) {
      var verified = false;
      try {
        verified = await verifier(nodeId, newLink, previousAtStart);
      } catch (_) {
        verified = false;
      }
      if (!verified) {
        await _safeClose(newLink);
        return false;
      }
    }

    if (invalidated()) {
      await _safeClose(newLink);
      return false;
    }

    final previousActive = activeLinkFor(nodeId);
    final previousDirect = _directLinks[nodeId];
    HubBoundLink? replacedFallback;

    // Atomic route write pointer swap.
    if (newLink.kind == HubTransportKind.relayWs) {
      _directLinks.remove(nodeId);
      final oldSub = _directHealthSubs.remove(nodeId);
      if (oldSub != null) {
        unawaited(oldSub.cancel());
      }
      final existingFallback = _fallbackLink;
      if (existingFallback != null &&
          existingFallback.channelId != newLink.channelId) {
        replacedFallback = existingFallback;
      }
      setFallbackLink(newLink);
    } else {
      final oldSub = _directHealthSubs.remove(nodeId);
      if (oldSub != null) {
        unawaited(oldSub.cancel());
      }
      _directLinks[nodeId] = newLink;
      _watchDirectLinkHealth(nodeId, newLink);
    }

    if (!_routeSwitches.isClosed) {
      _routeSwitches.add(
        PeerRouteSwitchedEvent(
          nodeId: nodeId,
          previousKind: previousActive?.kind,
          activeKind: newLink.kind,
          previousChannelId: previousActive?.channelId,
          activeChannelId: newLink.channelId,
          trigger: trigger,
          networkId: networkId,
          switchedAt: _clock(),
        ),
      );
    }

    // Close replaced peer-pinned direct link ONLY after the new route is active.
    // Never close the shared Relay WS fallback when upgrading to a direct link.
    if (previousDirect != null &&
        previousDirect.channelId != newLink.channelId) {
      await _safeClose(previousDirect);
    }
    if (replacedFallback != null) {
      await _safeClose(replacedFallback);
    }
    return true;
  }

  void _watchDirectLinkHealth(String nodeId, HubBoundLink link) {
    _directHealthSubs[nodeId] = link.frameChannel.healthStream.listen(
      (health) {
        if (!health.connected && identical(_directLinks[nodeId], link)) {
          _handleDirectLinkLost(nodeId, link);
        }
      },
      onDone: () {
        if (identical(_directLinks[nodeId], link)) {
          _handleDirectLinkLost(nodeId, link);
        }
      },
    );
  }

  void _handleDirectLinkLost(String nodeId, HubBoundLink lostLink) {
    if (_disposed || !identical(_directLinks[nodeId], lostLink)) return;
    _directLinks.remove(nodeId);
    final sub = _directHealthSubs.remove(nodeId);
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final fallback = fallbackLink;
    if (fallback != null && !_routeSwitches.isClosed) {
      _routeSwitches.add(
        PeerRouteSwitchedEvent(
          nodeId: nodeId,
          previousKind: lostLink.kind,
          activeKind: fallback.kind,
          previousChannelId: lostLink.channelId,
          activeChannelId: fallback.channelId,
          trigger: ProbeTrigger.failover,
          networkId: _currentNetworkId,
          switchedAt: _clock(),
        ),
      );
    }
  }

  Future<HubBoundLink?> _connectWithBudget(
    HubTransportConnector connector,
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    required Duration budget,
    Duration outerTimeoutGrace = Duration.zero,
  }) {
    final completer = Completer<HubBoundLink?>();
    var settled = false;
    Timer? timer;
    late final void Function() cancelProbe;
    final outerTimeout = budget + outerTimeoutGrace;

    void finish(HubBoundLink? link) {
      if (settled) {
        if (link != null) {
          unawaited(_safeClose(link));
        }
        return;
      }
      settled = true;
      _activeProbeCancelers.remove(cancelProbe);
      timer?.cancel();
      completer.complete(link);
    }

    cancelProbe = () {
      if (!settled) {
        onLog?.call(
          '${connector.kind.wireValue} probe timed out after '
          '${outerTimeout.inMilliseconds} ms for ${candidate.nodeId} '
          '(trigger=${trigger.wireValue})',
        );
      }
      finish(null);
    };
    _activeProbeCancelers.add(cancelProbe);
    timer = Timer(outerTimeout, cancelProbe);

    Future<HubBoundLink>.sync(
      () => connector.connect(candidate, trigger: trigger, timeout: budget),
    ).then<void>(
      (link) => finish(link),
      onError: (Object err, StackTrace _) {
        if (!settled) {
          onLog?.call(
            '${connector.kind.wireValue} probe failed for ${candidate.nodeId} '
            '(trigger=${trigger.wireValue}): $err',
          );
        }
        finish(null);
      },
    );

    return completer.future;
  }

  int _bumpGeneration(String nodeId) {
    final next = (_routeGeneration[nodeId] ?? 0) + 1;
    _routeGeneration[nodeId] = next;
    return next;
  }

  void _recordLanNegative({required String? networkId, required String nodeId}) {
    final key = _negativeCacheKey(networkId: networkId, nodeId: nodeId);
    _lanNegativeCache.remove(key);
    _lanNegativeCache.add(key);
    while (_lanNegativeCache.length > maxNegativeCacheEntries) {
      _lanNegativeCache.remove(_lanNegativeCache.first);
    }
  }

  static String _negativeCacheKey({
    required String? networkId,
    required String nodeId,
  }) => '${_normalizeNetworkId(networkId) ?? _defaultNetworkScope}|$nodeId';

  static String? _normalizeNetworkId(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static Future<void> _safeClose(HubBoundLink link) async {
    try {
      await link.close();
    } catch (_) {
      // Ignore transport close races during teardown or late-probe cleanup.
    }
  }
}
