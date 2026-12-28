import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import '../infra/local_mcp_extension.dart';
import '../infra/polyglot_local_api_server.dart';
import 'knowledge_kb_operations.dart';
import 'knowledge_mcp_schemas.dart';
import 'knowledge_service.dart';

/// Opt-in ADR 0016 Stage 1 (`polyglot_taxonomy_*`) and Stage 2 (`polyglot_kb_*`)
/// MCP extension handler mounted onto Desktop's local MCP server and Hub
/// `node.mcp.call` router.
///
/// Tool names and schemas mirror `polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs`
/// verbatim (`knowledge_mcp_schemas.dart`):
/// - Stage 1: `polyglot_taxonomy_catalog`, `polyglot_taxonomy_list_sessions`,
///   `polyglot_taxonomy_file_session`, `polyglot_taxonomy_upsert_folder`,
///   `polyglot_taxonomy_compact`.
/// - Stage 2: `polyglot_kb_crystallize`, `polyglot_kb_search`,
///   `polyglot_kb_read`, `polyglot_kb_link_edge`, `polyglot_kb_consolidate`.
final class KnowledgeMcpHandler implements LocalMcpExtensionProvider {
  KnowledgeMcpHandler({required this.knowledgeService});

  static const String toolCatalog = kToolTaxonomyCatalog;
  static const String toolListSessions = kToolTaxonomyListSessions;
  static const String toolFileSession = kToolTaxonomyFileSession;
  static const String toolUpsertFolder = kToolTaxonomyUpsertFolder;
  static const String toolCompact = kToolTaxonomyCompact;

  static const String toolKbCrystallize = kToolKbCrystallize;
  static const String toolKbSearch = kToolKbSearch;
  static const String toolKbRead = kToolKbRead;
  static const String toolKbLinkEdge = kToolKbLinkEdge;
  static const String toolKbConsolidate = kToolKbConsolidate;

  static const Set<String> _ownedTools = <String>{
    toolCatalog,
    toolListSessions,
    toolFileSession,
    toolUpsertFolder,
    toolCompact,
    toolKbCrystallize,
    toolKbSearch,
    toolKbRead,
    toolKbLinkEdge,
    toolKbConsolidate,
  };

  static const Set<String> _kbAnchorAllowedKeys = <String>{
    'nodeId',
    'sessionId',
    'entryId',
  };

  /// Single-source-of-truth allowed property lookup derived directly from
  /// [knowledgeMcpToolDefinitions] (`knowledge_mcp_schemas.dart`) without
  /// retaining a static mutable collection (`ADR 0015`).
  static Set<String> _allowedKeysForTool(String toolName) {
    for (final tool in knowledgeMcpToolDefinitions) {
      if (tool['name'] == toolName) {
        final props =
            (tool['inputSchema']! as Map<Object?, Object?>)['properties']!
                as Map<Object?, Object?>;
        return props.keys.cast<String>().toSet();
      }
    }
    return const <String>{};
  }

  final KnowledgeService knowledgeService;

  @override
  bool handlesTool(String toolName) => _ownedTools.contains(toolName);

  @override
  List<Map<String, Object?>> get toolDefinitions => knowledgeMcpToolDefinitions;

  @override
  Future<LocalApiResponse?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    switch (toolName) {
      case toolCatalog:
        return _handleCatalog(args);
      case toolListSessions:
        return _handleListSessions(args);
      case toolFileSession:
        return _handleFileSession(args, callerSessionId: callerSessionId);
      case toolUpsertFolder:
        return _handleUpsertFolder(args);
      case toolCompact:
        return _handleCompact(args);
      case toolKbCrystallize:
        return _handleKbCrystallize(args, callerSessionId: callerSessionId);
      case toolKbSearch:
        return _handleKbSearch(args, callerSessionId: callerSessionId);
      case toolKbRead:
        return _handleKbRead(args, callerSessionId: callerSessionId);
      case toolKbLinkEdge:
        return _handleKbLinkEdge(args, callerSessionId: callerSessionId);
      case toolKbConsolidate:
        return _handleKbConsolidate(args, callerSessionId: callerSessionId);
      default:
        return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Stage 1: polyglot_taxonomy_*
  // ---------------------------------------------------------------------------

  LocalApiResponse _handleCatalog(Map<String, Object?> args) {
    final includeArchived = args['includeArchived'] == true;
    final includePruned = args['includePruned'] == true;
    return LocalApiResponse.ok(
      knowledgeService.buildCatalog(
        includeArchived: includeArchived,
        includePruned: includePruned,
      ),
    );
  }

  LocalApiResponse _handleListSessions(Map<String, Object?> args) {
    final rawFolderId = args['folderId'];
    final folderId = rawFolderId is String && rawFolderId.trim().isNotEmpty
        ? rawFolderId.trim()
        : null;
    final rawTag = args['tag'];
    final tagOrAlias = rawTag is String && rawTag.trim().isNotEmpty
        ? rawTag.trim()
        : null;
    final rawRetention = args['retention'];
    RetentionState? retention;
    if (rawRetention is String && rawRetention.trim().isNotEmpty) {
      if (rawRetention != 'active' &&
          rawRetention != 'parked' &&
          rawRetention != 'archived') {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Invalid "retention" value "$rawRetention" (expected active|parked|archived).',
        );
      }
      retention = RetentionState.fromWire(rawRetention);
    }
    final rawSinceMs = args['sinceMs'];
    final sinceMs = rawSinceMs is num ? rawSinceMs.toInt() : null;
    final rawLimit = args['limit'];
    final limit = (rawLimit is num ? rawLimit.toInt() : 50).clamp(1, 200);

    final overlays = knowledgeService.listSessions(
      folderId: folderId,
      tagOrAlias: tagOrAlias,
      retention: retention,
      sinceMs: sinceMs,
      limit: limit,
    );
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'authorityNodeId': knowledgeService.authorityNodeId,
      'rev': knowledgeService.currentRev,
      'count': overlays.length,
      'sessions': overlays.map((o) => o.toJson()).toList(growable: false),
    });
  }

  LocalApiResponse _handleFileSession(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) {
    final rawSessionId = args['sessionId'] ?? callerSessionId;
    if (rawSessionId is! String || rawSessionId.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "sessionId".',
      );
    }
    final rawSourceNodeId = args['sourceNodeId'];
    final outcome = knowledgeService.fileSession(
      sessionId: rawSessionId.trim(),
      nodeId: rawSourceNodeId is String ? rawSourceNodeId : null,
      updateFolder: args.containsKey('folderId'),
      folderId: args['folderId'] as String?,
      tags: args['tags'] is List ? (args['tags'] as List<Object?>) : null,
      proposeNewTags: args['proposeNewTags'] is List
          ? (args['proposeNewTags'] as List<Object?>)
          : null,
      updateDigest: args.containsKey('digestSummary'),
      digestSummary: args['digestSummary'] as String?,
      userPinned: args['userPinned'] is bool
          ? args['userPinned'] as bool
          : null,
      actor: CurationActor.agent,
      reason: 'mcp_file_session',
    );
    if (!outcome.result.ok) {
      return LocalApiResponse(
        statusCode: KnowledgeConflictCode.httpStatusForWireCode(
          outcome.result.conflictCode,
          fallback: HttpStatus.conflict,
        ),
        body: <String, Object?>{
          ...outcome.result.toJson(),
          'patchId': outcome.patchId,
        },
      );
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'rev': outcome.result.rev,
      'patchId': outcome.patchId,
      'appliedOpCount': outcome.result.appliedOpCount,
      'skippedOpCount': outcome.result.skippedOpCount,
      'overlay': outcome.overlay?.toJson(),
    });
  }

  LocalApiResponse _handleUpsertFolder(Map<String, Object?> args) {
    final rawFolderId = args['folderId'];
    final hasExistingId =
        rawFolderId is String && rawFolderId.trim().isNotEmpty;
    final rawName = args['name'];
    final name = rawName is String ? rawName.trim() : '';
    final shouldArchive = args['archive'] == true;

    if (!shouldArchive && name.isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "name".',
      );
    }
    if (shouldArchive && !hasExistingId && name.isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Archiving a folder requires "folderId".',
      );
    }

    final outcome = knowledgeService.upsertFolder(
      folderId: hasExistingId ? rawFolderId : null,
      name: name,
      updateIcon: args.containsKey('icon'),
      icon: args['icon'],
      updateColorToken: args.containsKey('colorToken'),
      colorToken: args['colorToken'],
      scope: args['scope'] is String ? args['scope'] as String : null,
      retention: args['retention'] is String
          ? args['retention'] as String
          : null,
      autoFile: args['autoFile'] is bool ? args['autoFile'] as bool : null,
      radarEligible: args['radarEligible'] is bool
          ? args['radarEligible'] as bool
          : null,
      anchorTags: args['anchorTags'] is List
          ? (args['anchorTags'] as List<Object?>)
          : null,
      archive: shouldArchive,
      actor: CurationActor.agent,
      reason: shouldArchive ? 'mcp_archive_folder' : 'mcp_upsert_folder',
    );

    if (!outcome.result.ok) {
      if (outcome.result.conflictKind == KnowledgeConflictCode.noEffectiveOps &&
          outcome.folder == null) {
        return LocalApiResponse(
          statusCode: KnowledgeConflictCode.folderCapReached.httpStatus,
          body: <String, Object?>{
            'ok': false,
            'rev': outcome.result.rev,
            'conflictCode': KnowledgeConflictCode.folderCapReached.wireName,
            'error':
                'Folder could not be created (active folder cap ${KnowledgeGuardrails.activeFolderSoftCap} reached).',
          },
        );
      }
      return LocalApiResponse(
        statusCode: KnowledgeConflictCode.httpStatusForWireCode(
          outcome.result.conflictCode,
          fallback: HttpStatus.conflict,
        ),
        body: outcome.result.toJson(),
      );
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'rev': outcome.result.rev,
      'patchId': outcome.patchId,
      'appliedOpCount': outcome.result.appliedOpCount,
      'skippedOpCount': outcome.result.skippedOpCount,
      'folder': outcome.folder?.toJson(),
    });
  }

  LocalApiResponse _handleCompact(Map<String, Object?> args) {
    final mode = args['mode'];
    if (mode is! String ||
        (mode != 'dryRun' && mode != 'apply' && mode != 'undo')) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Argument "mode" must be one of "dryRun", "apply", or "undo".',
      );
    }

    if (mode == 'undo') {
      final rawUndoPatchId = args['undoPatchId'];
      if (rawUndoPatchId is! String || rawUndoPatchId.trim().isEmpty) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Mode "undo" requires non-empty string argument "undoPatchId".',
        );
      }
      final undoPatchId = rawUndoPatchId.trim();
      final result = knowledgeService.undoPatch(
        undoPatchId,
        actor: CurationActor.agent,
      );
      if (!result.ok) {
        return LocalApiResponse(
          statusCode: KnowledgeConflictCode.httpStatusForWireCode(
            result.conflictCode,
            fallback: HttpStatus.conflict,
          ),
          body: <String, Object?>{
            ...result.toJson(),
            'mode': 'undo',
            'undoPatchId': undoPatchId,
          },
        );
      }
      return LocalApiResponse.ok(<String, Object?>{
        ...result.toJson(),
        'mode': 'undo',
        'undoPatchId': undoPatchId,
      });
    }

    final proposedAliases = <TagAlias>[];
    final rawMerges = args['synonymMerges'];
    final nowMs = knowledgeService.nowMs();
    if (rawMerges is List) {
      for (final item in rawMerges) {
        if (item is! Map) continue;
        final aliasNorm = (item['aliasNormalized'] as String?)?.trim() ?? '';
        final canonicalTagId =
            (item['canonicalTagId'] as String?)?.trim() ?? '';
        if (aliasNorm.isEmpty || canonicalTagId.isEmpty) continue;
        proposedAliases.add(
          TagAlias(
            aliasNormalized: aliasNorm,
            canonicalTagId: canonicalTagId,
            createdAtMs: nowMs,
            reason: item['reason'] as String?,
          ),
        );
      }
    }

    final rawExpectedRev = args['expectedRev'];
    final expectedRev = rawExpectedRev is num ? rawExpectedRev.toInt() : null;

    final outcome = knowledgeService.runCompaction(
      dryRun: mode == 'dryRun',
      expectedRev: expectedRev,
      proposedSynonymMerges: proposedAliases,
      actor: CurationActor.agent,
    );

    if (mode == 'dryRun') {
      return LocalApiResponse.ok(<String, Object?>{
        'ok': true,
        'mode': 'dryRun',
        'rev': knowledgeService.currentRev,
        'report': outcome.report.toJson(),
      });
    }

    final commit = outcome.commitResult;
    if (commit != null && !commit.ok) {
      return LocalApiResponse(
        statusCode: KnowledgeConflictCode.httpStatusForWireCode(
          commit.conflictCode,
          fallback: HttpStatus.conflict,
        ),
        body: <String, Object?>{
          ...commit.toJson(),
          'mode': 'apply',
          'report': outcome.report.toJson(),
        },
      );
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'mode': 'apply',
      'rev': commit?.rev ?? knowledgeService.currentRev,
      'applied': outcome.applied,
      if (outcome.patchId != null) 'patchId': outcome.patchId,
      'appliedOpCount': commit?.appliedOpCount ?? 0,
      'skippedOpCount': commit?.skippedOpCount ?? 0,
      'report': outcome.report.toJson(),
    });
  }

  // ---------------------------------------------------------------------------
  // Stage 2: polyglot_kb_*
  // ---------------------------------------------------------------------------

  LocalApiResponse _handleKbCrystallize(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) {
    final unknownErr = _rejectUndeclaredKeys(
      args,
      _allowedKeysForTool(toolKbCrystallize),
      toolKbCrystallize,
    );
    if (unknownErr != null) return unknownErr;
    final nodeIdCheck = _optionalBoundedString(
      args,
      'nodeId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (nodeIdCheck.error != null) return nodeIdCheck.error!;

    final titleCheck = _requireBoundedString(
      args,
      'title',
      maxLen: kKbMaxTitleLen,
    );
    if (titleCheck.error != null) return titleCheck.error!;
    final summaryCheck = _requireBoundedString(
      args,
      'summary',
      maxLen: kKbMaxSummaryLen,
    );
    if (summaryCheck.error != null) return summaryCheck.error!;

    final cardIdCheck = _optionalBoundedString(
      args,
      'cardId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (cardIdCheck.error != null) return cardIdCheck.error!;
    final folderIdCheck = _optionalBoundedString(
      args,
      'folderId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (folderIdCheck.error != null) return folderIdCheck.error!;
    final scopeCheck = _optionalBoundedString(
      args,
      'scope',
      maxLen: kKbMaxIdentifierLen,
    );
    if (scopeCheck.error != null) return scopeCheck.error!;

    final pinnedCheck = _optionalBool(args, 'userPinned');
    if (pinnedCheck.error != null) return pinnedCheck.error!;

    var cardKind = KnowledgeCardKind.atomic;
    if (args.containsKey('cardKind')) {
      final rawKind = args['cardKind'];
      if (rawKind != 'atomic' && rawKind != 'moc') {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Invalid "cardKind" value "$rawKind" (expected "atomic" or "moc").',
        );
      }
      cardKind = KnowledgeCardKind.fromWire(rawKind as String);
    }

    final entitiesCheck = _optionalBoundedStringList(
      args,
      'entities',
      maxItems: kKbMaxEntities,
      maxItemLen: kKbMaxEntityLen,
    );
    if (entitiesCheck.error != null) return entitiesCheck.error!;

    final tagsCheck = _optionalBoundedStringList(
      args,
      'topicTags',
      maxItems: kKbMaxTagsPerCard,
      maxItemLen: kKbMaxTagLen,
    );
    if (tagsCheck.error != null) return tagsCheck.error!;

    List<SourceAnchor>? parsedAnchors;
    if (args.containsKey('anchors')) {
      final rawAnchors = args['anchors'];
      if (rawAnchors is! List<Object?>) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "anchors" must be an array of SourceAnchor objects.',
        );
      }
      if (rawAnchors.length > kKbMaxAnchorsPerCard) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "anchors" exceeds maximum of $kKbMaxAnchorsPerCard items.',
        );
      }
      final list = <SourceAnchor>[];
      for (final item in rawAnchors) {
        if (item is! Map<Object?, Object?>) {
          return LocalApiResponse.error(
            HttpStatus.badRequest,
            'Each anchor must be an object with "nodeId" and "sessionId".',
          );
        }
        final map = item.cast<String, Object?>();
        final anchorUnknown = _rejectUndeclaredKeys(
          map,
          _kbAnchorAllowedKeys,
          '$toolKbCrystallize.anchors[]',
        );
        if (anchorUnknown != null) return anchorUnknown;
        final nodeCheck = _requireBoundedString(
          map,
          'nodeId',
          maxLen: kKbMaxIdentifierLen,
        );
        if (nodeCheck.error != null) return nodeCheck.error!;
        final sessCheck = _requireBoundedString(
          map,
          'sessionId',
          maxLen: kKbMaxIdentifierLen,
        );
        if (sessCheck.error != null) return sessCheck.error!;
        final entryCheck = _optionalBoundedString(
          map,
          'entryId',
          maxLen: kKbMaxIdentifierLen,
        );
        if (entryCheck.error != null) return entryCheck.error!;
        list.add(
          SourceAnchor(
            nodeId: nodeCheck.value!,
            sessionId: sessCheck.value!,
            entryId: entryCheck.value,
          ),
        );
      }
      parsedAnchors = list;
    }

    final existingCard = cardIdCheck.value != null
        ? knowledgeService.store.getCard(cardIdCheck.value!)
        : null;

    // Enforce FolderScope.isolated fail-closed on both existing card and
    // requested destination folder.
    final foldersById = KnowledgeKbOperations.foldersByIdMap(
      knowledgeService.store,
    );
    final callerFolderId = _resolveCallerFolderId(callerSessionId);
    final callerIsolated = KnowledgeKbOperations.isIsolatedFolderId(
      callerFolderId,
      foldersById,
    );
    if (existingCard != null &&
        !areFolderIsolationScopesCompatible(
          sourceFolderId: callerFolderId,
          targetFolderId: existingCard.folderId,
          foldersById: foldersById,
        )) {
      return _isolationDeniedResponse(
        'Cannot update KnowledgeCard "${existingCard.id}" across a FolderScope.isolated boundary.',
      );
    }

    var shouldUpdateFolder = args.containsKey('folderId');
    var effectiveFolderId = KnowledgeKbOperations.normalizeWriteFolderId(
      folderIdCheck.value,
    );
    if (shouldUpdateFolder) {
      if (!areFolderIsolationScopesCompatible(
        sourceFolderId: callerFolderId,
        targetFolderId: effectiveFolderId,
        foldersById: foldersById,
      )) {
        return _isolationDeniedResponse(
          'Target folderId "${folderIdCheck.value}" crosses a FolderScope.isolated boundary for caller.',
        );
      }
    } else if (callerIsolated && existingCard == null) {
      // Isolated callers omitting folderId default into their own isolated
      // folder rather than leaking new cards into Inbox.
      shouldUpdateFolder = true;
      effectiveFolderId = callerFolderId;
    }

    // Enforce atomic card anchor requirement (`extensions.rs` contract).
    if (cardKind == KnowledgeCardKind.atomic) {
      final existingHasAnchors =
          existingCard != null && existingCard.anchors.isNotEmpty;
      if (parsedAnchors != null &&
          parsedAnchors.isEmpty &&
          !existingHasAnchors) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Atomic KnowledgeCards require at least 1 SourceAnchor in "anchors".',
        );
      }
      if (parsedAnchors == null && !existingHasAnchors) {
        final trimmedCaller = callerSessionId?.trim() ?? '';
        if (trimmedCaller.isNotEmpty) {
          parsedAnchors = <SourceAnchor>[
            SourceAnchor(
              nodeId: knowledgeService.authorityNodeId,
              sessionId: trimmedCaller,
            ),
          ];
        } else {
          return LocalApiResponse.error(
            HttpStatus.badRequest,
            'Atomic KnowledgeCards require at least 1 SourceAnchor in "anchors".',
          );
        }
      }
    }

    final outcome = knowledgeService.crystallizeCard(
      cardId: cardIdCheck.value,
      title: titleCheck.value!,
      summary: summaryCheck.value!,
      entities: entitiesCheck.value,
      topicTags: tagsCheck.value ?? const <String>[],
      updateFolder: shouldUpdateFolder,
      folderId: effectiveFolderId,
      anchors: parsedAnchors,
      scope: scopeCheck.value,
      userPinned: pinnedCheck.value,
      kind: cardKind,
      actor: CurationActor.agent,
      reason: 'mcp_kb_crystallize',
    );

    if (!outcome.result.ok) {
      return LocalApiResponse(
        statusCode: KnowledgeConflictCode.httpStatusForWireCode(
          outcome.result.conflictCode,
          fallback: HttpStatus.conflict,
        ),
        body: <String, Object?>{
          ...outcome.result.toJson(),
          'patchId': outcome.patchId,
        },
      );
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'rev': outcome.result.rev,
      'patchId': outcome.patchId,
      'appliedOpCount': outcome.result.appliedOpCount,
      'skippedOpCount': outcome.result.skippedOpCount,
      'card': outcome.card?.toJson(),
    });
  }

  LocalApiResponse _handleKbSearch(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) {
    final unknownErr = _rejectUndeclaredKeys(
      args,
      _allowedKeysForTool(toolKbSearch),
      toolKbSearch,
    );
    if (unknownErr != null) return unknownErr;
    final nodeIdCheck = _optionalBoundedString(
      args,
      'nodeId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (nodeIdCheck.error != null) return nodeIdCheck.error!;

    final queryCheck = _optionalBoundedString(
      args,
      'query',
      maxLen: kKbMaxSearchQueryLen,
    );
    if (queryCheck.error != null) return queryCheck.error!;
    final folderCheck = _optionalBoundedString(
      args,
      'folderId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (folderCheck.error != null) return folderCheck.error!;
    final tagsCheck = _optionalBoundedStringList(
      args,
      'tags',
      maxItems: kKbMaxTagsPerCard,
      maxItemLen: kKbMaxTagLen,
    );
    if (tagsCheck.error != null) return tagsCheck.error!;

    KnowledgeCardKind? kind;
    if (args.containsKey('cardKind')) {
      final rawKind = args['cardKind'];
      if (rawKind != 'atomic' && rawKind != 'moc') {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Invalid "cardKind" value "$rawKind" (expected "atomic" or "moc").',
        );
      }
      kind = KnowledgeCardKind.fromWire(rawKind as String);
    }

    final includeArchivedCheck = _optionalBool(args, 'includeArchived');
    if (includeArchivedCheck.error != null) return includeArchivedCheck.error!;
    final includeArchived = includeArchivedCheck.value ?? false;

    var limit = 10;
    if (args.containsKey('limit')) {
      final rawLimit = args['limit'];
      if (rawLimit is! int || rawLimit < 1 || rawLimit > kKbMaxSearchLimit) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "limit" must be an integer between 1 and $kKbMaxSearchLimit.',
        );
      }
      limit = rawLimit;
    }

    final callerFolderId = _resolveCallerFolderId(callerSessionId);
    final cards = knowledgeService.searchCards(
      query: queryCheck.value ?? '',
      folderId: folderCheck.value,
      tags: tagsCheck.value,
      kind: kind,
      includeArchived: includeArchived,
      callerFolderId: callerFolderId,
      enforceCallerIsolation: true,
      limit: limit,
    );

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'authorityNodeId': knowledgeService.authorityNodeId,
      'rev': knowledgeService.currentRev,
      'count': cards.length,
      'cards': cards.map((c) => c.toJson()).toList(growable: false),
    });
  }

  LocalApiResponse _handleKbRead(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) {
    final unknownErr = _rejectUndeclaredKeys(
      args,
      _allowedKeysForTool(toolKbRead),
      toolKbRead,
    );
    if (unknownErr != null) return unknownErr;
    final nodeIdCheck = _optionalBoundedString(
      args,
      'nodeId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (nodeIdCheck.error != null) return nodeIdCheck.error!;

    final cardIdCheck = _requireBoundedString(
      args,
      'cardId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (cardIdCheck.error != null) return cardIdCheck.error!;

    final includeEdgesCheck = _optionalBool(args, 'includeEdges');
    if (includeEdgesCheck.error != null) return includeEdgesCheck.error!;
    final includeAnchorsCheck = _optionalBool(args, 'includeAnchors');
    if (includeAnchorsCheck.error != null) return includeAnchorsCheck.error!;
    final includeEdges = includeEdgesCheck.value ?? true;
    final includeAnchors = includeAnchorsCheck.value ?? true;

    final callerFolderId = _resolveCallerFolderId(callerSessionId);
    final read = knowledgeService.readCardWithGraph(
      cardIdCheck.value!,
      includeEdges: includeEdges,
      callerFolderId: callerFolderId,
      enforceCallerIsolation: true,
    );
    if (read == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'KnowledgeCard "${cardIdCheck.value}" was not found.',
      );
    }
    if (read.blockedByIsolation) {
      return _isolationDeniedResponse(
        'KnowledgeCard "${cardIdCheck.value}" is isolated from caller scope.',
      );
    }

    final cardJson = Map<String, Object?>.of(read.card.toJson());
    if (!includeAnchors) {
      cardJson.remove('anchors');
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'authorityNodeId': knowledgeService.authorityNodeId,
      'rev': knowledgeService.currentRev,
      'card': cardJson,
      if (includeEdges)
        'edges': read.edges.map((e) => e.toJson()).toList(growable: false),
      if (includeAnchors)
        'anchors': read.card.anchors
            .map((a) => a.toJson())
            .toList(growable: false),
    });
  }

  LocalApiResponse _handleKbLinkEdge(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) {
    final unknownErr = _rejectUndeclaredKeys(
      args,
      _allowedKeysForTool(toolKbLinkEdge),
      toolKbLinkEdge,
    );
    if (unknownErr != null) return unknownErr;
    final nodeIdCheck = _optionalBoundedString(
      args,
      'nodeId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (nodeIdCheck.error != null) return nodeIdCheck.error!;

    final fromCheck = _requireBoundedString(
      args,
      'fromCardId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (fromCheck.error != null) return fromCheck.error!;
    final toCheck = _requireBoundedString(
      args,
      'toCardId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (toCheck.error != null) return toCheck.error!;

    final rawType = args['edgeType'];
    if (rawType is! String ||
        (rawType != 'belongs_to_moc' &&
            rawType != 'related_to' &&
            rawType != 'supersedes' &&
            rawType != 'contradicts')) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Argument "edgeType" must be one of "belongs_to_moc", "related_to", "supersedes", or "contradicts".',
      );
    }
    final edgeType = KnowledgeEdgeKind.fromWire(rawType);

    final scopeCheck = _optionalBoundedString(
      args,
      'scope',
      maxLen: kKbMaxIdentifierLen,
    );
    if (scopeCheck.error != null) return scopeCheck.error!;
    final reasonCheck = _optionalBoundedString(
      args,
      'reason',
      maxLen: kKbMaxReasonLen,
    );
    if (reasonCheck.error != null) return reasonCheck.error!;

    final removeCheck = _optionalBool(args, 'remove');
    if (removeCheck.error != null) return removeCheck.error!;
    final remove = removeCheck.value ?? false;

    // Enforce FolderScope.isolated fail-closed against caller for BOTH endpoints.
    final callerFolderId = _resolveCallerFolderId(callerSessionId);
    final foldersById = KnowledgeKbOperations.foldersByIdMap(
      knowledgeService.store,
    );
    for (final endpointId in <String>[fromCheck.value!, toCheck.value!]) {
      final card = knowledgeService.store.getCard(endpointId);
      if (card != null &&
          !areFolderIsolationScopesCompatible(
            sourceFolderId: callerFolderId,
            targetFolderId: card.folderId,
            foldersById: foldersById,
          )) {
        return _isolationDeniedResponse(
          'Endpoint "$endpointId" crosses a FolderScope.isolated boundary for caller.',
        );
      }
    }

    final outcome = knowledgeService.linkEdge(
      fromCardId: fromCheck.value!,
      toCardId: toCheck.value!,
      edgeType: edgeType,
      scope: scopeCheck.value,
      reason: reasonCheck.value,
      remove: remove,
      actor: CurationActor.agent,
    );

    if (!outcome.result.ok) {
      return LocalApiResponse(
        statusCode: KnowledgeConflictCode.httpStatusForWireCode(
          outcome.result.conflictCode,
          fallback: HttpStatus.conflict,
        ),
        body: <String, Object?>{
          ...outcome.result.toJson(),
          'patchId': outcome.patchId,
          'removed': remove,
        },
      );
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'rev': outcome.result.rev,
      'patchId': outcome.patchId,
      'removed': remove,
      'edge': outcome.edge?.toJson(),
    });
  }

  LocalApiResponse _handleKbConsolidate(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) {
    final unknownErr = _rejectUndeclaredKeys(
      args,
      _allowedKeysForTool(toolKbConsolidate),
      toolKbConsolidate,
    );
    if (unknownErr != null) return unknownErr;
    final nodeIdCheck = _optionalBoundedString(
      args,
      'nodeId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (nodeIdCheck.error != null) return nodeIdCheck.error!;

    final mode = args['mode'];
    if (mode is! String ||
        (mode != 'dry_run' && mode != 'apply' && mode != 'undo')) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Argument "mode" must be one of "dry_run", "apply", or "undo".',
      );
    }

    final callerFolderId = _resolveCallerFolderId(callerSessionId);
    final foldersById = KnowledgeKbOperations.foldersByIdMap(
      knowledgeService.store,
    );

    if (mode == 'undo') {
      final patchCheck = _requireBoundedString(
        args,
        'patchId',
        maxLen: kKbMaxIdentifierLen,
      );
      if (patchCheck.error != null) return patchCheck.error!;
      final targetPatch = knowledgeService.store.findPatchById(
        patchCheck.value!,
      );
      if (targetPatch != null &&
          !KnowledgeKbOperations.isPatchIsolationCompatible(
            store: knowledgeService.store,
            patch: targetPatch,
            callerFolderId: callerFolderId,
            foldersById: foldersById,
          )) {
        return _isolationDeniedResponse(
          'Patch "${patchCheck.value}" crosses a FolderScope.isolated boundary for caller.',
        );
      }
      final result = knowledgeService.undoPatch(
        patchCheck.value!,
        actor: CurationActor.agent,
      );
      if (!result.ok) {
        return LocalApiResponse(
          statusCode: KnowledgeConflictCode.httpStatusForWireCode(
            result.conflictCode,
            fallback: HttpStatus.conflict,
          ),
          body: <String, Object?>{
            ...result.toJson(),
            'mode': 'undo',
            'patchId': patchCheck.value,
          },
        );
      }
      return LocalApiResponse.ok(<String, Object?>{
        ...result.toJson(),
        'mode': 'undo',
        'patchId': patchCheck.value,
      });
    }

    final folderCheck = _optionalBoundedString(
      args,
      'folderId',
      maxLen: kKbMaxIdentifierLen,
    );
    if (folderCheck.error != null) return folderCheck.error!;

    List<String>? candidateCardIds;
    if (args.containsKey('candidateCardIds')) {
      final listCheck = _optionalBoundedStringList(
        args,
        'candidateCardIds',
        maxItems: kKbMaxConsolidateCandidates,
        maxItemLen: kKbMaxIdentifierLen,
        minItems: 1,
      );
      if (listCheck.error != null) return listCheck.error!;
      candidateCardIds = listCheck.value;
    }

    // Fail-closed FolderScope.isolated check for folderId and candidateCardIds.
    final callerIsolated = KnowledgeKbOperations.isIsolatedFolderId(
      callerFolderId,
      foldersById,
    );
    String? effectiveFolderId = folderCheck.value;
    if (effectiveFolderId != null) {
      final targetNorm = KnowledgeKbOperations.normalizeWriteFolderId(
        effectiveFolderId,
      );
      if (!areFolderIsolationScopesCompatible(
        sourceFolderId: callerFolderId,
        targetFolderId: targetNorm,
        foldersById: foldersById,
      )) {
        return _isolationDeniedResponse(
          'Consolidation folderId "$effectiveFolderId" crosses a FolderScope.isolated boundary for caller.',
        );
      }
    } else if (callerIsolated) {
      effectiveFolderId = callerFolderId;
    }

    if (candidateCardIds != null) {
      for (final cardId in candidateCardIds) {
        final card = knowledgeService.store.getCard(cardId);
        if (card != null &&
            !areFolderIsolationScopesCompatible(
              sourceFolderId: callerFolderId,
              targetFolderId: card.folderId,
              foldersById: foldersById,
            )) {
          return _isolationDeniedResponse(
            'Candidate card "$cardId" crosses a FolderScope.isolated boundary for caller.',
          );
        }
      }
    }

    int? expectedRev;
    if (args.containsKey('expectedRev')) {
      final rawRev = args['expectedRev'];
      if (rawRev is! int || rawRev < 0) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "expectedRev" must be a non-negative integer.',
        );
      }
      expectedRev = rawRev;
    }

    int? maxCandidates;
    if (args.containsKey('maxCandidates')) {
      final rawMax = args['maxCandidates'];
      if (rawMax is! int ||
          rawMax < 1 ||
          rawMax > kKbMaxConsolidateCandidates) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "maxCandidates" must be an integer between 1 and $kKbMaxConsolidateCandidates.',
        );
      }
      maxCandidates = rawMax;
    }

    final outcome = knowledgeService.consolidate(
      dryRun: mode == 'dry_run',
      folderId: effectiveFolderId,
      candidateCardIds: candidateCardIds,
      expectedRev: expectedRev,
      maxCandidates: maxCandidates,
      excludeIsolatedFolders: !callerIsolated,
      actor: CurationActor.librarian,
    );

    if (mode == 'dry_run') {
      return LocalApiResponse.ok(<String, Object?>{
        'ok': true,
        'mode': 'dry_run',
        'rev': knowledgeService.currentRev,
        'report': outcome.report.toJson(),
        if (outcome.funnel != null) 'funnel': outcome.funnel!.toJson(),
      });
    }

    final commit = outcome.commitResult;
    if (commit != null && !commit.ok) {
      return LocalApiResponse(
        statusCode: KnowledgeConflictCode.httpStatusForWireCode(
          commit.conflictCode,
          fallback: HttpStatus.conflict,
        ),
        body: <String, Object?>{
          ...commit.toJson(),
          'mode': 'apply',
          'report': outcome.report.toJson(),
        },
      );
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'mode': 'apply',
      'rev': commit?.rev ?? knowledgeService.currentRev,
      'applied': outcome.applied,
      if (outcome.patchId != null) 'patchId': outcome.patchId,
      'appliedOpCount': commit?.appliedOpCount ?? 0,
      'skippedOpCount': commit?.skippedOpCount ?? 0,
      'report': outcome.report.toJson(),
      if (outcome.funnel != null) 'funnel': outcome.funnel!.toJson(),
    });
  }

  // ---------------------------------------------------------------------------
  // Strict Stage 2 input validation helpers
  // ---------------------------------------------------------------------------

  static LocalApiResponse _isolationDeniedResponse(String error) {
    return LocalApiResponse(
      statusCode: KnowledgeConflictCode.isolationBoundaryCrossed.httpStatus,
      body: <String, Object?>{
        'ok': false,
        'conflictCode': KnowledgeConflictCode.isolationBoundaryCrossed.wireName,
        'error': error,
      },
    );
  }

  static ({bool? value, LocalApiResponse? error}) _optionalBool(
    Map<String, Object?> args,
    String key,
  ) {
    if (!args.containsKey(key)) return (value: null, error: null);
    final raw = args[key];
    if (raw is! bool) {
      return (
        value: null,
        error: LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "$key" must be a boolean.',
        ),
      );
    }
    return (value: raw, error: null);
  }

  String? _resolveCallerFolderId(String? callerSessionId) {
    final trimmed = callerSessionId?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    return knowledgeService.findOverlayForSession(trimmed)?.folderId;
  }

  static LocalApiResponse? _rejectUndeclaredKeys(
    Map<String, Object?> args,
    Set<String> allowedKeys,
    String context,
  ) {
    final unknown = args.keys.where((k) => !allowedKeys.contains(k)).toList();
    if (unknown.isEmpty) return null;
    unknown.sort();
    return LocalApiResponse.error(
      HttpStatus.badRequest,
      'Undeclared property(s) in $context: ${unknown.join(', ')}.',
    );
  }

  static ({String? value, LocalApiResponse? error}) _requireBoundedString(
    Map<String, Object?> args,
    String key, {
    required int maxLen,
  }) {
    final raw = args[key];
    if (raw is! String || raw.trim().isEmpty) {
      return (
        value: null,
        error: LocalApiResponse.error(
          HttpStatus.badRequest,
          'Missing required non-empty string argument "$key".',
        ),
      );
    }
    final trimmed = raw.trim();
    if (trimmed.length > maxLen) {
      return (
        value: null,
        error: LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "$key" exceeds maximum length of $maxLen characters.',
        ),
      );
    }
    return (value: trimmed, error: null);
  }

  static ({String? value, LocalApiResponse? error}) _optionalBoundedString(
    Map<String, Object?> args,
    String key, {
    required int maxLen,
  }) {
    if (!args.containsKey(key)) return (value: null, error: null);
    final raw = args[key];
    if (raw is! String || raw.trim().isEmpty) {
      return (
        value: null,
        error: LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "$key" must be a non-empty string when provided.',
        ),
      );
    }
    final trimmed = raw.trim();
    if (trimmed.length > maxLen) {
      return (
        value: null,
        error: LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "$key" exceeds maximum length of $maxLen characters.',
        ),
      );
    }
    return (value: trimmed, error: null);
  }

  static ({List<String>? value, LocalApiResponse? error})
  _optionalBoundedStringList(
    Map<String, Object?> args,
    String key, {
    required int maxItems,
    required int maxItemLen,
    int minItems = 0,
  }) {
    if (!args.containsKey(key)) return (value: null, error: null);
    final raw = args[key];
    if (raw is! List<Object?>) {
      return (
        value: null,
        error: LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "$key" must be an array of strings.',
        ),
      );
    }
    if (raw.length < minItems || raw.length > maxItems) {
      return (
        value: null,
        error: LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "$key" must contain between $minItems and $maxItems items.',
        ),
      );
    }
    final out = <String>[];
    for (final item in raw) {
      if (item is! String || item.trim().isEmpty) {
        return (
          value: null,
          error: LocalApiResponse.error(
            HttpStatus.badRequest,
            'Every entry in "$key" must be a non-empty string.',
          ),
        );
      }
      final trimmed = item.trim();
      if (trimmed.length > maxItemLen) {
        return (
          value: null,
          error: LocalApiResponse.error(
            HttpStatus.badRequest,
            'Entries in "$key" must be <= $maxItemLen characters.',
          ),
        );
      }
      out.add(trimmed);
    }
    return (value: List<String>.unmodifiable(out), error: null);
  }
}
