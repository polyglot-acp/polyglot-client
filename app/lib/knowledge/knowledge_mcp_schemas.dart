/// Canonical ADR 0016 Stage 1 (`polyglot_taxonomy_*`) and Stage 2
/// (`polyglot_kb_*`) MCP tool schema definitions.
///
/// Origin: `polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs` (`ADR 0016`).
/// Invariant: Tool names, required arrays, `additionalProperties` flags, enum
/// values, string/array/integer bounds, and MCP annotations MUST stay in exact
/// parity with `acpd-core` (enforced by `knowledge_mcp_handler_test.dart`).
library;

// Stage 1 taxonomy canonical tool names.
const String kToolTaxonomyCatalog = 'polyglot_taxonomy_catalog';
const String kToolTaxonomyListSessions = 'polyglot_taxonomy_list_sessions';
const String kToolTaxonomyFileSession = 'polyglot_taxonomy_file_session';
const String kToolTaxonomyUpsertFolder = 'polyglot_taxonomy_upsert_folder';
const String kToolTaxonomyCompact = 'polyglot_taxonomy_compact';

// Stage 2 Knowledge Base canonical tool names.
const String kToolKbCrystallize = 'polyglot_kb_crystallize';
const String kToolKbSearch = 'polyglot_kb_search';
const String kToolKbRead = 'polyglot_kb_read';
const String kToolKbLinkEdge = 'polyglot_kb_link_edge';
const String kToolKbConsolidate = 'polyglot_kb_consolidate';

// Stage 2 protocol schema bounds (mirrored from `acpd-core/src/mcp/extensions.rs`).
const int kKbMaxIdentifierLen = 128;
const int kKbMaxTitleLen = 160;
const int kKbMaxSummaryLen = 4000;
const int kKbMaxEntityLen = 160;
const int kKbMaxEntities = 32;
const int kKbMaxTagLen = 64;
const int kKbMaxTagsPerCard = 5;
const int kKbMaxAnchorsPerCard = 24;
const int kKbMaxSearchQueryLen = 512;
const int kKbMaxSearchLimit = 50;
const int kKbMaxReasonLen = 280;
const int kKbMaxConsolidateCandidates = 25;

const Map<String, Object?> _readOnlyAnnotations = <String, Object?>{
  'readOnlyHint': true,
  'destructiveHint': false,
  'idempotentHint': true,
  'openWorldHint': false,
};

const Map<String, Object?> _idempotentWriteAnnotations = <String, Object?>{
  'readOnlyHint': false,
  'destructiveHint': false,
  'idempotentHint': true,
  'openWorldHint': false,
};

const Map<String, Object?> _taxonomyNodeIdProperty = <String, Object?>{
  'type': 'string',
  'description':
      'Optional target Primary Knowledge Authority node ID (from polyglot_list_nodes). Omit to target the local knowledge authority.',
};

const Map<String, Object?> _kbNodeIdProperty = <String, Object?>{
  'type': 'string',
  'minLength': 1,
  'maxLength': kKbMaxIdentifierLen,
  'description':
      'Optional target Primary Knowledge Authority node ID (from polyglot_list_nodes). Omit to target the local knowledge authority.',
};

/// All 10 ADR 0016 host extension tool definitions in deterministic order:
/// 5 Stage 1 `polyglot_taxonomy_*` tools followed by 5 Stage 2 `polyglot_kb_*`
/// tools.
const List<Map<String, Object?>> knowledgeMcpToolDefinitions =
    <Map<String, Object?>>[
      // -----------------------------------------------------------------------
      // Stage 1: polyglot_taxonomy_*
      // -----------------------------------------------------------------------
      <String, Object?>{
        'name': kToolTaxonomyCatalog,
        'description':
            'Inspect the current tenant\'s active logical topic folders (with scope, retention, autoFile, radarEligible policies and anchor tags), canonical low-cardinality tags (usage count, lastUsedAtMs, status), tag aliases, and current revision. Returns a compact token-bounded catalog (< 500 tokens typical) so agents reuse existing folders and canonical tags before proposing new ones.',
        'annotations': _readOnlyAnnotations,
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
            'nodeId': _taxonomyNodeIdProperty,
          },
        },
      },
      <String, Object?>{
        'name': kToolTaxonomyListSessions,
        'description':
            'List cross-node session taxonomy overlays filtered by logical topic folder, canonical tag (aliases are transparently folded), folder retention state, or recent time window. Returns each session\'s SourceAnchor (nodeId, sessionId), folderId, topicTags, 1-line digestSummary, and userPinned flag.',
        'annotations': _readOnlyAnnotations,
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
            'nodeId': _taxonomyNodeIdProperty,
          },
        },
      },
      <String, Object?>{
        'name': kToolTaxonomyFileSession,
        'description':
            'File a session into a logical topic folder, attach canonical low-cardinality tags (max 5 tags per session; aliases fold transparently), and update its 1-line digest summary (<= 140 chars). Respects human authority: when userPinned=true, automated agent calls cannot overwrite folderId or unpin the session.',
        'annotations': _idempotentWriteAnnotations,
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
            'nodeId': _taxonomyNodeIdProperty,
          },
        },
      },
      <String, Object?>{
        'name': kToolTaxonomyUpsertFolder,
        'description':
            'Create, update, or archive a logical topic folder with explicit isolation/retention policy and anchor tags. Enforces the active folder soft cap (24 active folders) to preserve visual glanceability across Desktop and Mobile.',
        'annotations': _idempotentWriteAnnotations,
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
                  'Folder lifecycle state: "active" (top-level), "parked" (collapsed), or "archived" (soft-archived without deleting underlying sessions).',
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
            'nodeId': _taxonomyNodeIdProperty,
          },
        },
      },
      <String, Object?>{
        'name': kToolTaxonomyCompact,
        'description':
            'Run deterministic taxonomy compaction (synonym folding into TagAlias, 30-day cold single-use orphan tag pruning, and Inbox tag-cluster folder promotion), preview compaction proposals in dryRun evaluation mode, or undo a previously applied compaction patch by patchId.',
        'annotations': _idempotentWriteAnnotations,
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
            'nodeId': _taxonomyNodeIdProperty,
          },
        },
      },

      // -----------------------------------------------------------------------
      // Stage 2: polyglot_kb_* (exact parity with acpd-core/src/mcp/extensions.rs)
      // -----------------------------------------------------------------------
      <String, Object?>{
        'name': kToolKbCrystallize,
        'description':
            'Capture or update an atomic KnowledgeCard (verified conclusion, decision, or root cause) or synthesized Auto-MOC card in the Primary Knowledge Authority. Preserves verbatim technical entities[] for FTS5 grounding, caps topicTags[] at 5 canonical tags (aliases fold transparently), attaches exact SourceAnchor back-links (nodeId, sessionId, optional entryId), and respects userPinned protection.',
        'annotations': _idempotentWriteAnnotations,
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['title', 'summary'],
          'additionalProperties': false,
          'properties': <String, Object?>{
            'cardId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description':
                  'Optional existing KnowledgeCard ID to update in place. Omit to crystallize a new card.',
            },
            'title': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxTitleLen,
              'description':
                  'Concise, glanceable card headline summarizing the distilled takeaway (1..=160 characters).',
            },
            'summary': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxSummaryLen,
              'description':
                  'Distilled card body preserving exact technical reasoning (1..=4000 characters). For cardKind="moc", every bullet must cite at least one valid [#card_id].',
            },
            'entities': <String, Object?>{
              'type': 'array',
              'maxItems': kKbMaxEntities,
              'items': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': kKbMaxEntityLen,
              },
              'description':
                  'Optional verbatim technical tokens (symbol names, error codes, CLI flags, API routes, file paths) indexed by FTS5 to prevent summary decay (max 32 items).',
            },
            'topicTags': <String, Object?>{
              'type': 'array',
              'maxItems': kKbMaxTagsPerCard,
              'items': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': kKbMaxTagLen,
              },
              'description':
                  'Optional canonical low-cardinality tag names or aliases (aliases fold transparently; hard cap of 5 tags per card).',
            },
            'folderId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description':
                  'Optional logical topic folder ID (Space). Omit to leave the card in Inbox or preserve its current folder on update.',
            },
            'anchors': <String, Object?>{
              'type': 'array',
              'maxItems': kKbMaxAnchorsPerCard,
              'items': <String, Object?>{
                'type': 'object',
                'required': <String>['nodeId', 'sessionId'],
                'additionalProperties': false,
                'properties': <String, Object?>{
                  'nodeId': <String, Object?>{
                    'type': 'string',
                    'minLength': 1,
                    'maxLength': kKbMaxIdentifierLen,
                    'description':
                        'Polyglot node ID hosting the originating session.',
                  },
                  'sessionId': <String, Object?>{
                    'type': 'string',
                    'minLength': 1,
                    'maxLength': kKbMaxIdentifierLen,
                    'description':
                        'Originating session ID providing provenance evidence.',
                  },
                  'entryId': <String, Object?>{
                    'type': 'string',
                    'minLength': 1,
                    'maxLength': kKbMaxIdentifierLen,
                    'description':
                        'Optional specific transcript entry ID for one-tap jump portal precision.',
                  },
                },
              },
              'description':
                  'SourceAnchor coordinates (up to 24) linking this card back to immutable originating session evidence. Must contain at least 1 anchor when cardKind is "atomic" (or omitted); may be omitted or empty for cardKind="moc" grounded via [#card_id] citations.',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description':
                  'Optional environment or context scope identifier (e.g. "acme-demo-v1", "android-pda") used to prevent false cross-context supersedence.',
            },
            'userPinned': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Optional lock flag protecting the card from automated agent/librarian edits or consolidation rewrites.',
            },
            'cardKind': <String, Object?>{
              'type': 'string',
              'enum': <String>['atomic', 'moc'],
              'description':
                  'Optional card classification: "atomic" (default, single distilled insight) or "moc" (Map of Content hub citing member cards).',
            },
            'nodeId': _kbNodeIdProperty,
          },
        },
      },
      <String, Object?>{
        'name': kToolKbSearch,
        'description':
            'Run bounded local FTS5 full-text and canonical tag search across KnowledgeCards (atomic cards and Auto-MOCs). Matches titles, summaries, and verbatim technical entities[] without scanning full transcripts.',
        'annotations': _readOnlyAnnotations,
        'inputSchema': <String, Object?>{
          'type': 'object',
          'additionalProperties': false,
          'properties': <String, Object?>{
            'query': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxSearchQueryLen,
              'description':
                  'Optional FTS5 search query matched against card titles, summaries, and verbatim technical entities[] (1..=512 characters).',
            },
            'folderId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description':
                  'Optional logical topic folder ID filter. Use "__inbox__" to restrict search to unfiled cards.',
            },
            'tags': <String, Object?>{
              'type': 'array',
              'maxItems': kKbMaxTagsPerCard,
              'items': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': kKbMaxTagLen,
              },
              'description':
                  'Optional canonical tag names or aliases to filter by (aliases fold transparently; max 5 tags).',
            },
            'cardKind': <String, Object?>{
              'type': 'string',
              'enum': <String>['atomic', 'moc'],
              'description': 'Optional card kind filter ("atomic" or "moc").',
            },
            'includeArchived': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, include cards inside archived folders or soft-deleted tombstones. Defaults to false.',
            },
            'limit': <String, Object?>{
              'type': 'integer',
              'minimum': 1,
              'maximum': kKbMaxSearchLimit,
              'description':
                  'Maximum number of matching cards to return (1..=50, default 10).',
            },
            'nodeId': _kbNodeIdProperty,
          },
        },
      },
      <String, Object?>{
        'name': kToolKbRead,
        'description':
            'Read a specific KnowledgeCard (atomic card or Auto-MOC) by cardId, optionally including its active typed graph edges and SourceAnchor coordinates for transcript jump portals.',
        'annotations': _readOnlyAnnotations,
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['cardId'],
          'additionalProperties': false,
          'properties': <String, Object?>{
            'cardId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description':
                  'Unique identifier of the KnowledgeCard to inspect.',
            },
            'includeEdges': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true (default), include active typed KnowledgeEdges connected to this card.',
            },
            'includeAnchors': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true (default), include full SourceAnchor coordinates (nodeId, sessionId, entryId) attached to this card.',
            },
            'nodeId': _kbNodeIdProperty,
          },
        },
      },
      <String, Object?>{
        'name': kToolKbLinkEdge,
        'description':
            'Create or reversibly soft-delete a typed directional KnowledgeEdge between two KnowledgeCards ("belongs_to_moc", "related_to", "supersedes", or "contradicts"). Never deletes or overwrites target cards; supports scope isolation to prevent false cross-environment supersedence.',
        'annotations': _idempotentWriteAnnotations,
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['fromCardId', 'toCardId', 'edgeType'],
          'additionalProperties': false,
          'properties': <String, Object?>{
            'fromCardId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description': 'Source KnowledgeCard ID for the directed edge.',
            },
            'toCardId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description':
                  'Target KnowledgeCard ID (or Auto-MOC card ID when edgeType="belongs_to_moc").',
            },
            'edgeType': <String, Object?>{
              'type': 'string',
              'enum': <String>[
                'belongs_to_moc',
                'related_to',
                'supersedes',
                'contradicts',
              ],
              'description':
                  'Canonical typed relationship kind between fromCardId and toCardId.',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description':
                  'Optional environment/context scope binding required to prevent cross-environment false supersedes edges.',
            },
            'reason': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxReasonLen,
              'description':
                  'Optional concise rationale recorded in the reversible curation patch log (1..=280 characters).',
            },
            'remove': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, soft-deletes (tombstones) the matching edge reversibly instead of creating or restoring it. Defaults to false.',
            },
            'nodeId': _kbNodeIdProperty,
          },
        },
      },
      <String, Object?>{
        'name': kToolKbConsolidate,
        'description':
            'Run O(1) two-stage Knowledge Base consolidation and grounded Auto-MOC synthesis ("dry_run" previews bounded Top-K proposals without mutating state; "apply" commits a GroundingValidator-checked reversible patch guarded by expectedRev CAS; "undo" reverts a prior patch by patchId).',
        'annotations': _idempotentWriteAnnotations,
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['mode'],
          'additionalProperties': false,
          'properties': <String, Object?>{
            'mode': <String, Object?>{
              'type': 'string',
              'enum': <String>['dry_run', 'apply', 'undo'],
              'description':
                  'Consolidation action: "dry_run" evaluates proposals without mutating state; "apply" commits a reversible grounded patch; "undo" reverts a prior patchId.',
            },
            'folderId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description':
                  'Optional logical topic folder ID restricting Stage A candidate retrieval.',
            },
            'candidateCardIds': <String, Object?>{
              'type': 'array',
              'minItems': 1,
              'maxItems': kKbMaxConsolidateCandidates,
              'items': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': kKbMaxIdentifierLen,
              },
              'description':
                  'Optional explicit bounded list of candidate KnowledgeCard IDs (1..=25) supplied to Stage B synthesis.',
            },
            'expectedRev': <String, Object?>{
              'type': 'integer',
              'minimum': 0,
              'description':
                  'Optimistic CAS revision guard for mode="apply"; fails cleanly with conflictCode="compaction_stale" if authority rev advanced.',
            },
            'patchId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': kKbMaxIdentifierLen,
              'description':
                  'Target curation patchId to revert when mode="undo".',
            },
            'maxCandidates': <String, Object?>{
              'type': 'integer',
              'minimum': 1,
              'maximum': kKbMaxConsolidateCandidates,
              'description':
                  'Upper bound on Stage A local retrieval candidates (1..=25, default 8) to preserve O(1) constant-token consolidation.',
            },
            'nodeId': _kbNodeIdProperty,
          },
        },
      },
    ];
