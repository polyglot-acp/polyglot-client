import '../local_mcp_extension.dart';

/// Builds the full MCP `tools/list` catalog exposed by `PolyglotLocalApiServer`,
/// combining `polyglot_list_nodes`, all built-in desktop `polyglot_*` tools,
/// and any registered [extensions], while dynamically injecting the optional
/// remote-forwarding `nodeId` parameter into every forwardable tool schema.
List<Map<String, Object?>> buildLocalApiMcpToolDefinitions([
  List<LocalMcpExtensionProvider> extensions =
      const <LocalMcpExtensionProvider>[],
]) {
  const nodeIdSchema = <String, Object?>{
    'type': 'string',
    'description':
        'Optional remote Polyglot node ID (from polyglot_list_nodes). Omit to run locally on this desktop; set to execute on the specified remote desktop over the Relay Hub.',
  };
  final out = <Map<String, Object?>>[
    const <String, Object?>{
      'name': 'polyglot_list_nodes',
      'description':
          'List all online remote Polyglot desktop nodes connected to the Relay Hub along with their platform, projects, and sessions. Use the returned nodeId with any other polyglot_* tool to inspect sessions, read diffs, create projects/worktrees, or dispatch tasks across devices.',
      'annotations': <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
    },
  ];
  for (final raw in <Map<String, Object?>>[
    ...kCoreLocalApiMcpToolDefinitions,
    for (final ext in extensions) ...ext.toolDefinitions,
  ]) {
    final copy = Map<String, Object?>.of(raw);
    final schema = Map<String, Object?>.of(
      raw['inputSchema']! as Map<String, Object?>,
    );
    final props = Map<String, Object?>.of(
      (schema['properties'] as Map<String, Object?>?) ??
          const <String, Object?>{},
    );
    props['nodeId'] = nodeIdSchema;
    schema['properties'] = props;
    copy['inputSchema'] = schema;
    out.add(copy);
  }
  return out;
}

/// Declarative JSON-Schema definitions for all 18 forwardable built-in Desktop
/// MCP tools (`polyglot_*`). Combined with `polyglot_list_nodes` by
/// [buildLocalApiMcpToolDefinitions] to form the 19-tool core catalog.
const List<Map<String, Object?>> kCoreLocalApiMcpToolDefinitions =
    <Map<String, Object?>>[
      <String, Object?>{
        'name': 'polyglot_list_projects',
        'description':
            'List all logical projects registered in Polyglot\'s sidebar Projects list along with their discovered Git worktrees, linked workspaces, active workspace path, and session counts.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'refresh': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, re-run git worktree discovery for all Git projects before returning.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_add_project',
        'description':
            'Register a directory as a logical Project in Polyglot (automatically linking to an existing Project if the path is a Git worktree of an already-registered repo), or create the directory on disk when createIfMissing is true.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['path'],
          'properties': <String, Object?>{
            'path': <String, Object?>{
              'type': 'string',
              'description':
                  'Absolute directory path (leading ~ is expanded to the user home directory).',
            },
            'name': <String, Object?>{
              'type': 'string',
              'description': 'Optional display name alias shown in the sidebar.',
            },
            'createIfMissing': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, create the directory on disk if it does not already exist.',
            },
            'selectActive': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, also set this directory as the active workspace.',
            },
            'pinned': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, pin this project to the top of Projects.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_update_project',
        'description':
            'Rename a registered project\'s display alias or toggle its pinned state.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{
              'type': 'string',
              'description': 'Project id (or normalized root/worktree path).',
            },
            'name': <String, Object?>{
              'type': 'string',
              'description':
                  'New display name (pass empty string to reset to folder basename).',
            },
            'pinned': <String, Object?>{
              'type': 'boolean',
              'description': 'Pin or unpin the project.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_remove_project',
        'description':
            'Remove a project from Polyglot\'s sidebar Projects list without deleting any files or worktrees on disk.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{
              'type': 'string',
              'description': 'Project id (or normalized path).',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_list_worktrees',
        'description':
            'List all concrete workspaces (main checkout, Git worktrees, and linked folders) belonging to a Project.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['projectId'],
          'properties': <String, Object?>{
            'projectId': <String, Object?>{
              'type': 'string',
              'description': 'Project id or directory path.',
            },
            'refresh': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Re-query git worktree list --porcelain (default true).',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_create_worktree',
        'description':
            'Create a new Git worktree (or attach a linked workspace folder when kind="linked_folder") under a registered Project.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['projectId'],
          'properties': <String, Object?>{
            'projectId': <String, Object?>{
              'type': 'string',
              'description': 'Owning project id or root path.',
            },
            'branch': <String, Object?>{
              'type': 'string',
              'description': 'Git branch name for the new worktree.',
            },
            'path': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional target directory path (defaults to sibling <repo>-<branch> for Git worktrees; required when kind="linked_folder").',
            },
            'baseRef': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional base Git ref/commit when createBranch is true.',
            },
            'createBranch': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Whether to pass -b <branch> to git worktree add (default true).',
            },
            'selectActive': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Set the newly created worktree as the active workspace.',
            },
            'kind': <String, Object?>{
              'type': 'string',
              'description':
                  'Set to "linked_folder" to attach a non-Git workspace directory instead of creating a Git worktree.',
            },
            'createIfMissing': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When kind="linked_folder", create the directory on disk if missing.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_list_sessions',
        'description':
            'List Polyglot sessions with optional projectId, workspacePath, pinned, and limit filters.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'projectId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional project id filter (matches sessions across all worktrees of that project).',
            },
            'workspacePath': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional exact workspace/worktree directory filter.',
            },
            'pinned': <String, Object?>{
              'type': 'boolean',
              'description': 'Optional pinned status filter.',
            },
            'limit': <String, Object?>{
              'type': 'integer',
              'description': 'Maximum number of sessions to return.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_create_session',
        'description':
            'Create and optionally select a new Polyglot session attached to a Project root or specific worktree/workspace directory, with optional atomic initialPrompt dispatch and reasoningEffort configuration. Delegated turns automatically wake the parent session via orchestration.child_completed upon completion; do not poll with timers.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'projectId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional project id (defaults workspacePath to the project rootPath).',
            },
            'workspacePath': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional concrete workspace/worktree directory path for the new session.',
            },
            'agentId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional ACP agent profile id (defaults to Polyglot default agent).',
            },
            'title': <String, Object?>{
              'type': 'string',
              'description': 'Optional initial session title.',
            },
            'initialPrompt': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional first user prompt to dispatch atomically immediately after creating the session. Omit to create an empty session shell.',
            },
            'reasoningEffort': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional initial reasoning/thinking effort level (e.g. "low", "medium", "high", "xhigh") applied before dispatching initialPrompt.',
            },
            'notifyParentOnComplete': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Automatically wakes the calling parent session via orchestration.child_completed when initialPrompt finishes (defaults to true when invoked from a parent session).',
            },
            'select': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Whether to make the created session active in the UI (default true).',
            },
            'createFolderIfMissing': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true and workspacePath is provided, create and register the directory if missing.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_update_session',
        'description':
            'Update a Polyglot session\'s title, pinned status, workspace directory, or active selection.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{
              'type': 'string',
              'description': 'Session ID to update.',
            },
            'title': <String, Object?>{
              'type': 'string',
              'description': 'New display title.',
            },
            'pinned': <String, Object?>{
              'type': 'boolean',
              'description': 'Pin or unpin the session.',
            },
            'workspacePath': <String, Object?>{
              'type': 'string',
              'description':
                  'Workspace/worktree path to associate with the session (empty string clears folder).',
            },
            'select': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, switch the active UI view to this session.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_delete_session',
        'description': 'Close and delete a Polyglot session by ID.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': true,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{
              'type': 'string',
              'description': 'Session ID to delete.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_read_session',
        'description':
            'Read bounded transcript entries, active plan, and optional diff summaries from another Polyglot session by ID.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{
              'type': 'string',
              'description': 'Target Polyglot session ID.',
            },
            'tailTurns': <String, Object?>{
              'type': 'integer',
              'description':
                  'Return the last N user/assistant turns (default 12, max 100; ignored when fromEntry is set).',
            },
            'fromEntry': <String, Object?>{
              'type': 'integer',
              'description':
                  'Optional 0-based transcript entry offset for forward pagination.',
            },
            'maxEntries': <String, Object?>{
              'type': 'integer',
              'description':
                  'Maximum transcript entries to return (default 80, max 200).',
            },
            'includeThoughts': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Include collapsed agent reasoning blocks (default false).',
            },
            'includeToolOutput': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Include truncated tool call outputs (default false).',
            },
            'includePlan': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Include the session\'s current task plan (default true).',
            },
            'includeDiffs': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Include modified file diff summaries (default false).',
            },
            'maxCharsPerEntry': <String, Object?>{
              'type': 'integer',
              'description':
                  'Character cap per returned entry (default 8000, max 32000).',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'enum': <String>['mainline', 'branch', 'all_active'],
              'description':
                  'Transcript visibility scope: "mainline" (default, canonical active mainline only), "branch" (specific side branch via branchId), or "all_active". Detached tombstones are always hidden.',
            },
            'branchId': <String, Object?>{
              'type': 'string',
              'description': 'Target side branch ID when scope is "branch".',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_search_sessions',
        'description':
            'Full-text search across Polyglot sessions (titles and transcripts) using Polyglot\'s SQLite FTS5 index, optionally scoped to a projectId.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['query'],
          'properties': <String, Object?>{
            'query': <String, Object?>{
              'type': 'string',
              'description': 'Search keywords or phrase.',
            },
            'projectId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional project id to restrict matches to sessions belonging to that project (across all worktrees).',
            },
            'limit': <String, Object?>{
              'type': 'integer',
              'description':
                  'Maximum matching sessions to return (default 20, max 100).',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'enum': <String>['mainline', 'branch', 'all_active'],
              'description':
                  'Search scope: "mainline" (default), "branch", or "all_active".',
            },
            'branchId': <String, Object?>{
              'type': 'string',
              'description': 'Optional side branch ID when scope is "branch".',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_read_session_diffs',
        'description':
            'Read the structured list of file edits/diffs (and optionally bounded old/new text) produced in a Polyglot session.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{
              'type': 'string',
              'description': 'Target Polyglot session ID.',
            },
            'includeContent': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Include bounded oldText/newText bodies in addition to file path and line deltas (default false).',
            },
            'maxCharsPerDiff': <String, Object?>{
              'type': 'integer',
              'description':
                  'Character cap per oldText/newText field when includeContent is true (default 6000, max 24000).',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_send_to_session',
        'description':
            'Send a prompt to another Polyglot session (or create a new sibling session in a target project/workspace and dispatch to it). Governed by user approval policy, cycle detection, and recursion depth limits. Delegated async turns automatically wake the parent session via orchestration.child_completed upon completion; do not poll with timers.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['prompt'],
          'properties': <String, Object?>{
            'sessionId': <String, Object?>{
              'type': 'string',
              'description':
                  'Existing target Polyglot session ID. Omit to create a new sibling session using projectId or workspacePath.',
            },
            'projectId': <String, Object?>{
              'type': 'string',
              'description':
                  'Target project ID when creating a new sibling session (ignored if sessionId is supplied).',
            },
            'workspacePath': <String, Object?>{
              'type': 'string',
              'description':
                  'Target concrete workspace/worktree directory when creating a new sibling session.',
            },
            'agentId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional ACP agent profile id for a newly created sibling session.',
            },
            'title': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional title for a newly created sibling session.',
            },
            'prompt': <String, Object?>{
              'type': 'string',
              'description': 'Prompt text to dispatch to the target session.',
            },
            'waitForTurn': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, await the target turn completion (up to timeoutSec) and return the bounded assistant reply (default false).',
            },
            'timeoutSec': <String, Object?>{
              'type': 'integer',
              'description':
                  'Maximum seconds to wait when waitForTurn is true (default 120, range 5..600).',
            },
            'queueIfBusy': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true (default), enqueue the prompt if the target session is currently busy instead of returning 409.',
            },
            'select': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, switch Polyglot\'s active UI view to the target session (default false).',
            },
            'notifyParentOnComplete': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Automatically wakes the calling parent session via orchestration.child_completed when the delegated turn finishes (defaults to true when waitForTurn is false).',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_branch_fanout',
        'description':
            'Fan out a prompt in parallel to one or more models as isolated attached side branches on the current session (max_fanout_depth = 1). Read-only by default unless a target binds an isolated Git worktree with bypassPermissions=true.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': true,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['prompt', 'targets'],
          'properties': <String, Object?>{
            'sessionId': <String, Object?>{
              'type': 'string',
              'description':
                  'Target Polyglot session ID (defaults to the calling session when invoked via session-scoped MCP).',
            },
            'prompt': <String, Object?>{
              'type': 'string',
              'description':
                  'Prompt dispatched in parallel to each target model.',
            },
            'targets': <String, Object?>{
              'type': 'array',
              'description':
                  'List of 1–10 target provider IDs (strings) or target objects {agentProfileId, title?, worktreePath?, bypassPermissions?, configOverrides?}.',
              'items': <String, Object?>{},
            },
            'anchorEntryId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional mainline entry ID to anchor spawned branches to.',
            },
            'autoLand': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, auto-land short single-turn replies onto mainline upon completion. Defaults from user settings when both autoLand and returnPolicy are omitted.',
            },
            'returnPolicy': <String, Object?>{
              'type': 'string',
              'enum': <String>['direct', 'manual', 'agent_decided'],
              'description':
                  'Return policy for spawned side branches: "direct" (1-round auto-land onto main) or "manual" (isolated side branches where users can compare/adopt and branch agents can call polyglot_branch_return; legacy "agent_decided" is accepted identically to "manual").',
            },
            'waitForCompletion': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, wait until spawned branches finish their initial turn (bounded by timeoutSec) before returning branch previews.',
            },
            'timeoutSec': <String, Object?>{
              'type': 'integer',
              'description':
                  'Maximum seconds to wait when waitForCompletion is true (default 120, max 300).',
            },
          },
        },
      },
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
