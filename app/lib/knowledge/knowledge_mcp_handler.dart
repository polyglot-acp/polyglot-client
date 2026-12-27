import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import '../infra/local_mcp_extension.dart';
import '../infra/polyglot_local_api_server.dart';
import 'knowledge_service.dart';

/// Opt-in ADR 0016 taxonomy MCP extension handler mounting the 5 canonical
/// `polyglot_taxonomy_*` tools onto Desktop's local MCP server and Hub
/// `node.mcp.call` router.
///
/// Tool names and schemas mirror `polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs`
/// verbatim:
/// - `polyglot_taxonomy_catalog`
/// - `polyglot_taxonomy_list_sessions`
/// - `polyglot_taxonomy_file_session`
/// - `polyglot_taxonomy_upsert_folder`
/// - `polyglot_taxonomy_compact`
final class KnowledgeMcpHandler implements LocalMcpExtensionProvider {
  KnowledgeMcpHandler({required this.knowledgeService});

  static const String toolCatalog = 'polyglot_taxonomy_catalog';
  static const String toolListSessions = 'polyglot_taxonomy_list_sessions';
  static const String toolFileSession = 'polyglot_taxonomy_file_session';
  static const String toolUpsertFolder = 'polyglot_taxonomy_upsert_folder';
  static const String toolCompact = 'polyglot_taxonomy_compact';

  static const Set<String> _ownedTools = <String>{
    toolCatalog,
    toolListSessions,
    toolFileSession,
    toolUpsertFolder,
    toolCompact,
  };

  final KnowledgeService knowledgeService;

  @override
  bool handlesTool(String toolName) => _ownedTools.contains(toolName);

  @override
  List<Map<String, Object?>> get toolDefinitions => _toolDefinitions;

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
      default:
        return null;
    }
  }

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
    final sessionId = rawSessionId.trim();
    final rawSourceNodeId = args['sourceNodeId'];
    final sourceNodeId =
        rawSourceNodeId is String && rawSourceNodeId.trim().isNotEmpty
        ? rawSourceNodeId.trim()
        : knowledgeService.authorityNodeId;

    final anchor = SourceAnchor(nodeId: sourceNodeId, sessionId: sessionId);
    final opFields = <String, Object?>{
      'anchor': anchor.toJson(),
      if (args.containsKey('folderId')) 'folderId': args['folderId'],
      if (args['tags'] is List) 'tags': args['tags'],
      if (args['proposeNewTags'] is List)
        'proposeNewTags': args['proposeNewTags'],
      if (args.containsKey('digestSummary'))
        'digestSummary': args['digestSummary'],
      if (args['userPinned'] is bool) 'userPinned': args['userPinned'],
    };

    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final patchId = knowledgeService.generateId('patch-file');
    final patch = CurationPatch(
      patchId: patchId,
      clientOpId: knowledgeService.generateId('op-file'),
      baseRev: knowledgeService.currentRev,
      actor: CurationActor.agent,
      deviceId: knowledgeService.authorityNodeId,
      ops: <CurationOp>[CurationOp(op: 'file_session', fields: opFields)],
      reason: 'mcp_file_session',
      createdAtMs: nowMs,
    );

    final result = knowledgeService.commitPatch(patch);
    if (!result.ok) {
      return LocalApiResponse(
        statusCode: HttpStatus.conflict,
        body: <String, Object?>{
          ...result.toJson(),
          'patchId': patchId,
        },
      );
    }

    final overlay = knowledgeService.store.getOverlay(anchor.sessionKey);
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'rev': result.rev,
      'patchId': patchId,
      'appliedOpCount': result.appliedOpCount,
      'skippedOpCount': result.skippedOpCount,
      'overlay': overlay?.toJson(),
    });
  }

  LocalApiResponse _handleUpsertFolder(Map<String, Object?> args) {
    final rawFolderId = args['folderId'];
    final hasExistingId =
        rawFolderId is String && rawFolderId.trim().isNotEmpty;
    final folderId = hasExistingId
        ? rawFolderId.trim()
        : knowledgeService.generateId('fld');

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

    final ops = <CurationOp>[];
    if (name.isNotEmpty || !shouldArchive) {
      ops.add(
        CurationOp(
          op: 'upsert_folder',
          fields: <String, Object?>{
            'folderId': folderId,
            if (name.isNotEmpty) 'name': name,
            if (args.containsKey('icon')) 'icon': args['icon'],
            if (args.containsKey('colorToken'))
              'colorToken': args['colorToken'],
            if (args['scope'] is String) 'scope': args['scope'],
            if (args['retention'] is String) 'retention': args['retention'],
            if (args['autoFile'] is bool) 'autoFile': args['autoFile'],
            if (args['radarEligible'] is bool)
              'radarEligible': args['radarEligible'],
            if (args['anchorTags'] is List) 'anchorTags': args['anchorTags'],
          },
        ),
      );
    }
    if (shouldArchive) {
      ops.add(
        CurationOp(
          op: 'archive_folder',
          fields: <String, Object?>{'folderId': folderId},
        ),
      );
    }

    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final patchId = knowledgeService.generateId('patch-folder');
    final patch = CurationPatch(
      patchId: patchId,
      clientOpId: knowledgeService.generateId('op-folder'),
      baseRev: knowledgeService.currentRev,
      actor: CurationActor.agent,
      deviceId: knowledgeService.authorityNodeId,
      ops: ops,
      reason: shouldArchive ? 'mcp_archive_folder' : 'mcp_upsert_folder',
      createdAtMs: nowMs,
    );

    final result = knowledgeService.commitPatch(patch);
    if (!result.ok) {
      return LocalApiResponse(
        statusCode: HttpStatus.conflict,
        body: result.toJson(),
      );
    }

    final folder = knowledgeService.store.getFolder(folderId);
    if (result.appliedOpCount == 0 && folder == null) {
      return LocalApiResponse(
        statusCode: HttpStatus.conflict,
        body: <String, Object?>{
          'ok': false,
          'rev': result.rev,
          'conflictCode': 'folder_cap_reached',
          'error':
              'Folder could not be created (active folder cap ${KnowledgeGuardrails.activeFolderSoftCap} reached).',
        },
      );
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'rev': result.rev,
      'patchId': patchId,
      'appliedOpCount': result.appliedOpCount,
      'skippedOpCount': result.skippedOpCount,
      'folder': folder?.toJson(),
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
          statusCode: result.conflictCode == 'undo_snapshot_missing'
              ? HttpStatus.notFound
              : HttpStatus.conflict,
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
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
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
        statusCode: HttpStatus.conflict,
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

  static const List<Map<String, Object?>> _toolDefinitions =
      <Map<String, Object?>>[
        <String, Object?>{
          'name': toolCatalog,
          'description':
              'Inspect the current tenant\'s active logical topic folders (with scope, retention, autoFile, radarEligible policies and anchor tags), canonical low-cardinality tags (usage count, lastUsedAtMs, status), tag aliases, and current revision. Returns a compact token-bounded catalog (< 500 tokens typical) so agents reuse existing folders and canonical tags before proposing new ones.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'includeArchived': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, include archived topic folders in the returned catalog. Defaults to false.',
              },
              'includePruned': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, include pruned historical tags alongside active canonical tags. Defaults to false.',
              },
            },
          },
        },
        <String, Object?>{
          'name': toolListSessions,
          'description':
              'List cross-node session taxonomy overlays filtered by logical topic folder, canonical tag (aliases are transparently folded), folder retention state, or recent time window. Returns each session\'s SourceAnchor (nodeId, sessionId), folderId, topicTags, 1-line digestSummary, and userPinned flag.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'folderId': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional logical topic folder ID to filter by. Use "__inbox__" to list unfiled Inbox sessions.',
              },
              'tag': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional tag name or alias to filter by; known aliases are automatically resolved to their canonical tag ID.',
              },
              'retention': <String, Object?>{
                'type': 'string',
                'enum': <String>['active', 'parked', 'archived'],
                'description':
                    'Optional folder retention filter ("active", "parked", or "archived").',
              },
              'sinceMs': <String, Object?>{
                'type': 'integer',
                'minimum': 0,
                'description':
                    'Optional UTC epoch milliseconds lower bound on session overlay updatedAtMs.',
              },
              'limit': <String, Object?>{
                'type': 'integer',
                'minimum': 1,
                'maximum': 200,
                'description':
                    'Maximum number of session overlays to return (1..=200, default 50).',
              },
            },
          },
        },
        <String, Object?>{
          'name': toolFileSession,
          'description':
              'File a session into a logical topic folder, attach canonical low-cardinality tags (max 5 tags per session; aliases fold transparently), and update its 1-line digest summary (<= 140 chars). Respects human authority: when userPinned=true, automated agent calls cannot overwrite folderId or unpin the session.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['sessionId'],
            'properties': <String, Object?>{
              'sessionId': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'description': 'Target session ID to file or tag.',
              },
              'sourceNodeId': <String, Object?>{
                'type': 'string',
                'description':
                    'Node ID hosting the target session (part of SourceAnchor). Defaults to the local node ID when omitted.',
              },
              'folderId': <String, Object?>{
                'type': 'string',
                'description':
                    'Target logical topic folder ID. Omit to keep current folder assignment unchanged, or pass empty string to return the session to Inbox.',
              },
              'tags': <String, Object?>{
                'type': 'array',
                'maxItems': 5,
                'items': <String, Object?>{'type': 'string', 'minLength': 1},
                'description':
                    'Existing canonical tag names or aliases to attach (aliases fold transparently; capped at 5 tags per session).',
              },
              'proposeNewTags': <String, Object?>{
                'type': 'array',
                'maxItems': 2,
                'items': <String, Object?>{'type': 'string', 'minLength': 1},
                'description':
                    'Optional brand-new tag names proposed when no existing canonical tag fits (hard cap of 2 new tag proposals per call).',
              },
              'digestSummary': <String, Object?>{
                'type': 'string',
                'maxLength': 140,
                'description':
                    'Optional 1-line glanceable session digest summary (<= 140 characters) surfaced in the Active Context Radar and folder views.',
              },
              'userPinned': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Optional pin flag protecting the session\'s folder assignment from automated recategorization.',
              },
            },
          },
        },
        <String, Object?>{
          'name': toolUpsertFolder,
          'description':
              'Create, update, or archive a logical topic folder with explicit isolation/retention policy and anchor tags. Enforces the active folder soft cap (24 active folders) to preserve visual glanceability across Desktop and Mobile.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['name'],
            'properties': <String, Object?>{
              'folderId': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'description':
                    'Existing folder ID to update. Omit to create a new logical topic folder.',
              },
              'name': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'description':
                    'Human-readable folder display name (short, glanceable title without cryptic IDs).',
              },
              'icon': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional semantic icon token (e.g. "sports_tennis", "code", "book").',
              },
              'colorToken': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional theme palette token (e.g. "amber", "cyan", "violet").',
              },
              'scope': <String, Object?>{
                'type': 'string',
                'enum': <String>['isolated', 'personalMesh'],
                'description':
                    'Cross-session context policy: "isolated" blocks cross-session radar bleed; "personalMesh" allows 1-line digest sharing across personal nodes.',
              },
              'retention': <String, Object?>{
                'type': 'string',
                'enum': <String>['active', 'parked', 'archived'],
                'description':
                    'Folder lifecycle state: "active" (top-level), "parked" (collapsed), or "archived" (hidden from default views).',
              },
              'autoFile': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, agents may automatically file matching sessions into this folder.',
              },
              'radarEligible': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true (and scope is "personalMesh"), sessions in this folder may contribute 1-line digests to the Active Context Radar.',
              },
              'anchorTags': <String, Object?>{
                'type': 'array',
                'items': <String, Object?>{'type': 'string', 'minLength': 1},
                'description':
                    'Canonical tag names or IDs associated with this folder for automatic filing and Inbox promotion.',
              },
              'archive': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, soft-archives the folder without deleting any underlying sessions.',
              },
            },
          },
        },
        <String, Object?>{
          'name': toolCompact,
          'description':
              'Run deterministic taxonomy compaction (synonym folding into TagAlias, 30-day cold single-use orphan tag pruning, and Inbox tag-cluster folder promotion), preview compaction proposals in dryRun evaluation mode, or undo a previously applied compaction patch by patchId.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['mode'],
            'properties': <String, Object?>{
              'mode': <String, Object?>{
                'type': 'string',
                'enum': <String>['dryRun', 'apply', 'undo'],
                'description':
                    'Compaction action: "dryRun" evaluates and returns a CompactionEvalReport without mutating state; "apply" commits a reversible autoWithUndo patch guarded by expectedRev CAS; "undo" reverts a prior patchId.',
              },
              'expectedRev': <String, Object?>{
                'type': 'integer',
                'minimum': 0,
                'description':
                    'Optimistic CAS revision guard for mode="apply"; if the Primary Knowledge Authority advanced past expectedRev, commit fails cleanly with conflictCode="compaction_stale".',
              },
              'undoPatchId': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'description':
                    'Target curation patchId to revert when mode="undo".',
              },
              'synonymMerges': <String, Object?>{
                'type': 'array',
                'items': <String, Object?>{
                  'type': 'object',
                  'required': <String>['aliasNormalized', 'canonicalTagId'],
                  'properties': <String, Object?>{
                    'aliasNormalized': <String, Object?>{
                      'type': 'string',
                      'minLength': 1,
                      'description':
                          'Normalized synonym tag string to fold into canonicalTagId.',
                    },
                    'canonicalTagId': <String, Object?>{
                      'type': 'string',
                      'minLength': 1,
                      'description':
                          'Target canonical tag ID that absorbs aliasNormalized.',
                    },
                    'reason': <String, Object?>{
                      'type': 'string',
                      'description':
                          'Optional human-readable merge rationale recorded in TagAlias.',
                    },
                  },
                },
                'description':
                    'Optional explicit alias-to-canonical tag merges proposed during compaction.',
              },
            },
          },
        },
      ];
}
