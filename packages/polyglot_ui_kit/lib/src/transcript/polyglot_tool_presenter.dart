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

  static final RegExp _fileExtensionPattern = RegExp(
    r'\.(json|ya?ml|toml|md|txt|dart|rs|ts|tsx|js|jsx|py|go|sh|ps1|xml|ini|cfg|log)\b',
  );
  static final RegExp _mcpSeparatorPattern = RegExp(r'__|[:./\\]');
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
    if (lowerTitle.startsWith('file ') ||
        _fileExtensionPattern.hasMatch(lowerTitle)) {
      return null;
    }

    final inMaps = PolyglotToolPayloadReader.unwrapMaps(rawInput);
    final canonical =
        _extractCanonicalToolName(title) ??
        _extractCanonicalFromInputMaps(inMaps);
    if (canonical == null) return null;

    final outMaps = <Map<Object?, Object?>>[
      ...PolyglotToolPayloadReader.unwrapMaps(rawOutput),
      if (outputText != null && outputText.trim().isNotEmpty)
        ...PolyglotToolPayloadReader.unwrapMaps(outputText),
    ];

    if (_sessionPortalTools.contains(canonical)) {
      return _presentSessionPortal(canonical, inMaps: inMaps, outMaps: outMaps);
    }
    if (_uiControlTools.contains(canonical)) {
      return _presentUiControl(canonical, inMaps: inMaps, outMaps: outMaps);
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

  static String? _extractCanonicalFromInputMaps(
    List<Map<Object?, Object?>> inMaps,
  ) {
    final rawName = PolyglotToolPayloadReader.firstString(inMaps, const [
      'toolName',
      'tool_name',
      'name',
      'tool',
    ]);
    return rawName != null ? _extractCanonicalToolName(rawName) : null;
  }

  static String? _extractCanonicalToolName(String raw) {
    var cleaned = raw.trim().toLowerCase();
    if (cleaned.isEmpty ||
        cleaned.startsWith('file ') ||
        _fileExtensionPattern.hasMatch(cleaned)) {
      return null;
    }
    cleaned = cleaned.replaceFirst(_leadingPrefixPattern, '');
    if (cleaned.isEmpty) return null;

    final tokenEnd = cleaned.indexOf(RegExp(r'[\s({]'));
    final token = (tokenEnd > 0 ? cleaned.substring(0, tokenEnd) : cleaned)
        .replaceFirst(RegExp(r'[:.,;]+$'), '');
    if (token.isEmpty) return null;

    if (_allCanonicalTools.contains(token)) return token;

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
    final outSessionMaps = PolyglotToolPayloadReader.extractNestedObjects(
      outMaps,
      const ['session', 'targetSession', 'target_session'],
    );
    final inSessionMaps = PolyglotToolPayloadReader.extractNestedObjects(
      inMaps,
      const ['session', 'targetSession', 'target_session'],
    );
    final allMaps = <Map<Object?, Object?>>[...outMaps, ...inMaps];
    final nodeMaps = PolyglotToolPayloadReader.extractNestedObjects(
      allMaps,
      const ['node', 'targetNode', 'target_node', 'remoteNode', 'remote_node'],
    );

    final nodeId =
        PolyglotToolPayloadReader.firstString(allMaps, const [
          'nodeId',
          'node_id',
          'targetNodeId',
          'target_node_id',
          'remoteNodeId',
          'remote_node_id',
        ]) ??
        PolyglotToolPayloadReader.firstString(
          nodeMaps,
          const ['nodeId', 'node_id', 'id'],
        );

    final nodeLabel =
        PolyglotToolPayloadReader.firstString(allMaps, const [
          'nodeName',
          'node_name',
          'targetNodeName',
          'target_node_name',
          'hostName',
          'host_name',
          'deviceName',
          'device_name',
        ]) ??
        PolyglotToolPayloadReader.firstString(
          nodeMaps,
          const ['displayName', 'display_name', 'name', 'label'],
        ) ??
        nodeId;

    String? resolveSessionId({required bool allowGenericIdInArgs}) =>
        PolyglotToolPayloadReader.firstString(
          outSessionMaps,
          const ['id', 'sessionId', 'session_id'],
        ) ??
        PolyglotToolPayloadReader.firstString(outMaps, const [
          'targetSessionId',
          'target_session_id',
          'sessionId',
          'session_id',
        ]) ??
        PolyglotToolPayloadReader.firstString(
          inSessionMaps,
          const ['id', 'sessionId', 'session_id'],
        ) ??
        PolyglotToolPayloadReader.firstString(
          inMaps,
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
        PolyglotToolPayloadReader.firstString(
          outSessionMaps,
          const ['title', 'displayTitle', 'display_title'],
        ) ??
        PolyglotToolPayloadReader.firstString(outMaps, const [
          'sessionTitle',
          'session_title',
          'targetSessionTitle',
          'target_session_title',
        ]) ??
        PolyglotToolPayloadReader.firstString(
          inSessionMaps,
          const ['title', 'displayTitle'],
        ) ??
        PolyglotToolPayloadReader.firstString(
          inMaps,
          const ['sessionTitle', 'session_title', 'title'],
        );

    String? composeSummary(String? primary) {
      final cleanPrimary = primary?.trim();
      final cleanNode = nodeLabel?.trim();
      if (cleanPrimary != null && cleanPrimary.isNotEmpty) {
        return (cleanNode != null && cleanNode.isNotEmpty)
            ? '$cleanPrimary · @$cleanNode'
            : cleanPrimary;
      }
      return (cleanNode != null && cleanNode.isNotEmpty) ? '@$cleanNode' : null;
    }

    switch (canonical) {
      case 'polyglot_create_session':
        final sessionId = resolveSessionId(allowGenericIdInArgs: false);
        final displayTitle = resolveSessionTitle();
        final agentId =
            PolyglotToolPayloadReader.firstString(
              outSessionMaps,
              const ['agentId'],
            ) ??
            PolyglotToolPayloadReader.firstString(
              inMaps,
              const ['agentId', 'agent_id'],
            );
        final target = PolyglotSessionPortalTarget(
          sessionId: sessionId,
          nodeId: nodeId,
          displayTitle: displayTitle,
        );
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.sessionPortal,
          badgeLabel: 'SESSION',
          title: 'Created session',
          summary: composeSummary(
            displayTitle ?? (sessionId != null ? shortId(sessionId) : null),
          ),
          portalTarget: target.isNavigable ? target : null,
          accent: PolyglotToolAccent.primary,
          iconKind: PolyglotToolIconKind.sessionCreate,
          metadataChips: List<String>.unmodifiable(<String>[
            ?agentId,
            if (nodeLabel != null) '@$nodeLabel',
          ]),
        );

      case 'polyglot_send_to_session':
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final displayTitle = resolveSessionTitle();
        final queued = PolyglotToolPayloadReader.firstBool(
          outMaps,
          const ['queued'],
        );
        final waited = PolyglotToolPayloadReader.firstBool(
          inMaps,
          const ['waitForTurn', 'wait_for_turn'],
        );
        final prompt = PolyglotToolPayloadReader.firstString(
          inMaps,
          const ['prompt', 'message', 'text'],
        );
        final target = PolyglotSessionPortalTarget(
          sessionId: sessionId,
          nodeId: nodeId,
          displayTitle: displayTitle,
        );
        final primary =
            displayTitle ??
            (sessionId != null ? shortId(sessionId) : null) ??
            (prompt != null
                ? PolyglotToolPayloadReader.truncateSingleLine(prompt, 42)
                : null);
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.sessionPortal,
          badgeLabel: 'SESSION',
          title: 'Sent to session',
          summary: composeSummary(primary),
          portalTarget: target.isNavigable ? target : null,
          accent: PolyglotToolAccent.primary,
          iconKind: PolyglotToolIconKind.sessionSend,
          metadataChips: List<String>.unmodifiable(<String>[
            if (queued == true) 'queued',
            if (waited == true) 'waited',
            if (nodeLabel != null) '@$nodeLabel',
          ]),
        );

      case 'polyglot_read_session':
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final displayTitle = resolveSessionTitle();
        final branchId = PolyglotToolPayloadReader.firstString(
          allMaps,
          const ['branchId', 'branch_id'],
        );
        final totalTurns = PolyglotToolPayloadReader.firstInt(
          outMaps,
          const ['totalTurns', 'total_turns'],
        );
        final tailTurns = PolyglotToolPayloadReader.firstInt(
          inMaps,
          const ['tailTurns', 'tail_turns'],
        );
        final entries = PolyglotToolPayloadReader.firstList(
          outMaps,
          const ['entries'],
        );
        final target = PolyglotSessionPortalTarget(
          sessionId: sessionId,
          nodeId: nodeId,
          branchId: branchId,
          displayTitle: displayTitle,
        );
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.sessionPortal,
          badgeLabel: 'SESSION',
          title: 'Read session',
          summary: composeSummary(
            displayTitle ?? (sessionId != null ? shortId(sessionId) : null),
          ),
          portalTarget: target.isNavigable ? target : null,
          accent: PolyglotToolAccent.primary,
          iconKind: PolyglotToolIconKind.sessionRead,
          metadataChips: List<String>.unmodifiable(<String>[
            if (entries != null)
              '${entries.length} ${entries.length == 1 ? 'entry' : 'entries'}'
            else if (totalTurns != null)
              '$totalTurns ${totalTurns == 1 ? 'turn' : 'turns'}'
            else if (tailTurns != null)
              'last $tailTurns ${tailTurns == 1 ? 'turn' : 'turns'}',
            if (branchId != null) shortId(branchId),
            if (nodeLabel != null) '@$nodeLabel',
          ]),
        );

      case 'polyglot_read_session_diffs':
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final displayTitle = resolveSessionTitle();
        final diffCount =
            PolyglotToolPayloadReader.firstInt(
              outMaps,
              const ['diffCount', 'diff_count'],
            ) ??
            PolyglotToolPayloadReader.firstList(
              outMaps,
              const ['diffs'],
            )?.length;
        final target = PolyglotSessionPortalTarget(
          sessionId: sessionId,
          nodeId: nodeId,
          displayTitle: displayTitle,
        );
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.sessionPortal,
          badgeLabel: 'SESSION',
          title: 'Read session diffs',
          summary: composeSummary(
            displayTitle ?? (sessionId != null ? shortId(sessionId) : null),
          ),
          portalTarget: target.isNavigable ? target : null,
          accent: PolyglotToolAccent.primary,
          iconKind: PolyglotToolIconKind.sessionDiffs,
          metadataChips: List<String>.unmodifiable(<String>[
            if (diffCount != null)
              '$diffCount ${diffCount == 1 ? 'diff' : 'diffs'}',
            if (nodeLabel != null) '@$nodeLabel',
          ]),
        );

      case 'polyglot_branch_fanout':
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final targets = _extractFanoutTargets(inMaps);
        final branches = PolyglotToolPayloadReader.firstList(
          outMaps,
          const ['branches'],
        );
        var firstBranchId = PolyglotToolPayloadReader.firstString(
          allMaps,
          const ['branchId', 'branch_id'],
        );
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
        final policy = PolyglotToolPayloadReader.firstString(
          allMaps,
          const ['returnPolicy', 'return_policy'],
        );
        final displayTitle = targets.isNotEmpty
            ? targets.join(', ')
            : firstBranchTitle;
        final target = PolyglotSessionPortalTarget(
          sessionId: sessionId,
          nodeId: nodeId,
          branchId: firstBranchId,
          displayTitle: displayTitle,
        );
        final primary = targets.isNotEmpty
            ? targets.join(', ')
            : (branches != null && branches.isNotEmpty
                  ? '${branches.length} ${branches.length == 1 ? 'branch' : 'branches'}'
                  : (sessionId != null ? shortId(sessionId) : null));
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.sessionPortal,
          badgeLabel: 'BRANCH',
          title: 'Branch fan-out',
          summary: composeSummary(primary),
          portalTarget: target.isNavigable ? target : null,
          accent: PolyglotToolAccent.primary,
          iconKind: PolyglotToolIconKind.branchFanout,
          metadataChips: List<String>.unmodifiable(<String>[
            ...targets,
            ?policy,
            if (nodeLabel != null) '@$nodeLabel',
          ]),
        );

      case 'polyglot_branch_peek':
      default:
        final sessionId = resolveSessionId(allowGenericIdInArgs: true);
        final branchId =
            _extractPeekBranchId(inMaps, outMaps) ??
            PolyglotToolPayloadReader.firstString(allMaps, const [
              'branchId',
              'branch_id',
              'callerBranchId',
              'caller_branch_id',
            ]);
        final target = PolyglotSessionPortalTarget(
          sessionId: sessionId,
          nodeId: nodeId,
          branchId: branchId,
          displayTitle: branchId != null ? shortId(branchId) : null,
        );
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.sessionPortal,
          badgeLabel: 'BRANCH',
          title: 'Peeked branch',
          summary: composeSummary(
            branchId != null
                ? shortId(branchId)
                : (sessionId != null ? shortId(sessionId) : null),
          ),
          portalTarget: target.isNavigable ? target : null,
          accent: PolyglotToolAccent.primary,
          iconKind: PolyglotToolIconKind.branchPeek,
          metadataChips: List<String>.unmodifiable(<String>[
            if (branchId != null) shortId(branchId),
            if (nodeLabel != null) '@$nodeLabel',
          ]),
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
  }) {
    final allMaps = <Map<Object?, Object?>>[...outMaps, ...inMaps];
    switch (canonical) {
      case 'polyglot_set_ui_mode':
        final mode = PolyglotToolPayloadReader.firstString(allMaps, const [
          'uiMode',
          'ui_mode',
          'currentMode',
          'current_mode',
          'mode',
          'value',
        ]);
        final previous = PolyglotToolPayloadReader.firstString(
          outMaps,
          const ['previous', 'previousMode', 'previous_mode'],
        );
        final formattedMode = mode?.toUpperCase();
        final summary =
            previous != null &&
                mode != null &&
                previous.toLowerCase() != mode.toLowerCase()
            ? 'from ${previous.toUpperCase()}'
            : null;
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.uiControl,
          badgeLabel: 'CTRL',
          title: formattedMode != null ? 'UI Mode · $formattedMode' : 'UI Mode',
          summary: summary,
          accent: PolyglotToolAccent.subtle,
          iconKind: PolyglotToolIconKind.uiMode,
          metadataChips: List<String>.unmodifiable(<String>[?summary]),
        );

      case 'polyglot_set_cot_visibility':
        final visible =
            PolyglotToolPayloadReader.firstBool(outMaps, const [
              'showChainOfThought',
              'show_chain_of_thought',
              'visible',
            ]) ??
            PolyglotToolPayloadReader.firstBool(inMaps, const [
              'visible',
              'showChainOfThought',
              'show_chain_of_thought',
              'show',
            ]);
        final changed = PolyglotToolPayloadReader.firstBool(
          outMaps,
          const ['changed'],
        );
        final stateLabel = switch (visible) {
          true => 'Visible',
          false => 'Hidden',
          null => 'Checked',
        };
        final summary = changed == false ? 'unchanged' : null;
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.uiControl,
          badgeLabel: 'CTRL',
          title: 'CoT · $stateLabel',
          summary: summary,
          accent: PolyglotToolAccent.subtle,
          iconKind: PolyglotToolIconKind.cotVisibility,
          metadataChips: List<String>.unmodifiable(<String>[?summary]),
        );

      case 'polyglot_set_reasoning_effort':
      default:
        final effort = PolyglotToolPayloadReader.firstString(allMaps, const [
          'reasoningEffort',
          'reasoning_effort',
          'effort',
          'thoughtLevel',
          'thought_level',
          'level',
          'value',
        ]);
        final previous = PolyglotToolPayloadReader.firstString(outMaps, const [
          'previous',
          'previousEffort',
          'previous_effort',
          'previousLevel',
        ]);
        final summary =
            previous != null &&
                effort != null &&
                previous.toLowerCase() != effort.toLowerCase()
            ? 'from $previous'
            : null;
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.uiControl,
          badgeLabel: 'CTRL',
          title: effort != null ? 'Effort · $effort' : 'Effort',
          summary: summary,
          accent: PolyglotToolAccent.subtle,
          iconKind: PolyglotToolIconKind.reasoningEffort,
          metadataChips: List<String>.unmodifiable(<String>[?summary]),
        );
    }
  }

  static List<String> _extractFanoutTargets(
    List<Map<Object?, Object?>> inMaps,
  ) {
    final targets = <String>[];
    final rawTargets = PolyglotToolPayloadReader.firstValue(
      inMaps,
      const ['targets'],
    );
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
    final direct = PolyglotToolPayloadReader.firstString(
      <Map<Object?, Object?>>[...inMaps, ...outMaps],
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
    final nested = PolyglotToolPayloadReader.extractNestedObjects(
      outMaps,
      const [
        'readBranch',
        'read_branch',
        'targetBranch',
        'target_branch',
        'peerBranch',
        'peer_branch',
      ],
    );
    return PolyglotToolPayloadReader.firstString(
      nested,
      const ['branchId', 'branch_id', 'id'],
    );
  }
}
