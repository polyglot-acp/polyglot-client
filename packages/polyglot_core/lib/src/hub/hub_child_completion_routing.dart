/// Symmetric cross-node routing, single-source engine node normalization, and
/// anti-echo guards for asynchronous `orchestration.child_completed` push
/// events (`TD-002a`).
///
/// Shared by every Polyglot host node (Desktop, Mobile, and future peers) so
/// every `acpd-core` instance both emits and consumes parent-wakeup callbacks
/// through one canonical implementation without handwritten alias tables.
abstract final class HubChildCompletionRouting {
  static String _trimmedString(Object? value) =>
      value is String ? value.trim() : '';

  /// Returns `true` when [nodeId] refers to this local node via an empty value,
  /// exact match with [localNodeId], or exact match with [localEngineNodeId].
  static bool isLocalNodeRef(
    String? nodeId, {
    required String localNodeId,
    required String localEngineNodeId,
  }) {
    final cleanTarget = nodeId?.trim() ?? '';
    if (cleanTarget.isEmpty) return true;
    final cleanLocal = localNodeId.trim();
    if (cleanLocal.isNotEmpty && cleanTarget == cleanLocal) return true;
    final cleanEngine = localEngineNodeId.trim();
    return cleanEngine.isNotEmpty && cleanTarget == cleanEngine;
  }

  /// Resolves whether a delegated turn opts in to parent session auto-wakeup
  /// via `orchestration.child_completed`.
  ///
  /// Explicit boolean arguments take precedence; otherwise async delegations
  /// carrying a non-empty [callerSessionId] (`waitForTurn == false`) default to
  /// `true`, while synchronous `waitForTurn == true` or unparented calls
  /// default to `false`.
  static bool resolveDelegatedNotifyParentOnComplete({
    Object? explicitValue,
    String? callerSessionId,
    bool waitForTurn = false,
  }) {
    if (explicitValue is bool) return explicitValue;
    final hasCaller =
        callerSessionId != null && callerSessionId.trim().isNotEmpty;
    return hasCaller && !waitForTurn;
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
    required String localNodeId,
    required String localEngineNodeId,
    required bool isRegisteredAsNode,
  }) {
    final cleanLocal = localNodeId.trim();
    if (!isRegisteredAsNode || cleanLocal.isEmpty) return null;

    final cleanEngine = localEngineNodeId.trim();
    final rawSource = _trimmedString(payload['sourceNodeId']);
    final originatesLocally =
        rawSource.isEmpty ||
        rawSource == cleanLocal ||
        (cleanEngine.isNotEmpty && rawSource == cleanEngine);
    if (!originatesLocally) return null;

    final rewritten = Map<String, Object?>.of(payload);
    rewritten['sourceNodeId'] = cleanLocal;

    final rawParent = _trimmedString(rewritten['parentNodeId']);
    if (rawParent.isNotEmpty &&
        ((cleanEngine.isNotEmpty && rawParent == cleanEngine) ||
            rawParent == cleanLocal)) {
      rewritten['parentNodeId'] = cleanLocal;
    }
    return rewritten;
  }

  /// Evaluates an inbound Hub `orchestration.child_completed` payload and
  /// returns a local-engine-ready copy when this node owns the parent session.
  ///
  /// Returns `null` when:
  /// - `sourceNodeId` matches [localNodeId] or [localEngineNodeId] (self-echo),
  /// - `parentNodeId` names a different remote node, or
  /// - `parentNodeId` is omitted and [ownsLocalParentSession] rejects
  ///   `parentSessionId`.
  ///
  /// Normalizes `parentNodeId` to [localEngineNodeId] (or strips it when
  /// [localEngineNodeId] is empty) so embedded `acpd-core`'s
  /// `is_local_parent_node()` matches even when the engine's internal `node_id`
  /// differs from the paired Hub `deviceId`.
  static Map<String, Object?>? prepareInboundForLocalEngine({
    required Map<String, Object?> payload,
    required String localNodeId,
    required String localEngineNodeId,
    bool Function(String parentSessionId)? ownsLocalParentSession,
  }) {
    final cleanLocal = localNodeId.trim();
    final cleanEngine = localEngineNodeId.trim();
    final sourceNodeId = _trimmedString(payload['sourceNodeId']);
    if (sourceNodeId.isNotEmpty &&
        ((cleanEngine.isNotEmpty && sourceNodeId == cleanEngine) ||
            (cleanLocal.isNotEmpty && sourceNodeId == cleanLocal))) {
      return null;
    }

    final parentNodeId = _trimmedString(payload['parentNodeId']);
    final parentSessionId = _trimmedString(payload['parentSessionId']);
    if (parentSessionId.isEmpty) return null;

    final bool targetsLocalNode;
    if (parentNodeId.isNotEmpty) {
      targetsLocalNode =
          (cleanEngine.isNotEmpty && parentNodeId == cleanEngine) ||
          (cleanLocal.isNotEmpty && parentNodeId == cleanLocal);
    } else {
      targetsLocalNode = ownsLocalParentSession?.call(parentSessionId) ?? false;
    }
    if (!targetsLocalNode) return null;

    final rewritten = Map<String, Object?>.of(payload);
    if (cleanEngine.isNotEmpty) {
      rewritten['parentNodeId'] = cleanEngine;
    } else {
      rewritten.remove('parentNodeId');
    }
    return rewritten;
  }
}
