import 'package:material_ui/material_ui.dart';

import 'polyglot_phone_tool_presenter.dart';
import 'polyglot_tool_models.dart';
import 'polyglot_tool_payload_reader.dart';

/// Strictly classifies Polyglot-owned built-in MCP tool calls into crisp
/// cross-platform presentation models while leaving 3rd-party MCP tools
/// untouched (`null`).
abstract final class PolyglotToolPresenter {
  static const Set<String> _sessionPortalTools = <String>{
    'polyglot_create_session',
    'polyglot_send_to_session',
    'polyglot_read_session',
    'polyglot_read_session_diffs',
    'polyglot_branch_fanout',
    'polyglot_branch_peek',
  };

  static const Set<String> _uiControlTools = <String>{
    'polyglot_set_ui_mode',
    'polyglot_set_cot_visibility',
    'polyglot_set_reasoning_effort',
  };

  static const Set<String> _deviceControlTools = <String>{
    'pu_screenshot',
    'pu_click',
    'pu_swipe',
    'pu_type',
    'pu_open_app',
    'pu_batch',
    'pu_ui_tree',
    'pu_key',
    'pu_list_apps',
    'pu_status',
  };

  static const Set<String> _allCanonicalTools = <String>{
    ..._sessionPortalTools,
    ..._uiControlTools,
    ..._deviceControlTools,
  };

  static const Set<String> _excludedKinds = <String>{
    'read',
    'edit',
    'delete',
    'move',
    'search',
    'execute',
  };

  static const Set<String> _genericWrapperTitles = <String>{
    'call_mcp_tool',
    'use_mcp_tool',
    'mcp_tool',
    'mcp',
    'tool',
  };

  static const List<String> _wrapperEnvelopeKeys = <String>[
    'arguments',
    'input',
    'params',
    'args',
    'serverName',
    'server_name',
  ];

  static final RegExp _fileExtensionPattern = RegExp(
    r'\.(json|ya?ml|toml|md|txt|dart|rs|ts|tsx|js|jsx|py|go|sh|ps1|xml|ini|cfg|log)\b',
  );
  static final RegExp _windowsDrivePattern = RegExp(r'^[a-z]:');
  static final RegExp _serverPrefixPattern = RegExp(r'^[a-z0-9_-]+$');
  static final RegExp _mcpSeparatorPattern = RegExp(r'__|[:.]');
  static final RegExp _leadingPrefixPattern = RegExp(
    r'^(?:tool|mcp)\s*[:\s]\s*',
  );

  /// Classifies a tool invocation into a [PolyglotToolPresentation] when it
  /// belongs to one of Polyglot's built-in MCP tool families, or returns
  /// `null` for generic / 3rd-party tools so existing renderers remain intact.
  static PolyglotToolPresentation? present({
    required String title,
    String? kind,
    Object? rawInput,
    Object? rawOutput,
    String? outputText,
    bool hasLocations = false,
    bool hasDiffs = false,
  }) {
    final kindLower = kind?.trim().toLowerCase();
    if ((kindLower != null && _excludedKinds.contains(kindLower)) ||
        hasLocations ||
        hasDiffs) {
      return null;
    }

    final lowerTitle = title.trim().toLowerCase();
    if (lowerTitle.startsWith('file ')) {
      return null;
    }

    final rootInput = PolyglotToolPayloadReader.decodeJsonMap(rawInput);
    final canonical =
        _extractCanonicalToolName(title) ??
        _extractCanonicalFromRootInput(rootInput, title: title);
    if (canonical == null) return null;

    final inMaps = PolyglotToolPayloadReader.unwrapMaps(rawInput);
    final outMaps = <Map<Object?, Object?>>[
      ...PolyglotToolPayloadReader.unwrapMaps(rawOutput),
      if (outputText != null && outputText.trim().isNotEmpty)
        ...PolyglotToolPayloadReader.unwrapMaps(outputText),
    ];

    if (_sessionPortalTools.contains(canonical)) {
      return _presentSessionPortal(canonical, inMaps: inMaps, outMaps: outMaps);
    }
    if (_uiControlTools.contains(canonical)) {
      return _presentUiControl(
        canonical,
        inMaps: inMaps,
        outMaps: outMaps,
        outputText: outputText,
      );
    }
    if (_deviceControlTools.contains(canonical)) {
      return PolyglotPhoneToolPresenter.present(
        canonical,
        inMaps: inMaps,
        outMaps: outMaps,
      );
    }
    return null;
  }

  /// Formats a session or branch ID compactly for inline display.
  static String shortId(String rawId) => formatPolyglotShortId(rawId);

  /// Extracts a canonical tool name strictly from outer wrapper metadata
  /// (`toolName`/`tool_name`, or `name`/`tool` ONLY when [title] is empty or a
  /// generic MCP wrapper AND [rootIn] carries an envelope key), never from
  /// direct 3rd-party argument maps or nested payload bodies.
  static String? _extractCanonicalFromRootInput(
    Map<Object?, Object?>? rootIn, {
    required String title,
  }) {
    if (rootIn == null) return null;
    final explicitTool = PolyglotToolPayloadReader.firstStringInMap(
      rootIn,
      const ['toolName', 'tool_name'],
    );
    if (explicitTool != null) return _extractCanonicalToolName(explicitTool);

    final cleanTitle = title.trim().toLowerCase();
    final isGenericWrapper =
        cleanTitle.isEmpty || _genericWrapperTitles.contains(cleanTitle);
    if (!isGenericWrapper) return null;

    final hasEnvelopeKey = _wrapperEnvelopeKeys.any(
      (key) => PolyglotToolPayloadReader.lookupIgnoreCase(rootIn, key) != null,
    );
    if (!hasEnvelopeKey) return null;

    final fallback = PolyglotToolPayloadReader.firstStringInMap(
      rootIn,
      const ['name', 'tool'],
    );
    return fallback != null ? _extractCanonicalToolName(fallback) : null;
  }

  static String? _extractCanonicalToolName(String raw) {
    var cleaned = raw.trim().toLowerCase();
    if (cleaned.isEmpty || cleaned.startsWith('file ')) {
      return null;
    }
    cleaned = cleaned.replaceFirst(_leadingPrefixPattern, '');
    if (cleaned.isEmpty) return null;

    final tokenEnd = cleaned.indexOf(RegExp(r'[\s({]'));
    final token = (tokenEnd > 0 ? cleaned.substring(0, tokenEnd) : cleaned)
        .replaceFirst(RegExp(r'[:.,;]+$'), '');
    if (token.isEmpty ||
        token.startsWith('/') ||
        token.startsWith('~') ||
        token.startsWith('.') ||
        token.contains('\\') ||
        _windowsDrivePattern.hasMatch(token) ||
        _fileExtensionPattern.hasMatch(token)) {
      return null;
    }

    if (_allCanonicalTools.contains(token)) return token;

    if (token.contains('/')) {
      final slashParts = token.split('/');
      if (slashParts.length == 2 &&
          _serverPrefixPattern.hasMatch(slashParts[0]) &&
          _allCanonicalTools.contains(slashParts[1])) {
        return slashParts[1];
      }
      return null;
    }

    if (_mcpSeparatorPattern.hasMatch(token)) {
      final segments = token
          .split(_mcpSeparatorPattern)
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (segments.isNotEmpty && _allCanonicalTools.contains(segments.last)) {
        return segments.last;
      }
    }

    if (token.startsWith('mcp_') || token.startsWith('mcp-')) {
      for (final tool in _allCanonicalTools) {
        if (token.endsWith('_$tool') || token.endsWith('-$tool')) return tool;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Family 1: Session Portals
  // ---------------------------------------------------------------------------

  static PolyglotToolPresentation _presentSessionPortal(
    String canonical, {
    required List<Map<Object?, Object?>> inMaps,
    required List<Map<Object?, Object?>> outMaps,
  }) {
    const sessionWrapperKeys = <String>[
      'session',
      'targetSession',
      'target_session',
    ];
    final outSessionMaps = outMaps.nestedObjects(sessionWrapperKeys);
    final inSessionMaps = inMaps.nestedObjects(sessionWrapperKeys);
    final allMaps = <Map<Object?, Object?>>[...outMaps, ...inMaps];
    final nodeMaps = allMaps.nestedObjects(const [
      'node',
      'targetNode',
      'target_node',
      'remoteNode',
      'remote_node',
    ]);

    final nodeId =
        allMaps.firstString(const [
          'nodeId',
          'node_id',
          'targetNodeId',
          'target_node_id',
          'remoteNodeId',
          'remote_node_id',
        ]) ??
        nodeMaps.firstString(const ['nodeId', 'node_id', 'id']);

    final friendlyNodeName =
        allMaps.firstString(const [
          'nodeName',
          'node_name',
          'targetNodeName',
          'target_node_name',
          'hostName',
          'host_name',
          'deviceName',
          'device_name',
        ]) ??
        nodeMaps.firstString(const [
          'displayName',
          'display_name',
          'name',
          'label',
        ]);
    final nodeLabel = friendlyNodeName ?? nodeId;

    String? resolveSessionId({required bool allowGenericIdInArgs}) =>
        outSessionMaps.firstString(const ['id', 'sessionId', 'session_id']) ??
        outMaps.firstString(const [
          'targetSessionId',
          'target_session_id',
          'sessionId',
          'session_id',
        ]) ??
        inSessionMaps.firstString(const ['id', 'sessionId', 'session_id']) ??
        inMaps.firstString(
          allowGenericIdInArgs
              ? const [
                  'targetSessionId',
                  'target_session_id',
                  'sessionId',
                  'session_id',
                  'id',
                ]
              : const [
                  'targetSessionId',
                  'target_session_id',
                  'sessionId',
                  'session_id',
                ],
        );

    String? resolveSessionTitle() =>
        outSessionMaps.firstString(const [
          'title',
          'displayTitle',
          'display_title',
        ]) ??
        outMaps.firstString(const [
          'sessionTitle',
          'session_title',
          'targetSessionTitle',
          'target_session_title',
        ]) ??
        inSessionMaps.firstString(const ['title', 'displayTitle']) ??
        inMaps.firstString(const ['sessionTitle', 'session_title', 'title']);

    PolyglotToolPresentation buildPortal({
      required String badgeLabel,
      required String title,
      required IconData icon,
      required String? primary,
      required String? sessionId,
      String? branchId,
      String? displayTitle,
      List<String> extraChips = const <String>[],
    }) {
      final cleanPrimary = primary?.trim();
      final cleanNode = nodeLabel?.trim();
      final summary = cleanPrimary != null && cleanPrimary.isNotEmpty
          ? (cleanNode != null && cleanNode.isNotEmpty
                ? '$cleanPrimary · @$cleanNode'
                : cleanPrimary)
          : (cleanNode != null && cleanNode.isNotEmpty ? '@$cleanNode' : null);
      final target = PolyglotSessionPortalTarget(
        sessionId: sessionId,
        nodeId: nodeId,
        nodeLabel: friendlyNodeName,
        branchId: branchId,
        displayTitle: displayTitle,
      );
      return PolyglotToolPresentation(
        canonicalToolName: canonical,
        category: PolyglotToolCategory.sessionPortal,
        badgeLabel: badgeLabel,
        title: title,
        summary: summary,
        portalTarget: target.isNavigable ? target : null,
        accent: PolyglotToolAccent.primary,
        icon: icon,
        metadataChips: List<String>.unmodifiable(<String>[
          ...extraChips,
          if (cleanNode != null && cleanNode.isNotEmpty) '@$cleanNode',
        ]),
      );
    }

    switch (canonical) {
      case 'polyglot_create_session':
        final sessionId = resolveSessionId(allowGenericIdInArgs: false);
        final displayTitle = resolveSessionTitle();
        final agentId =
            outSessionMaps.firstString(const ['agentId']) ??
            inMaps.firstString(const ['agentId', 'agent_id']);
        return buildPortal(
          badgeLabel: 'SESSION',
          title: 'Created session',
          icon: Icons.add_comment_outlined,
          primary:
              displayTitle ?? (sessionId != null ? shortId(sessionId) : null),
          sessionId: sessionId,
          displayTitle: displayTitle,
          extraChips: <String>[?agentId],
        );

      case 'polyglot_send_to_session':
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final displayTitle = resolveSessionTitle();
        final queued = outMaps.firstBool(const ['queued']);
        final waited = inMaps.firstBool(const ['waitForTurn', 'wait_for_turn']);
        final prompt = inMaps.firstString(const ['prompt', 'message', 'text']);
        return buildPortal(
          badgeLabel: 'SESSION',
          title: 'Sent to session',
          icon: Icons.send_rounded,
          primary:
              displayTitle ??
              (sessionId != null ? shortId(sessionId) : null) ??
              (prompt != null
                  ? PolyglotToolPayloadReader.truncateSingleLine(prompt, 42)
                  : null),
          sessionId: sessionId,
          displayTitle: displayTitle,
          extraChips: <String>[
            if (queued == true) 'queued',
            if (waited == true) 'waited',
          ],
        );

      case 'polyglot_read_session':
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final displayTitle = resolveSessionTitle();
        final branchId = allMaps.firstString(const ['branchId', 'branch_id']);
        final totalTurns = outMaps.firstInt(const [
          'totalTurns',
          'total_turns',
        ]);
        final tailTurns = inMaps.firstInt(const ['tailTurns', 'tail_turns']);
        final entries = outMaps.firstList(const ['entries']);
        return buildPortal(
          badgeLabel: 'SESSION',
          title: 'Read session',
          icon: Icons.forum_outlined,
          primary:
              displayTitle ?? (sessionId != null ? shortId(sessionId) : null),
          sessionId: sessionId,
          branchId: branchId,
          displayTitle: displayTitle,
          extraChips: <String>[
            if (entries != null)
              '${entries.length} ${entries.length == 1 ? 'entry' : 'entries'}'
            else if (totalTurns != null)
              '$totalTurns ${totalTurns == 1 ? 'turn' : 'turns'}'
            else if (tailTurns != null)
              'last $tailTurns ${tailTurns == 1 ? 'turn' : 'turns'}',
            if (branchId != null) shortId(branchId),
          ],
        );

      case 'polyglot_read_session_diffs':
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final displayTitle = resolveSessionTitle();
        final diffCount =
            outMaps.firstInt(const ['diffCount', 'diff_count']) ??
            outMaps.firstList(const ['diffs'])?.length;
        return buildPortal(
          badgeLabel: 'SESSION',
          title: 'Read session diffs',
          icon: Icons.difference_outlined,
          primary:
              displayTitle ?? (sessionId != null ? shortId(sessionId) : null),
          sessionId: sessionId,
          displayTitle: displayTitle,
          extraChips: <String>[
            if (diffCount != null)
              '$diffCount ${diffCount == 1 ? 'diff' : 'diffs'}',
          ],
        );

      case 'polyglot_branch_fanout':
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final targets = _extractFanoutTargets(inMaps);
        final branches = outMaps.firstList(const ['branches']);
        var firstBranchId = allMaps.firstString(const [
          'branchId',
          'branch_id',
        ]);
        String? firstBranchTitle;
        if (branches != null &&
            branches.isNotEmpty &&
            branches.first is Map<Object?, Object?>) {
          final firstMap = branches.first! as Map<Object?, Object?>;
          firstBranchId ??= PolyglotToolPayloadReader.firstStringInMap(
            firstMap,
            const ['branchId', 'branch_id', 'id'],
          );
          firstBranchTitle = PolyglotToolPayloadReader.firstStringInMap(
            firstMap,
            const ['title', 'agentProfileId', 'agent_profile_id'],
          );
        }
        final policy = allMaps.firstString(const [
          'returnPolicy',
          'return_policy',
        ]);
        return buildPortal(
          badgeLabel: 'BRANCH',
          title: 'Branch fan-out',
          icon: Icons.call_split_rounded,
          primary: targets.isNotEmpty
              ? targets.join(', ')
              : (branches != null && branches.isNotEmpty
                    ? '${branches.length} ${branches.length == 1 ? 'branch' : 'branches'}'
                    : (sessionId != null ? shortId(sessionId) : null)),
          sessionId: sessionId,
          branchId: firstBranchId,
          displayTitle: targets.isNotEmpty
              ? targets.join(', ')
              : firstBranchTitle,
          extraChips: <String>[...targets, ?policy],
        );

      case 'polyglot_branch_peek':
      default:
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final branchId =
            _extractPeekBranchId(inMaps, outMaps) ??
            allMaps.firstString(const [
              'branchId',
              'branch_id',
              'callerBranchId',
              'caller_branch_id',
            ]);
        return buildPortal(
          badgeLabel: 'BRANCH',
          title: 'Peeked branch',
          icon: Icons.visibility_outlined,
          primary: branchId != null
              ? shortId(branchId)
              : (sessionId != null ? shortId(sessionId) : null),
          sessionId: sessionId,
          branchId: branchId,
          displayTitle: branchId != null ? shortId(branchId) : null,
          extraChips: <String>[if (branchId != null) shortId(branchId)],
        );
    }
  }

  // ---------------------------------------------------------------------------
  // Family 2: UI & Reasoning Controls
  // ---------------------------------------------------------------------------

  static PolyglotToolPresentation _presentUiControl(
    String canonical, {
    required List<Map<Object?, Object?>> inMaps,
    required List<Map<Object?, Object?>> outMaps,
    String? outputText,
  }) {
    final ok = outMaps.firstBool(const ['ok']);
    final mcpIsError = outMaps.firstBool(const ['isError', 'is_error']) == true;
    final hasError = ok == false || mcpIsError;
    final changed = outMaps.firstBool(const ['changed']);
    final reason = outMaps.firstString(const [
      'reason',
      'code',
      'errorCode',
      'error_code',
      'error',
    ]);
    final reasonLower = reason?.toLowerCase();

    String? extractErrorDetail() {
      if (reason != null) return reason;
      for (final map in outMaps) {
        final content = PolyglotToolPayloadReader.lookupIgnoreCase(
          map,
          'content',
        );
        if (content is List<Object?>) {
          for (final item in content) {
            if (item is Map<Object?, Object?>) {
              final text = PolyglotToolPayloadReader.firstStringInMap(
                item,
                const ['text'],
              );
              if (text != null) {
                return PolyglotToolPayloadReader.truncateSingleLine(text, 64);
              }
            }
          }
        }
      }
      if (outputText != null && outputText.trim().isNotEmpty) {
        return PolyglotToolPayloadReader.truncateSingleLine(outputText, 64);
      }
      return null;
    }

    PolyglotToolPresentation buildCtrl({
      required String title,
      required IconData icon,
      String? summary,
      bool isError = false,
      List<String>? chips,
    }) => PolyglotToolPresentation(
      canonicalToolName: canonical,
      category: PolyglotToolCategory.uiControl,
      badgeLabel: 'CTRL',
      title: title,
      summary: summary,
      accent: PolyglotToolAccent.subtle,
      icon: icon,
      isError: isError,
      metadataChips: List<String>.unmodifiable(chips ?? <String>[?summary]),
    );

    switch (canonical) {
      case 'polyglot_set_ui_mode':
        final current = outMaps.firstString(const [
          'current',
          'uiMode',
          'ui_mode',
          'currentMode',
          'current_mode',
          'mode',
          'value',
        ]);
        final requested = inMaps.firstString(const [
          'mode',
          'uiMode',
          'ui_mode',
          'value',
        ]);
        if (hasError) {
          final status = reasonLower == 'unsupported'
              ? 'Unsupported'
              : 'Failed';
          return buildCtrl(
            title: 'UI Mode · $status',
            icon: Icons.view_quilt_outlined,
            summary:
                extractErrorDetail() ??
                (requested != null ? 'requested $requested' : null),
            isError: true,
          );
        }
        final mode = current ?? requested;
        final previous = outMaps.firstString(const [
          'previous',
          'previousMode',
          'previous_mode',
        ]);
        final summary = changed == false
            ? 'unchanged'
            : (previous != null &&
                      mode != null &&
                      previous.toLowerCase() != mode.toLowerCase()
                  ? 'from ${previous.toUpperCase()}'
                  : null);
        return buildCtrl(
          title: mode != null ? 'UI Mode · ${mode.toUpperCase()}' : 'UI Mode',
          icon: Icons.view_quilt_outlined,
          summary: summary,
        );

      case 'polyglot_set_cot_visibility':
        if (hasError) {
          final status = reasonLower == 'unsupported'
              ? 'Unsupported'
              : 'Failed';
          return buildCtrl(
            title: 'CoT · $status',
            icon: Icons.psychology_outlined,
            summary: extractErrorDetail(),
            isError: true,
          );
        }
        final visible =
            outMaps.firstBool(const [
              'showChainOfThought',
              'show_chain_of_thought',
              'current',
              'visible',
            ]) ??
            inMaps.firstBool(const [
              'visible',
              'showChainOfThought',
              'show_chain_of_thought',
              'show',
            ]);
        final stateLabel = switch (visible) {
          true => 'Visible',
          false => 'Hidden',
          null => 'Checked',
        };
        return buildCtrl(
          title: 'CoT · $stateLabel',
          icon: Icons.psychology_outlined,
          summary: changed == false ? 'unchanged' : null,
        );

      case 'polyglot_set_reasoning_effort':
      default:
        // Aligned with TD-003 contract:
        // `{ok, nodeId, sessionId, optionId, previous, current, changed, available}`
        // plus error reasons `lower_bound_rejected` and `unsupported`.
        final current = outMaps.firstString(const [
          'current',
          'reasoningEffort',
          'reasoning_effort',
          'effort',
          'thoughtLevel',
          'thought_level',
          'level',
          'value',
        ]);
        final requested = inMaps.firstString(const [
          'effort',
          'reasoningEffort',
          'reasoning_effort',
          'thoughtLevel',
          'thought_level',
          'level',
          'value',
        ]);
        final isRejected =
            hasError ||
            reasonLower == 'lower_bound_rejected' ||
            reasonLower == 'unsupported';
        if (isRejected) {
          final title = switch (reasonLower) {
            'lower_bound_rejected' => 'Effort · Lower-bound rejected',
            'unsupported' => 'Effort · Unsupported',
            _ => 'Effort · Rejected',
          };
          final summary =
              current != null &&
                  requested != null &&
                  current.toLowerCase() != requested.toLowerCase()
              ? 'kept $current (requested $requested)'
              : (current != null
                    ? 'kept $current'
                    : (requested != null
                          ? 'requested $requested'
                          : extractErrorDetail()));
          return buildCtrl(
            title: title,
            icon: Icons.tune_rounded,
            summary: summary,
            isError: true,
            chips: <String>[
              if (current != null) 'kept $current',
              if (requested != null &&
                  requested.toLowerCase() != current?.toLowerCase())
                'requested $requested',
            ],
          );
        }
        final effort = current ?? requested;
        final previous = outMaps.firstString(const [
          'previous',
          'previousEffort',
          'previous_effort',
          'previousLevel',
        ]);
        final summary = changed == false
            ? 'unchanged'
            : (previous != null &&
                      effort != null &&
                      previous.toLowerCase() != effort.toLowerCase()
                  ? 'from $previous'
                  : null);
        return buildCtrl(
          title: effort != null ? 'Effort · $effort' : 'Effort',
          icon: Icons.tune_rounded,
          summary: summary,
        );
    }
  }

  static List<String> _extractFanoutTargets(
    List<Map<Object?, Object?>> inMaps,
  ) {
    final targets = <String>[];
    final rawTargets = inMaps.firstValue(const ['targets']);
    if (rawTargets is List<Object?>) {
      for (final item in rawTargets) {
        if (item is String && item.trim().isNotEmpty) {
          targets.add(item.trim());
        } else if (item is Map<Object?, Object?>) {
          final id = PolyglotToolPayloadReader.firstStringInMap(
            item,
            const ['agentProfileId', 'agent_profile_id', 'agentId', 'agent'],
          );
          if (id != null) targets.add(id);
        }
      }
    }
    return targets;
  }

  static String? _extractPeekBranchId(
    List<Map<Object?, Object?>> inMaps,
    List<Map<Object?, Object?>> outMaps,
  ) {
    final direct = <Map<Object?, Object?>>[...inMaps, ...outMaps].firstString(
      const [
        'readBranchId',
        'read_branch_id',
        'targetBranchId',
        'target_branch_id',
        'peerBranchId',
        'peer_branch_id',
      ],
    );
    if (direct != null) return direct;
    return outMaps
        .nestedObjects(const [
          'readBranch',
          'read_branch',
          'targetBranch',
          'target_branch',
          'peerBranch',
          'peer_branch',
        ])
        .firstString(const ['branchId', 'branch_id', 'id']);
  }
}
