import 'local_node_identity.dart';

/// Symmetric cross-node routing, single-source engine node normalization, and
/// anti-echo guards for asynchronous `orchestration.child_completed` push
/// events (`TD-002a`).
///
/// Shared by every Polyglot host node (Desktop, Mobile, and future peers) so
/// every `acpd-core` instance both emits and consumes parent-wakeup callbacks
/// through one canonical implementation backed by [LocalNodeIdentity] without
/// handwritten alias tables.
abstract final class HubChildCompletionRouting {
  static String _trimmedString(Object? value) =>
      value is String ? value.trim() : '';

  static LocalNodeIdentity _resolveIdentity({
    LocalNodeIdentity? identity,
    String localNodeId = '',
    String localEngineNodeId = '',
  }) =>
      identity ??
      LocalNodeIdentity(
        localEngineNodeId: localEngineNodeId,
        pairedDeviceId: localNodeId,
      );

  /// Returns `true` when [nodeId] refers to this local node via an empty value,
  /// exact match with [LocalNodeIdentity.pairedDeviceId] ([localNodeId]), or
  /// exact match with [LocalNodeIdentity.localEngineNodeId].
  static bool isLocalNodeRef(
    String? nodeId, {
    LocalNodeIdentity? identity,
    String localNodeId = '',
    String localEngineNodeId = '',
  }) => _resolveIdentity(
    identity: identity,
    localNodeId: localNodeId,
    localEngineNodeId: localEngineNodeId,
  ).isLocal(nodeId);

  /// Resolves whether a delegated turn opts in to parent session auto-wakeup
  /// via `orchestration.child_completed`.
  ///
  /// For synchronous `waitForTurn == true` dispatches (`PLG-44`):
  /// - Without a caller-supplied [dispatchId] for First-Wins deduplication,
  ///   always returns `false` so legacy callers cannot trigger dual sync+async
  ///   wakeups even if an agent explicitly passed `notifyParentOnComplete=true`.
  /// - With a [dispatchId], defaults to `true` (unless explicitly `false`) so
  ///   synchronous timeouts seamlessly hand over to asynchronous wakeup while
  ///   fast synchronous completions are deduplicated at the caller host.
  ///
  /// For asynchronous dispatches (`waitForTurn == false`), explicit boolean
  /// arguments take precedence and parented calls default to `true`.
  static bool resolveDelegatedNotifyParentOnComplete({
    Object? explicitValue,
    String? callerSessionId,
    bool waitForTurn = false,
    String? dispatchId,
  }) {
    final hasCaller =
        callerSessionId != null && callerSessionId.trim().isNotEmpty;
    if (!hasCaller) return false;
    final hasDispatchId = dispatchId != null && dispatchId.trim().isNotEmpty;
    if (waitForTurn) {
      if (!hasDispatchId) return false;
      return explicitValue is bool ? explicitValue : true;
    }
    if (explicitValue is bool) return explicitValue;
    return true;
  }

  /// Approves and normalizes an outbound `orchestration.child_completed`
  /// payload emitted by local `acpd-core` before publishing to the Relay Hub.
  ///
  /// Returns `null` when this node is not registered as a Relay Node, has an
  /// empty [localNodeId], or the payload originated from a different remote
  /// node (preventing inbound-to-outbound echo loops).
  ///
  /// Rewrites empty or [localEngineNodeId]-matching `sourceNodeId` (and
  /// same-node `parentNodeId`) to [localNodeId] while preserving any remote
  /// `parentNodeId` verbatim.
  static Map<String, Object?>? prepareOutboundPayload({
    required Map<String, Object?> payload,
    LocalNodeIdentity? identity,
    String localNodeId = '',
    String localEngineNodeId = '',
    required bool isRegisteredAsNode,
  }) {
    final resolved = _resolveIdentity(
      identity: identity,
      localNodeId: localNodeId,
      localEngineNodeId: localEngineNodeId,
    );
    if (!isRegisteredAsNode || !resolved.isPaired) return null;

    final rawSource = _trimmedString(payload['sourceNodeId']);
    if (!resolved.isLocal(rawSource)) return null;

    final rewritten = Map<String, Object?>.of(payload);
    rewritten['sourceNodeId'] = resolved.pairedDeviceId;

    final rawParent = _trimmedString(rewritten['parentNodeId']);
    if (resolved.matchesExplicit(rawParent)) {
      rewritten['parentNodeId'] = resolved.pairedDeviceId;
    }
    return rewritten;
  }

  /// Evaluates an inbound Hub `orchestration.child_completed` payload and
  /// returns a local-engine-ready copy when this node owns the parent session.
  ///
  /// Returns `null` when:
  /// - `sourceNodeId` matches [LocalNodeIdentity.pairedDeviceId] or
  ///   [LocalNodeIdentity.localEngineNodeId] (self-echo),
  /// - `parentNodeId` names a different remote node, or
  /// - `parentNodeId` is omitted and [ownsLocalParentSession] rejects
  ///   `parentSessionId`.
  ///
  /// Normalizes `parentNodeId` to [LocalNodeIdentity.localEngineNodeId] (or
  /// strips it when empty) so embedded `acpd-core`'s `is_local_parent_node()`
  /// matches even when the engine's internal `node_id` differs from the paired
  /// Hub `deviceId`.
  static Map<String, Object?>? prepareInboundForLocalEngine({
    required Map<String, Object?> payload,
    LocalNodeIdentity? identity,
    String localNodeId = '',
    String localEngineNodeId = '',
    bool Function(String parentSessionId)? ownsLocalParentSession,
  }) {
    final resolved = _resolveIdentity(
      identity: identity,
      localNodeId: localNodeId,
      localEngineNodeId: localEngineNodeId,
    );
    final sourceNodeId = _trimmedString(payload['sourceNodeId']);
    if (resolved.matchesExplicit(sourceNodeId)) {
      return null;
    }

    final parentNodeId = _trimmedString(payload['parentNodeId']);
    final parentSessionId = _trimmedString(payload['parentSessionId']);
    if (parentSessionId.isEmpty) return null;

    final bool targetsLocalNode;
    if (parentNodeId.isNotEmpty) {
      targetsLocalNode = resolved.matchesExplicit(parentNodeId);
    } else {
      targetsLocalNode = ownsLocalParentSession?.call(parentSessionId) ?? false;
    }
    if (!targetsLocalNode) return null;

    final rewritten = Map<String, Object?>.of(payload);
    if (resolved.localEngineNodeId.isNotEmpty) {
      rewritten['parentNodeId'] = resolved.localEngineNodeId;
    } else {
      rewritten.remove('parentNodeId');
    }
    return rewritten;
  }
}
