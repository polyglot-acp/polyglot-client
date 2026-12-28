import 'package:meta/meta.dart';

import 'knowledge_conflict_code.dart';

/// Canonical wire protocol version for ADR 0016 knowledge envelopes.
const int knowledgeSchemaVersion = 1;

/// Default environment scope for Stage 2 [KnowledgeCard] and [KnowledgeEdge] records.
const String defaultKnowledgeScope = 'global';

/// Normalizes a card or edge environment scope (e.g. `'windows-localhost'`,
/// `'android-proot'`, `'global'`). Blank or null values fall back to
/// [defaultKnowledgeScope].
String normalizeKnowledgeScope(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    return defaultKnowledgeScope;
  }
  return trimmed;
}

/// Returns `true` when two card/edge environment scopes match case-insensitively
/// after normalization (used by Anti-False-Supersede in `ADR 0016 §3.2`).
bool areKnowledgeScopesCompatible(String scopeA, String scopeB) {
  return normalizeKnowledgeScope(scopeA).toLowerCase() ==
      normalizeKnowledgeScope(scopeB).toLowerCase();
}

/// Canonical message types for stateless C2C knowledge relay over Hub Protocol v1.
abstract final class KnowledgeMessageType {
  static const String snapshotReq = 'knowledge.snapshot.req';
  static const String snapshotRes = 'knowledge.snapshot.res';
  static const String patchesReq = 'knowledge.patches.req';
  static const String patchesRes = 'knowledge.patches.res';
  static const String patchCommitReq = 'knowledge.patch.commit.req';
  static const String patchCommitRes = 'knowledge.patch.commit.res';
  static const String changed = 'knowledge.changed';

  static const List<String> all = <String>[
    snapshotReq,
    snapshotRes,
    patchesReq,
    patchesRes,
    patchCommitReq,
    patchCommitRes,
    changed,
  ];
}

/// Cross-session context visibility scope for a [TopicFolder].
enum FolderScope {
  isolated('isolated'),
  personalMesh('personalMesh');

  const FolderScope(this.wireValue);
  final String wireValue;

  static FolderScope fromWire(String? value) {
    return switch (value) {
      'personalMesh' => FolderScope.personalMesh,
      _ => FolderScope.isolated,
    };
  }
}

/// Lifecycle retention tier for a [TopicFolder].
enum RetentionState {
  active('active'),
  parked('parked'),
  archived('archived');

  const RetentionState(this.wireValue);
  final String wireValue;

  static RetentionState fromWire(String? value) {
    return switch (value) {
      'parked' => RetentionState.parked,
      'archived' => RetentionState.archived,
      _ => RetentionState.active,
    };
  }
}

/// Lifecycle status for a canonical [TagEntry].
enum TagStatus {
  active('active'),
  pruned('pruned');

  const TagStatus(this.wireValue);
  final String wireValue;

  static TagStatus fromWire(String? value) {
    return value == 'pruned' ? TagStatus.pruned : TagStatus.active;
  }
}

/// Provenance actor class for curation authority resolution (`user` outranks `agent`/`librarian`).
enum CurationActor {
  user('user'),
  agent('agent'),
  librarian('librarian');

  const CurationActor(this.wireValue);
  final String wireValue;

  bool get isHuman => this == CurationActor.user;

  static CurationActor fromWire(String? value) {
    return switch (value) {
      'user' => CurationActor.user,
      'librarian' => CurationActor.librarian,
      _ => CurationActor.agent,
    };
  }
}

/// Stage 2 card classification distinguishing atomic distilled insights from
/// synthesized Maps of Content (`Auto-MOC`, `ADR 0016 Stage 2`).
enum KnowledgeCardKind {
  atomic('atomic'),
  moc('moc');

  const KnowledgeCardKind(this.wireValue);
  final String wireValue;

  static KnowledgeCardKind fromWire(String? value) {
    return value == 'moc' ? KnowledgeCardKind.moc : KnowledgeCardKind.atomic;
  }
}

/// Stage 2 typed graph edge kinds shared on the unified substrate.
enum KnowledgeEdgeKind {
  belongsToMoc('belongs_to_moc'),
  relatedTo('related_to'),
  supersedes('supersedes'),
  contradicts('contradicts');

  const KnowledgeEdgeKind(this.wireValue);
  final String wireValue;

  static KnowledgeEdgeKind fromWire(String? value) {
    return switch (value) {
      'belongs_to_moc' => KnowledgeEdgeKind.belongsToMoc,
      'supersedes' => KnowledgeEdgeKind.supersedes,
      'contradicts' => KnowledgeEdgeKind.contradicts,
      _ => KnowledgeEdgeKind.relatedTo,
    };
  }
}

/// Stage 2 alias for [KnowledgeEdgeKind] matching ADR 0016 Stage 2 naming.
typedef KnowledgeEdgeType = KnowledgeEdgeKind;

/// Exact coordinate back to an originating session (and optional transcript entry).
@immutable
class SourceAnchor {
  const SourceAnchor({
    required this.nodeId,
    required this.sessionId,
    this.entryId,
  });

  final String nodeId;
  final String sessionId;
  final String? entryId;

  /// Canonical key for a session-level anchor (`nodeId::sessionId`).
  String get sessionKey => '$nodeId::$sessionId';

  /// Canonical key including optional entry granularity.
  String get fullKey =>
      entryId == null || entryId!.isEmpty ? sessionKey : '$sessionKey::$entryId';

  Map<String, Object?> toJson() => <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'entryId': entryId,
      };

  factory SourceAnchor.fromJson(Map<String, Object?> json) {
    return SourceAnchor(
      nodeId: (json['nodeId'] as String?) ?? '',
      sessionId: (json['sessionId'] as String?) ?? '',
      entryId: json['entryId'] as String?,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SourceAnchor &&
          nodeId == other.nodeId &&
          sessionId == other.sessionId &&
          entryId == other.entryId;

  @override
  int get hashCode => Object.hash(nodeId, sessionId, entryId);
}

/// Explicit cross-session policy attached to a [TopicFolder].
@immutable
class FolderPolicy {
  const FolderPolicy({
    this.scope = FolderScope.isolated,
    this.retention = RetentionState.active,
    this.autoFile = true,
    this.radarEligible = false,
  });

  final FolderScope scope;
  final RetentionState retention;
  final bool autoFile;
  final bool radarEligible;

  bool get allowsRadarSharing =>
      scope == FolderScope.personalMesh &&
      radarEligible &&
      retention != RetentionState.archived;

  FolderPolicy copyWith({
    FolderScope? scope,
    RetentionState? retention,
    bool? autoFile,
    bool? radarEligible,
  }) {
    return FolderPolicy(
      scope: scope ?? this.scope,
      retention: retention ?? this.retention,
      autoFile: autoFile ?? this.autoFile,
      radarEligible: radarEligible ?? this.radarEligible,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'scope': scope.wireValue,
        'retention': retention.wireValue,
        'autoFile': autoFile,
        'radarEligible': radarEligible,
      };

  factory FolderPolicy.fromJson(Map<String, Object?> json) {
    return FolderPolicy(
      scope: FolderScope.fromWire(json['scope'] as String?),
      retention: RetentionState.fromWire(json['retention'] as String?),
      autoFile: (json['autoFile'] as bool?) ?? true,
      radarEligible: (json['radarEligible'] as bool?) ?? false,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FolderPolicy &&
          scope == other.scope &&
          retention == other.retention &&
          autoFile == other.autoFile &&
          radarEligible == other.radarEligible;

  @override
  int get hashCode => Object.hash(scope, retention, autoFile, radarEligible);
}

/// Logical topic folder decoupled from filesystem project/worktree paths.
@immutable
class TopicFolder {
  const TopicFolder({
    required this.id,
    required this.name,
    this.icon,
    this.colorToken,
    required this.policy,
    this.anchorTags = const <String>[],
    this.userPinned = false,
    this.sortOrder = 0,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.archivedAtMs,
  });

  final String id;
  final String name;
  final String? icon;
  final String? colorToken;
  final FolderPolicy policy;
  final List<String> anchorTags;
  final bool userPinned;
  final int sortOrder;
  final int createdAtMs;
  final int updatedAtMs;
  final int? archivedAtMs;

  bool get isArchived =>
      archivedAtMs != null || policy.retention == RetentionState.archived;

  TopicFolder copyWith({
    String? name,
    Object? icon = _sentinel,
    Object? colorToken = _sentinel,
    FolderPolicy? policy,
    List<String>? anchorTags,
    bool? userPinned,
    int? sortOrder,
    int? updatedAtMs,
    Object? archivedAtMs = _sentinel,
  }) {
    return TopicFolder(
      id: id,
      name: name ?? this.name,
      icon: identical(icon, _sentinel) ? this.icon : icon as String?,
      colorToken: identical(colorToken, _sentinel)
          ? this.colorToken
          : colorToken as String?,
      policy: policy ?? this.policy,
      anchorTags: anchorTags ?? this.anchorTags,
      userPinned: userPinned ?? this.userPinned,
      sortOrder: sortOrder ?? this.sortOrder,
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      archivedAtMs: identical(archivedAtMs, _sentinel)
          ? this.archivedAtMs
          : archivedAtMs as int?,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'icon': icon,
        'colorToken': colorToken,
        'policy': policy.toJson(),
        'anchorTags': anchorTags,
        'userPinned': userPinned,
        'sortOrder': sortOrder,
        'createdAtMs': createdAtMs,
        'updatedAtMs': updatedAtMs,
        'archivedAtMs': archivedAtMs,
      };

  factory TopicFolder.fromJson(Map<String, Object?> json) {
    return TopicFolder(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      icon: json['icon'] as String?,
      colorToken: json['colorToken'] as String?,
      policy: FolderPolicy.fromJson(
        (json['policy'] as Map<Object?, Object?>?)?.cast<String, Object?>() ??
            const <String, Object?>{},
      ),
      anchorTags: ((json['anchorTags'] as List<Object?>?) ?? const <Object?>[])
          .whereType<String>()
          .toList(growable: false),
      userPinned: (json['userPinned'] as bool?) ?? false,
      sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      archivedAtMs: (json['archivedAtMs'] as num?)?.toInt(),
    );
  }
}

/// Canonical low-cardinality tag entry.
@immutable
class TagEntry {
  const TagEntry({
    required this.id,
    required this.canonicalName,
    this.usageCount = 0,
    required this.lastUsedAtMs,
    this.status = TagStatus.active,
  });

  final String id;
  final String canonicalName;
  final int usageCount;
  final int lastUsedAtMs;
  final TagStatus status;

  TagEntry copyWith({
    String? canonicalName,
    int? usageCount,
    int? lastUsedAtMs,
    TagStatus? status,
  }) {
    return TagEntry(
      id: id,
      canonicalName: canonicalName ?? this.canonicalName,
      usageCount: usageCount ?? this.usageCount,
      lastUsedAtMs: lastUsedAtMs ?? this.lastUsedAtMs,
      status: status ?? this.status,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'canonicalName': canonicalName,
        'usageCount': usageCount,
        'lastUsedAtMs': lastUsedAtMs,
        'status': status.wireValue,
      };

  factory TagEntry.fromJson(Map<String, Object?> json) {
    return TagEntry(
      id: (json['id'] as String?) ?? '',
      canonicalName: (json['canonicalName'] as String?) ?? '',
      usageCount: (json['usageCount'] as num?)?.toInt() ?? 0,
      lastUsedAtMs: (json['lastUsedAtMs'] as num?)?.toInt() ?? 0,
      status: TagStatus.fromWire(json['status'] as String?),
    );
  }
}

/// Synonym alias mapping normalized input strings transparently to a canonical tag ID.
@immutable
class TagAlias {
  const TagAlias({
    required this.aliasNormalized,
    required this.canonicalTagId,
    required this.createdAtMs,
    this.reason,
  });

  final String aliasNormalized;
  final String canonicalTagId;
  final int createdAtMs;
  final String? reason;

  Map<String, Object?> toJson() => <String, Object?>{
        'aliasNormalized': aliasNormalized,
        'canonicalTagId': canonicalTagId,
        'createdAtMs': createdAtMs,
        'reason': reason,
      };

  factory TagAlias.fromJson(Map<String, Object?> json) {
    return TagAlias(
      aliasNormalized: (json['aliasNormalized'] as String?) ?? '',
      canonicalTagId: (json['canonicalTagId'] as String?) ?? '',
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      reason: json['reason'] as String?,
    );
  }
}

/// Cross-node session taxonomy overlay stored in the decoupled knowledge DB.
@immutable
class SessionOverlay {
  const SessionOverlay({
    required this.anchor,
    this.folderId,
    this.topicTags = const <String>[],
    this.digestSummary,
    this.userPinned = false,
    this.updatedBy = CurationActor.agent,
    required this.updatedAtMs,
  });

  final SourceAnchor anchor;
  final String? folderId;
  final List<String> topicTags;
  final String? digestSummary;
  final bool userPinned;
  final CurationActor updatedBy;
  final int updatedAtMs;

  SessionOverlay copyWith({
    Object? folderId = _sentinel,
    List<String>? topicTags,
    Object? digestSummary = _sentinel,
    bool? userPinned,
    CurationActor? updatedBy,
    int? updatedAtMs,
  }) {
    return SessionOverlay(
      anchor: anchor,
      folderId:
          identical(folderId, _sentinel) ? this.folderId : folderId as String?,
      topicTags: topicTags ?? this.topicTags,
      digestSummary: identical(digestSummary, _sentinel)
          ? this.digestSummary
          : digestSummary as String?,
      userPinned: userPinned ?? this.userPinned,
      updatedBy: updatedBy ?? this.updatedBy,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'anchor': anchor.toJson(),
        'folderId': folderId,
        'topicTags': topicTags,
        'digestSummary': digestSummary,
        'userPinned': userPinned,
        'updatedBy': updatedBy.wireValue,
        'updatedAtMs': updatedAtMs,
      };

  factory SessionOverlay.fromJson(Map<String, Object?> json) {
    return SessionOverlay(
      anchor: SourceAnchor.fromJson(
        (json['anchor'] as Map<Object?, Object?>?)?.cast<String, Object?>() ??
            const <String, Object?>{},
      ),
      folderId: json['folderId'] as String?,
      topicTags: ((json['topicTags'] as List<Object?>?) ?? const <Object?>[])
          .whereType<String>()
          .toList(growable: false),
      digestSummary: json['digestSummary'] as String?,
      userPinned: (json['userPinned'] as bool?) ?? false,
      updatedBy: CurationActor.fromWire(json['updatedBy'] as String?),
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Stage 2 Wave 4B Knowledge Card (atomic insight or Auto-MOC hub) anchored
/// back to originating sessions (`ADR 0016 Stage 2`).
@immutable
class KnowledgeCard {
  const KnowledgeCard({
    required this.id,
    this.folderId,
    this.kind = KnowledgeCardKind.atomic,
    required this.title,
    required this.summary,
    this.entities = const <String>[],
    this.topicTags = const <String>[],
    this.anchors = const <SourceAnchor>[],
    String? scope,
    this.userPinned = false,
    this.embeddingModel,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.deletedAtMs,
  }) : scope = (scope == null || scope == '') ? defaultKnowledgeScope : scope;

  final String id;
  final String? folderId;
  final KnowledgeCardKind kind;
  final String title;
  final String summary;

  /// Verbatim technical tokens (code symbols, error codes, specs, paths)
  /// preserved untouched for high-precision local FTS/lexical retrieval.
  final List<String> entities;

  final List<String> topicTags;
  final List<SourceAnchor> anchors;

  /// Environment/context scope (default `'global'`), guarding `supersedes`
  /// edges against cross-environment false overwrite (`ADR 0016 §3.2`).
  final String scope;

  final bool userPinned;

  /// Optional identifier of the embedding model used to index this card when an
  /// optional [KnowledgeEmbeddingProvider] is configured (never stores API keys
  /// or raw vectors on the wire).
  final String? embeddingModel;

  final int createdAtMs;
  final int updatedAtMs;
  final int? deletedAtMs;

  bool get isDeleted => deletedAtMs != null;
  bool get isMoc => kind == KnowledgeCardKind.moc;

  KnowledgeCard copyWith({
    Object? folderId = _sentinel,
    KnowledgeCardKind? kind,
    String? title,
    String? summary,
    List<String>? entities,
    List<String>? topicTags,
    List<SourceAnchor>? anchors,
    Object? scope = _sentinel,
    bool? userPinned,
    Object? embeddingModel = _sentinel,
    int? updatedAtMs,
    Object? deletedAtMs = _sentinel,
  }) {
    return KnowledgeCard(
      id: id,
      folderId:
          identical(folderId, _sentinel) ? this.folderId : folderId as String?,
      kind: kind ?? this.kind,
      title: title ?? this.title,
      summary: summary ?? this.summary,
      entities: entities ?? this.entities,
      topicTags: topicTags ?? this.topicTags,
      anchors: anchors ?? this.anchors,
      scope: identical(scope, _sentinel) ? this.scope : scope as String?,
      userPinned: userPinned ?? this.userPinned,
      embeddingModel: identical(embeddingModel, _sentinel)
          ? this.embeddingModel
          : embeddingModel as String?,
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      deletedAtMs: identical(deletedAtMs, _sentinel)
          ? this.deletedAtMs
          : deletedAtMs as int?,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'folderId': folderId,
        if (kind != KnowledgeCardKind.atomic) 'kind': kind.wireValue,
        'title': title,
        'summary': summary,
        'entities': entities,
        'topicTags': topicTags,
        'anchors': anchors.map((a) => a.toJson()).toList(growable: false),
        'scope': scope,
        'userPinned': userPinned,
        if (embeddingModel != null) 'embeddingModel': embeddingModel,
        'createdAtMs': createdAtMs,
        'updatedAtMs': updatedAtMs,
        'deletedAtMs': deletedAtMs,
      };

  factory KnowledgeCard.fromJson(Map<String, Object?> json) {
    final rawEmbeddingModel = (json['embeddingModel'] as String?)?.trim();
    return KnowledgeCard(
      id: (json['id'] as String?) ?? '',
      folderId: json['folderId'] as String?,
      kind: KnowledgeCardKind.fromWire(json['kind'] as String?),
      title: (json['title'] as String?) ?? '',
      summary: (json['summary'] as String?) ?? '',
      entities: ((json['entities'] as List<Object?>?) ?? const <Object?>[])
          .whereType<String>()
          .toList(growable: false),
      topicTags: ((json['topicTags'] as List<Object?>?) ?? const <Object?>[])
          .whereType<String>()
          .toList(growable: false),
      anchors: ((json['anchors'] as List<Object?>?) ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map((m) => SourceAnchor.fromJson(m.cast<String, Object?>()))
          .toList(growable: false),
      scope: normalizeKnowledgeScope(json['scope'] as String?),
      userPinned: (json['userPinned'] as bool?) ?? false,
      embeddingModel: (rawEmbeddingModel == null || rawEmbeddingModel.isEmpty)
          ? null
          : rawEmbeddingModel,
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      deletedAtMs: (json['deletedAtMs'] as num?)?.toInt(),
    );
  }
}

/// Stage 2 typed reversible graph edge between cards/MOCs.
@immutable
class KnowledgeEdge {
  const KnowledgeEdge({
    required this.id,
    required this.fromId,
    required this.toId,
    required this.kind,
    String? scope,
    this.createdBy = CurationActor.agent,
    required this.createdAtMs,
    this.deletedAtMs,
  }) : scope = (scope == null || scope == '') ? defaultKnowledgeScope : scope;

  final String id;
  final String fromId;
  final String toId;
  final KnowledgeEdgeKind kind;

  /// Environment/context scope (default `'global'`), required to match both
  /// endpoints on `supersedes` edges (`ADR 0016 §3.2`).
  final String scope;

  final CurationActor createdBy;
  final int createdAtMs;
  final int? deletedAtMs;

  bool get isDeleted => deletedAtMs != null;

  KnowledgeEdge copyWith({
    Object? scope = _sentinel,
    Object? deletedAtMs = _sentinel,
  }) {
    return KnowledgeEdge(
      id: id,
      fromId: fromId,
      toId: toId,
      kind: kind,
      scope: identical(scope, _sentinel) ? this.scope : scope as String?,
      createdBy: createdBy,
      createdAtMs: createdAtMs,
      deletedAtMs: identical(deletedAtMs, _sentinel)
          ? this.deletedAtMs
          : deletedAtMs as int?,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'fromId': fromId,
        'toId': toId,
        'kind': kind.wireValue,
        'scope': scope,
        'createdBy': createdBy.wireValue,
        'createdAtMs': createdAtMs,
        'deletedAtMs': deletedAtMs,
      };

  factory KnowledgeEdge.fromJson(Map<String, Object?> json) {
    return KnowledgeEdge(
      id: (json['id'] as String?) ?? '',
      fromId: (json['fromId'] as String?) ?? '',
      toId: (json['toId'] as String?) ?? '',
      kind: KnowledgeEdgeKind.fromWire(json['kind'] as String?),
      scope: normalizeKnowledgeScope(json['scope'] as String?),
      createdBy: CurationActor.fromWire(json['createdBy'] as String?),
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      deletedAtMs: (json['deletedAtMs'] as num?)?.toInt(),
    );
  }
}

/// Single deterministic operation inside a [CurationPatch].
@immutable
class CurationOp {
  const CurationOp({
    required this.op,
    this.fields = const <String, Object?>{},
  });

  final String op;
  final Map<String, Object?> fields;

  Object? operator [](String key) => fields[key];

  Map<String, Object?> toJson() => <String, Object?>{
        'op': op,
        ...fields,
      };

  factory CurationOp.fromJson(Map<String, Object?> json) {
    final op = (json['op'] as String?) ?? '';
    final fields = Map<String, Object?>.from(json)..remove('op');
    return CurationOp(op: op, fields: Map<String, Object?>.unmodifiable(fields));
  }
}

/// Ordered atomic curation mutation unit with idempotent `clientOpId` and optional CAS `expectedRev`.
@immutable
class CurationPatch {
  const CurationPatch({
    required this.patchId,
    required this.clientOpId,
    this.rev,
    required this.baseRev,
    this.expectedRev,
    required this.actor,
    required this.deviceId,
    required this.ops,
    this.reason,
    this.revertsPatchId,
    required this.createdAtMs,
  });

  final String patchId;
  final String clientOpId;
  final int? rev;
  final int baseRev;
  final int? expectedRev;
  final CurationActor actor;
  final String deviceId;
  final List<CurationOp> ops;
  final String? reason;
  final String? revertsPatchId;
  final int createdAtMs;

  CurationPatch copyWith({int? rev}) {
    return CurationPatch(
      patchId: patchId,
      clientOpId: clientOpId,
      rev: rev ?? this.rev,
      baseRev: baseRev,
      expectedRev: expectedRev,
      actor: actor,
      deviceId: deviceId,
      ops: ops,
      reason: reason,
      revertsPatchId: revertsPatchId,
      createdAtMs: createdAtMs,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'patchId': patchId,
        'clientOpId': clientOpId,
        'rev': rev,
        'baseRev': baseRev,
        'expectedRev': expectedRev,
        'actor': actor.wireValue,
        'deviceId': deviceId,
        'ops': ops.map((o) => o.toJson()).toList(growable: false),
        'reason': reason,
        'revertsPatchId': revertsPatchId,
        'createdAtMs': createdAtMs,
      };

  factory CurationPatch.fromJson(Map<String, Object?> json) {
    return CurationPatch(
      patchId: (json['patchId'] as String?) ?? '',
      clientOpId: (json['clientOpId'] as String?) ?? '',
      rev: (json['rev'] as num?)?.toInt(),
      baseRev: (json['baseRev'] as num?)?.toInt() ?? 0,
      expectedRev: (json['expectedRev'] as num?)?.toInt(),
      actor: CurationActor.fromWire(json['actor'] as String?),
      deviceId: (json['deviceId'] as String?) ?? '',
      ops: ((json['ops'] as List<Object?>?) ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map((m) => CurationOp.fromJson(m.cast<String, Object?>()))
          .toList(growable: false),
      reason: json['reason'] as String?,
      revertsPatchId: json['revertsPatchId'] as String?,
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Complete linearizable state snapshot exchanged over `knowledge.snapshot.res`.
@immutable
class KnowledgeSnapshot {
  const KnowledgeSnapshot({
    this.schemaVersion = knowledgeSchemaVersion,
    required this.rev,
    required this.authorityNodeId,
    this.folders = const <TopicFolder>[],
    this.tags = const <TagEntry>[],
    this.aliases = const <TagAlias>[],
    this.overlays = const <SessionOverlay>[],
    this.cards = const <KnowledgeCard>[],
    this.edges = const <KnowledgeEdge>[],
    required this.generatedAtMs,
  });

  final int schemaVersion;
  final int rev;
  final String authorityNodeId;
  final List<TopicFolder> folders;
  final List<TagEntry> tags;
  final List<TagAlias> aliases;
  final List<SessionOverlay> overlays;
  final List<KnowledgeCard> cards;
  final List<KnowledgeEdge> edges;
  final int generatedAtMs;

  Map<String, Object?> toJson() => <String, Object?>{
        'schemaVersion': schemaVersion,
        'rev': rev,
        'authorityNodeId': authorityNodeId,
        'folders': folders.map((f) => f.toJson()).toList(growable: false),
        'tags': tags.map((t) => t.toJson()).toList(growable: false),
        'aliases': aliases.map((a) => a.toJson()).toList(growable: false),
        'overlays': overlays.map((o) => o.toJson()).toList(growable: false),
        'cards': cards.map((c) => c.toJson()).toList(growable: false),
        'edges': edges.map((e) => e.toJson()).toList(growable: false),
        'generatedAtMs': generatedAtMs,
      };

  factory KnowledgeSnapshot.fromJson(Map<String, Object?> json) {
    return KnowledgeSnapshot(
      schemaVersion:
          (json['schemaVersion'] as num?)?.toInt() ?? knowledgeSchemaVersion,
      rev: (json['rev'] as num?)?.toInt() ?? 0,
      authorityNodeId: (json['authorityNodeId'] as String?) ?? '',
      folders: ((json['folders'] as List<Object?>?) ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map((m) => TopicFolder.fromJson(m.cast<String, Object?>()))
          .toList(growable: false),
      tags: ((json['tags'] as List<Object?>?) ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map((m) => TagEntry.fromJson(m.cast<String, Object?>()))
          .toList(growable: false),
      aliases: ((json['aliases'] as List<Object?>?) ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map((m) => TagAlias.fromJson(m.cast<String, Object?>()))
          .toList(growable: false),
      overlays: ((json['overlays'] as List<Object?>?) ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map((m) => SessionOverlay.fromJson(m.cast<String, Object?>()))
          .toList(growable: false),
      cards: ((json['cards'] as List<Object?>?) ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map((m) => KnowledgeCard.fromJson(m.cast<String, Object?>()))
          .toList(growable: false),
      edges: ((json['edges'] as List<Object?>?) ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map((m) => KnowledgeEdge.fromJson(m.cast<String, Object?>()))
          .toList(growable: false),
      generatedAtMs: (json['generatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Outcome of committing a [CurationPatch] against the Primary Knowledge Authority.
@immutable
class KnowledgeCommitResult {
  const KnowledgeCommitResult({
    required this.ok,
    required this.rev,
    this.duplicate = false,
    this.appliedOpCount = 0,
    this.skippedOpCount = 0,
    this.conflictCode,
    this.error,
  });

  final bool ok;
  final int rev;
  final bool duplicate;
  final int appliedOpCount;
  final int skippedOpCount;
  final String? conflictCode;
  final String? error;

  /// Parsed canonical [KnowledgeConflictCode], or `null` when [conflictCode] is
  /// absent or unrecognized.
  KnowledgeConflictCode? get conflictKind =>
      KnowledgeConflictCode.tryParse(conflictCode);

  Map<String, Object?> toJson() => <String, Object?>{
        'ok': ok,
        'rev': rev,
        'duplicate': duplicate,
        'appliedOpCount': appliedOpCount,
        'skippedOpCount': skippedOpCount,
        'conflictCode': conflictCode,
        'error': error,
      };

  factory KnowledgeCommitResult.fromJson(Map<String, Object?> json) {
    return KnowledgeCommitResult(
      ok: (json['ok'] as bool?) ?? false,
      rev: (json['rev'] as num?)?.toInt() ?? 0,
      duplicate: (json['duplicate'] as bool?) ?? false,
      appliedOpCount: (json['appliedOpCount'] as num?)?.toInt() ?? 0,
      skippedOpCount: (json['skippedOpCount'] as num?)?.toInt() ?? 0,
      conflictCode: json['conflictCode'] as String?,
      error: json['error'] as String?,
    );
  }
}

/// Dry-run or applied compaction evaluation report (`ADR 0016 §3.6`).
@immutable
class CompactionEvalReport {
  const CompactionEvalReport({
    required this.baseRev,
    this.synonymMerges = const <TagAlias>[],
    this.prunedTagIds = const <String>[],
    this.promotedFolderNames = const <String>[],
    required this.activeTagsBefore,
    required this.activeTagsAfter,
    required this.activeFoldersBefore,
    required this.activeFoldersAfter,
    required this.proposedOps,
  });

  final int baseRev;
  final List<TagAlias> synonymMerges;
  final List<String> prunedTagIds;
  final List<String> promotedFolderNames;
  final int activeTagsBefore;
  final int activeTagsAfter;
  final int activeFoldersBefore;
  final int activeFoldersAfter;
  final List<CurationOp> proposedOps;

  bool get hasChanges => proposedOps.isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
        'baseRev': baseRev,
        'synonymMerges':
            synonymMerges.map((a) => a.toJson()).toList(growable: false),
        'prunedTagIds': prunedTagIds,
        'promotedFolderNames': promotedFolderNames,
        'activeTagsBefore': activeTagsBefore,
        'activeTagsAfter': activeTagsAfter,
        'activeFoldersBefore': activeFoldersBefore,
        'activeFoldersAfter': activeFoldersAfter,
        'proposedOpCount': proposedOps.length,
      };
}

/// Policy-scoped, byte-bounded Active Context Radar injected on session start (`<= 1.5 KB`).
@immutable
class ActiveContextRadar {
  const ActiveContextRadar({
    required this.rev,
    required this.isolated,
    this.includedFolderNames = const <String>[],
    this.includedDigestAnchors = const <SourceAnchor>[],
    required this.promptText,
    required this.utf8ByteLength,
  });

  final int rev;
  final bool isolated;
  final List<String> includedFolderNames;
  final List<SourceAnchor> includedDigestAnchors;
  final String promptText;
  final int utf8ByteLength;
}

const Object _sentinel = Object();
