part of 'polyglot_local_api_server.dart';

/// Additional built-in Desktop MCP tool schema definitions (`polyglot_branch_*`
/// and `polyglot_set_cot_visibility`).
const List<Map<String, Object?>> _extraMcpToolDefinitions =
    <Map<String, Object?>>[
      <String, Object?>{
        'name': 'polyglot_branch_return',
        'description':
            'Explicitly land a side branch back onto canonical mainline with a concise natural return message and a transcript index pointer back to the full branch history.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'sessionId': <String, Object?>{
              'type': 'string',
              'description': 'Owning session ID (defaults to calling session).',
            },
            'branchId': <String, Object?>{
              'type': 'string',
              'description':
                  'Side branch ID to land onto mainline (optional when invoked from a branch-scoped MCP URL; defaults to the calling branch).',
            },
            'summary': <String, Object?>{
              'type': 'string',
              'description':
                  'Concise natural message to post onto mainline; omit to use the branch reply directly when within threshold.',
            },
            'disposeUpstream': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true (default), close and delete the upstream provider session if supported.',
            },
            'switchAdopted': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, replace an already-adopted sibling reply at the same anchor in place.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_branch_peek',
        'description':
            'Pull active mainline delta entries, sibling landed summary indices, and optional full sibling peer transcript entries strictly on demand.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'sessionId': <String, Object?>{
              'type': 'string',
              'description': 'Owning session ID (defaults to calling session).',
            },
            'branchId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional side branch ID to compute mainline delta from.',
            },
            'sinceEntryId': <String, Object?>{
              'type': 'string',
              'description': 'Optional mainline entry ID cursor.',
            },
            'includeSiblingSummaries': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Whether to include sibling branch summary indices (default true).',
            },
            'readBranchId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional sibling branchId to read full peer transcript entries on demand.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_set_cot_visibility',
        'description':
            'Show or hide agent chain-of-thought (CoT) reasoning cards in the Polyglot UI (global display toggle; stored transcript history is never mutated). Omit "visible" to query the current state.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'visible': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, show agent thought cards; when false, hide them across transcripts, landed traces, and side branches. Omit to query the current setting.',
            },
          },
        },
      },
    ];
