/// Canonical knowledge & taxonomy mutation conflict/rejection codes shared
/// across Primary Knowledge Authority (Desktop) and Follower (Mobile) nodes
/// (`ADR 0016`).
///
/// Centralizes [wireName], outbox retry classification ([isPermanentRejection]),
/// and MCP/HTTP status mapping ([httpStatus]) so clients never drift into
/// partial hand-written switch tables.
enum KnowledgeConflictCode {
  invalidPatch(
    'invalid_patch',
    isPermanentRejection: true,
    httpStatus: 400,
  ),
  invalidArgument(
    'invalid_argument',
    isPermanentRejection: true,
    httpStatus: 400,
  ),
  invalidRequest(
    'invalid_request',
    isPermanentRejection: true,
    httpStatus: 400,
  ),
  emptyPatch(
    'empty_patch',
    isPermanentRejection: true,
    httpStatus: 400,
  ),
  missingAnchors(
    'missing_anchors',
    isPermanentRejection: true,
    httpStatus: 400,
  ),
  emptyExcerpt(
    'empty_excerpt',
    isPermanentRejection: true,
    httpStatus: 400,
  ),
  invalidEdge(
    'invalid_edge',
    isPermanentRejection: true,
    httpStatus: 400,
  ),
  isolationBoundaryCrossed(
    'isolation_boundary_crossed',
    isPermanentRejection: true,
    httpStatus: 403,
  ),
  autoFileDisallowed(
    'auto_file_disallowed',
    isPermanentRejection: true,
    httpStatus: 403,
  ),
  cloudEmbeddingIsolatedForbidden(
    'cloud_embedding_isolated_forbidden',
    isPermanentRejection: true,
    httpStatus: 403,
  ),
  cardPinned(
    'card_pinned',
    isPermanentRejection: true,
    httpStatus: 403,
  ),
  edgeProtected(
    'edge_protected',
    isPermanentRejection: true,
    httpStatus: 403,
  ),
  patchProtected(
    'patch_protected',
    isPermanentRejection: true,
    httpStatus: 403,
  ),
  cardNotFound(
    'card_not_found',
    isPermanentRejection: true,
    httpStatus: 404,
  ),
  edgeNotFound(
    'edge_not_found',
    isPermanentRejection: true,
    httpStatus: 404,
  ),
  folderNotFound(
    'folder_not_found',
    isPermanentRejection: true,
    httpStatus: 404,
  ),
  undoSnapshotMissing(
    'undo_snapshot_missing',
    isPermanentRejection: true,
    httpStatus: 404,
  ),
  cardDeleted(
    'card_deleted',
    isPermanentRejection: true,
    httpStatus: 409,
  ),
  duplicatePatchId(
    'duplicate_patch_id',
    isPermanentRejection: true,
    httpStatus: 409,
  ),
  compactionStale(
    'compaction_stale',
    isPermanentRejection: true,
    httpStatus: 409,
  ),
  noEffectiveOps(
    'no_effective_ops',
    isPermanentRejection: true,
    httpStatus: 409,
  ),
  groundingFailed(
    'grounding_failed',
    isPermanentRejection: true,
    httpStatus: 409,
  ),
  invalidSupersedesEndpoints(
    'invalid_supersedes_endpoints',
    isPermanentRejection: true,
    httpStatus: 409,
  ),
  invalidSupersedesScope(
    'invalid_supersedes_scope',
    isPermanentRejection: true,
    httpStatus: 409,
  ),
  folderCapReached(
    'folder_cap_reached',
    isPermanentRejection: true,
    httpStatus: 409,
  ),
  activeFolderCapReached(
    'active_folder_cap_reached',
    isPermanentRejection: true,
    httpStatus: 409,
  ),
  undoRequiresPrimaryAuthority(
    'undo_requires_primary_authority',
    isPermanentRejection: false,
    httpStatus: 409,
  ),
  busy(
    'busy',
    isPermanentRejection: false,
    httpStatus: 409,
  ),
  remoteRejected(
    'remote_rejected',
    isPermanentRejection: false,
    httpStatus: 409,
  ),
  distillationFailed(
    'distillation_failed',
    isPermanentRejection: false,
    httpStatus: 500,
  ),
  invalidDistillationOutput(
    'invalid_distillation_output',
    isPermanentRejection: false,
    httpStatus: 502,
  ),
  disposed(
    'disposed',
    isPermanentRejection: false,
    httpStatus: 503,
  ),
  distillationUnavailable(
    'distillation_unavailable',
    isPermanentRejection: false,
    httpStatus: 503,
  ),
  distillationTimeout(
    'distillation_timeout',
    isPermanentRejection: false,
    httpStatus: 504,
  );

  const KnowledgeConflictCode(
    this.wireName, {
    required this.isPermanentRejection,
    required this.httpStatus,
  });

  /// Canonical snake_case `conflictCode` transmitted on the wire and MCP JSON.
  final String wireName;

  /// Whether a follower outbox should permanently drop the rejected patch
  /// rather than retrying it indefinitely on reconnect.
  final bool isPermanentRejection;

  /// Canonical HTTP status code surfaced by MCP/REST handlers for this conflict.
  final int httpStatus;

  static final Map<String, KnowledgeConflictCode> _byWireName =
      <String, KnowledgeConflictCode>{for (final v in values) v.wireName: v};

  /// Parses a wire `conflictCode` string into its canonical
  /// [KnowledgeConflictCode], or returns `null` if unknown/empty.
  static KnowledgeConflictCode? tryParse(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return _byWireName[trimmed];
  }

  /// Returns `true` when [wireCode] maps to a permanent domain rejection.
  static bool isPermanentWireCode(String? wireCode) =>
      tryParse(wireCode)?.isPermanentRejection ?? false;

  /// Resolves the canonical HTTP status code for [wireCode], falling back to
  /// [fallback] (default `400` Bad Request) when unknown or `null`.
  static int httpStatusForWireCode(String? wireCode, {int fallback = 400}) =>
      tryParse(wireCode)?.httpStatus ?? fallback;
}
