part of 'polyglot_local_api_server.dart';

/// Additional built-in Desktop MCP tool schema definitions (`polyglot_branch_*`
/// and `polyglot_set_ui_mode`).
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
        'name': 'polyglot_set_ui_mode',
        'description':
            'Switch or query the Polyglot interface mode between "room" (hides agent chain-of-thought reasoning cards) and "studio" (shows agent chain-of-thought reasoning cards) without mutating stored transcript history. Omit "mode" to query the current mode.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'mode': <String, Object?>{
              'type': 'string',
              'enum': <String>['room', 'studio'],
              'description':
                  'Target interface mode ("room" hides chain-of-thought cards; "studio" shows them). Omit to query the current mode.',
            },
            'force': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Optional parity flag accepted alongside Mobile clients.',
            },
          },
        },
      },
    ];

/// Handles `polyglot_set_ui_mode` MCP invocations by mapping `"room"`/`"studio"`
/// onto Desktop's global chain-of-thought visibility toggle while preserving
/// Mobile's canonical wire response fields.
Future<LocalApiResponse> _handleSetUiModeMcpTool({
  required PolyglotLocalApiDelegate delegate,
  required Map<String, Object?> args,
}) async {
  final rawMode = args['mode'];
  final rawForce = args['force'];
  if (rawForce != null && rawForce is! bool) {
    return LocalApiResponse.error(
      HttpStatus.badRequest,
      'Argument "force" must be a boolean when provided.',
    );
  }
  bool? targetVisible;
  if (rawMode != null) {
    if (rawMode is! String) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Argument "mode" must be "room" or "studio" when provided.',
      );
    }
    final normalizedMode = rawMode.trim().toLowerCase();
    if (normalizedMode == 'room') {
      targetVisible = false;
    } else if (normalizedMode == 'studio') {
      targetVisible = true;
    } else {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Argument "mode" must be "room" or "studio" when provided.',
      );
    }
  }
  final force = rawForce == true;
  final rawResp = await delegate.setChainOfThoughtVisibility(
    visible: targetVisible,
  );
  if (!rawResp.isSuccess) return rawResp;

  final currentVisible = rawResp.body['showChainOfThought'] is bool
      ? rawResp.body['showChainOfThought']! as bool
      : (targetVisible ?? true);
  final previousVisible = rawResp.body['previous'] is bool
      ? rawResp.body['previous']! as bool
      : currentVisible;
  final currentMode = currentVisible ? 'studio' : 'room';
  final previousMode = previousVisible ? 'studio' : 'room';
  final changed = rawResp.body['changed'] is bool
      ? rawResp.body['changed']! as bool
      : currentVisible != previousVisible;
  return LocalApiResponse.ok(<String, Object?>{
    'ok': true,
    'mode': currentMode,
    'currentMode': currentMode,
    'previousMode': previousMode,
    'applied': targetVisible != null,
    'changed': changed,
    'visible': currentVisible,
    'showChainOfThought': currentVisible,
    'previousShowChainOfThought': previousVisible,
    if (force) 'forced': true,
  });
}
