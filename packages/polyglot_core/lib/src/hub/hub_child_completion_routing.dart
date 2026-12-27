/// Symmetric cross-node routing, node-alias normalization, and anti-echo guards
/// for asynchronous `orchestration.child_completed` push events (`TD-002a`).
///
/// Shared by every Polyglot host node (Desktop, Mobile, and future peers) so
/// every `acpd-core` instance both emits and consumes parent-wakeup callbacks
/// through one canonical implementation.
abstract final class HubChildCompletionRouting {
  /// Default internal engine node aliases normalized to and from a node's
  /// paired Relay Hub `deviceId`.
  static const Set<String> defaultLocalEngineAliases = <String>{
    'acpd-local',
    'android-local',
    'local',
    '__local__',
  };

  /// Returns `true` when [nodeId] refers to this local node via an empty value,
  /// exact match with [localNodeId], or membership in [localEngineAliases].
  static bool isLocalNodeRef(
    String? nodeId, {
    required String localNodeId,
    Set<String> localEngineAliases = defaultLocalEngineAliases,
  }) {
    final cleanTarget = nodeId?.trim() ?? '';
    if (cleanTarget.isEmpty) return true;
    final cleanLocal = localNodeId.trim();
    if (cleanLocal.isNotEmpty && cleanTarget == cleanLocal) return true;
    return localEngineAliases.contains(cleanTarget);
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
  /// Rewrites local aliases in `sourceNodeId` (and same-node `parentNodeId`) to
  /// [localNodeId] while preserving any remote `parentNodeId` verbatim.
  static Map<String, Object?>? prepareOutboundPayload({
    required Map<String, Object?> payload,
    required String localNodeId,
    required bool isRegisteredAsNode,
    Set<String> localEngineAliases = defaultLocalEngineAliases,
  }) {
    final cleanLocal = localNodeId.trim();
    if (!isRegisteredAsNode || cleanLocal.isEmpty) return null;

    final rawSource = (payload['sourceNodeId'] as String?)?.trim() ?? '';
    final originatesLocally =
        rawSource.isEmpty ||
        rawSource == cleanLocal ||
        localEngineAliases.contains(rawSource);
    if (!originatesLocally) return null;

    final rewritten = Map<String, Object?>.of(payload);
    if (rawSource.isEmpty || localEngineAliases.contains(rawSource)) {
      rewritten['sourceNodeId'] = cleanLocal;
    }

    final rawParent = (rewritten['parentNodeId'] as String?)?.trim() ?? '';
    if (rawParent.isNotEmpty && localEngineAliases.contains(rawParent)) {
      rewritten['parentNodeId'] = cleanLocal;
    }
    return rewritten;
  }

  /// Evaluates an inbound Hub `orchestration.child_completed` payload and
  /// returns a local-engine-ready copy when this node owns the parent session.
  ///
  /// Returns `null` when:
  /// - `sourceNodeId` matches [localNodeId] or [localEngineAliases] (self-echo),
  /// - `parentNodeId` names a different remote node, or
  /// - `parentNodeId` is omitted and [ownsLocalParentSession] rejects
  ///   `parentSessionId`.
  ///
  /// Normalizes `parentNodeId` to [localEngineNodeId] (or strips it when
  /// [localEngineNodeId] is null/empty) so embedded `acpd-core`'s
  /// `is_local_parent_node()` matches even when the engine's internal `node_id`
  /// differs from the paired Hub `deviceId`.
  static Map<String, Object?>? prepareInboundForLocalEngine({
    required Map<String, Object?> payload,
    required String localNodeId,
    Set<String> localEngineAliases = defaultLocalEngineAliases,
    String? localEngineNodeId,
    bool Function(String parentSessionId)? ownsLocalParentSession,
  }) {
    final cleanLocal = localNodeId.trim();
    final sourceNodeId = (payload['sourceNodeId'] as String?)?.trim() ?? '';
    if (sourceNodeId.isNotEmpty &&
        (localEngineAliases.contains(sourceNodeId) ||
            (cleanLocal.isNotEmpty && sourceNodeId == cleanLocal))) {
      return null;
    }

    final parentNodeId = (payload['parentNodeId'] as String?)?.trim() ?? '';
    final parentSessionId =
        (payload['parentSessionId'] as String?)?.trim() ?? '';
    if (parentSessionId.isEmpty) return null;

    final bool targetsLocalNode;
    if (parentNodeId.isNotEmpty) {
      targetsLocalNode =
          localEngineAliases.contains(parentNodeId) ||
          (cleanLocal.isNotEmpty && parentNodeId == cleanLocal);
    } else {
      targetsLocalNode = ownsLocalParentSession?.call(parentSessionId) ?? false;
    }
    if (!targetsLocalNode) return null;

    final rewritten = Map<String, Object?>.of(payload);
    final cleanEngineNodeId = localEngineNodeId?.trim() ?? '';
    if (cleanEngineNodeId.isNotEmpty) {
      rewritten['parentNodeId'] = cleanEngineNodeId;
    } else {
      rewritten.remove('parentNodeId');
    }
    return rewritten;
  }
}
