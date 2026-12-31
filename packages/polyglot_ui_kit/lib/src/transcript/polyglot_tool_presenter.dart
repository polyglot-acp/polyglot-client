import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'polyglot_tool_models.dart';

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

  /// File/search tool kinds never represent Polyglot MCP tool invocations.
  /// Intentionally excludes `'execute'` because `agy acp` emits real MCP calls
  /// with `kind: 'execute'` (shell calls are filtered via [hasCommand] / shell
  /// input keys instead).
  static const Set<String> _excludedKinds = <String>{
    'read',
    'edit',
    'delete',
    'move',
    'search',
  };
  static const Set<String> _genericWrapperTitles = <String>{
    'call_mcp_tool',
    'use_mcp_tool',
  };
  static const List<String> _wrapperEnvelopeKeys = <String>[
    'arguments', 'input', 'params', 'args', 'serverName', 'server_name',
  ];
  static const List<String> _shellCommandKeys = <String>[
    'command', 'commandLine', 'cmd',
  ];
  static const int _maxUnwrapDepth = 3;
  static const List<String> _envelopeKeys = <String>[
    'arguments', 'args', 'input', 'params', 'result', 'structuredContent',
  ];

  static final RegExp _leadingPrefixPattern = RegExp(
    r'^(?:(?:mcp\s+tool|tool|mcp)\s*[:\s]\s*)+',
  );
  static final RegExp _qualifiedToolPattern = RegExp(
    r'^(?:mcp__)?[a-z0-9_-]{2,}(?:__|[:./])([a-z0-9_]+)$',
  );
  static final RegExp _tokenBoundaryPattern = RegExp(r'[\s({]');
  static final RegExp _trailingPunctPattern = RegExp(r'[:.,;]+$');
  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _puPrefixPattern = RegExp(r'^pu_');

  /// Classifies a tool invocation into a [PolyglotToolPresentation] when it
  /// belongs to one of Polyglot's built-in MCP tool families, or returns
  /// `null` for generic / 3rd-party / shell / file tools.
  ///
  /// When [portal] or [toolName] is supplied by an ADR 0007 catalog entry,
  /// session portals and built-in controls render directly from typed catalog
  /// metadata without requiring `rawInput` / `rawOutput` detail fetches.
  static PolyglotToolPresentation? present({
    required String title,
    String? kind,
    String? toolName,
    SessionPortalMeta? portal,
    Object? rawInput,
    Object? rawOutput,
    String? outputText,
    bool hasLocations = false,
    bool hasDiffs = false,
    bool hasCommand = false,
    bool isFailed = false,
    String? Function(String sessionId)? sessionTitleResolver,
    String? Function(String nodeId)? nodeNameResolver,
  }) {
    if (portal != null) {
      return _presentCatalogSessionPortal(
        portal,
        toolName: toolName,
        isFailed: isFailed,
        sessionTitleResolver: sessionTitleResolver,
        nodeNameResolver: nodeNameResolver,
      );
    }

    final kindLower = kind?.trim().toLowerCase();
    if ((kindLower != null && _excludedKinds.contains(kindLower)) ||
        hasLocations ||
        hasDiffs ||
        hasCommand) {
      return null;
    }

    final rootInput = _decodeJsonMap(rawInput);
    if (rootInput != null &&
        (toolName == null || toolName.trim().isEmpty) &&
        _firstStringInMap(rootInput, const ['toolName', 'tool_name']) == null &&
        _firstStringInMap(rootInput, _shellCommandKeys) != null) {
      return null;
    }

    final canonical =
        (toolName != null ? _extractCanonicalToolName(toolName) : null) ??
        _extractCanonicalToolName(title) ??
        _extractCanonicalFromRootInput(rootInput, title: title);
    if (canonical == null) return null;

    final inMaps = _unwrapMaps(rawInput);
    final outMaps = <Map<Object?, Object?>>[
      ..._unwrapMaps(rawOutput),
      if (outputText != null && outputText.trim().isNotEmpty)
        ..._unwrapMaps(outputText),
    ];
    final errorState = _extractErrorState(
      outMaps,
      rawOutput: rawOutput,
      outputText: outputText,
      isFailed: isFailed,
    );

    if (_sessionPortalTools.contains(canonical)) {
      return _presentSessionPortal(
        canonical,
        inMaps: inMaps,
        outMaps: outMaps,
        error: errorState,
        sessionTitleResolver: sessionTitleResolver,
        nodeNameResolver: nodeNameResolver,
      );
    }
    if (_uiControlTools.contains(canonical)) {
      return _presentUiControl(
        canonical,
        inMaps: inMaps,
        outMaps: outMaps,
        error: errorState,
      );
    }
    if (_deviceControlTools.contains(canonical)) {
      return _presentPhoneControl(
        canonical,
        inMaps: inMaps,
        outMaps: outMaps,
        error: errorState,
      );
    }
    return null;
  }

  /// Extracts a canonical tool name from outer wrapper metadata
  /// (`toolName`/`tool_name`, or `name`/`tool` ONLY when [title] is empty or a
  /// generic MCP wrapper AND [rootIn] carries an envelope key).
  static String? _extractCanonicalFromRootInput(
    Map<Object?, Object?>? rootIn, {
    required String title,
  }) {
    if (rootIn == null) return null;
    final explicitTool = _firstStringInMap(rootIn, const [
      'toolName', 'tool_name',
    ]);
    if (explicitTool != null) return _extractCanonicalToolName(explicitTool);

    final cleanTitle = title.trim().toLowerCase();
    if (cleanTitle.isNotEmpty && !_genericWrapperTitles.contains(cleanTitle)) {
      return null;
    }
    if (!_wrapperEnvelopeKeys.any((k) => _lookupIgnoreCase(rootIn, k) != null)) {
      return null;
    }
    final fallback = _firstStringInMap(rootIn, const ['name', 'tool']);
    return fallback != null ? _extractCanonicalToolName(fallback) : null;
  }

  /// Positive allowlist identifier grammar: matches bare canonical names,
  /// `<server>(__|[:./])<canonical>`, and `mcp_<server>_<canonical>` while
  /// naturally rejecting file paths, drive letters (`C:`), and extensions.
  static String? _extractCanonicalToolName(String raw) {
    final cleaned = raw.trim().toLowerCase().replaceFirst(
      _leadingPrefixPattern,
      '',
    );
    if (cleaned.isEmpty) return null;

    final tokenEnd = cleaned.indexOf(_tokenBoundaryPattern);
    final token = (tokenEnd > 0 ? cleaned.substring(0, tokenEnd) : cleaned)
        .replaceFirst(_trailingPunctPattern, '');
    if (token.isEmpty) return null;

    if (_allCanonicalTools.contains(token)) return token;

    final qualified = _qualifiedToolPattern.firstMatch(token)?.group(1);
    if (qualified != null && _allCanonicalTools.contains(qualified)) {
      return qualified;
    }

    if ((token.startsWith('mcp_') || token.startsWith('mcp-')) &&
        !token.contains('/') &&
        !token.contains('.') &&
        !token.contains('\\')) {
      for (final tool in _allCanonicalTools) {
        if (token.endsWith('_$tool') || token.endsWith('-$tool')) return tool;
      }
    }
    return null;
  }

  static _ToolErrorState _extractErrorState(
    List<Map<Object?, Object?>> outMaps, {
    Object? rawOutput,
    String? outputText,
    bool isFailed = false,
  }) {
    final ok = outMaps.firstBool(const ['ok']);
    final mcpIsError = outMaps.firstBool(const ['isError', 'is_error']) == true;
    final reason = outMaps.firstString(const [
      'reason', 'code', 'errorCode', 'error_code', 'error',
    ]);
    final denied = outMaps.firstBool(const ['denied']) == true;
    final hasError = isFailed || ok == false || mcpIsError || denied;

    String? detail = reason;
    if (detail == null && hasError) {
      for (final map in outMaps) {
        if (_lookupIgnoreCase(map, 'content') case final List<Object?> items) {
          for (final item in items) {
            if (item is Map<Object?, Object?>) {
              final text = _firstStringInMap(item, const ['text']);
              if (text != null && !text.startsWith('{')) {
                detail = _truncateSingleLine(text, 64);
                break;
              }
            }
          }
        }
        if (detail != null) break;
      }
      final fallbackText =
          (outputText != null && outputText.trim().isNotEmpty)
          ? outputText.trim()
          : (rawOutput is String && rawOutput.trim().isNotEmpty
                ? rawOutput.trim()
                : null);
      if (detail == null &&
          fallbackText != null &&
          !fallbackText.startsWith('{')) {
        detail = _truncateSingleLine(fallbackText, 64);
      }
    }
    return _ToolErrorState(
      hasError: hasError,
      denied: denied || reason?.toLowerCase() == 'denied',
      reasonLower: reason?.toLowerCase(),
      detail: detail,
    );
  }

  // ---------------------------------------------------------------------------
  // Family 1: Session Portals
  // ---------------------------------------------------------------------------

  static String? _cleanResolved(String? raw) {
    final trimmed = raw?.trim();
    return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
  }

  static PolyglotToolPresentation _presentCatalogSessionPortal(
    SessionPortalMeta meta, {
    String? toolName,
    required bool isFailed,
    String? Function(String sessionId)? sessionTitleResolver,
    String? Function(String nodeId)? nodeNameResolver,
  }) {
    final canonical = switch (meta.action) {
      SessionPortalAction.createSession => 'polyglot_create_session',
      SessionPortalAction.sendToSession => 'polyglot_send_to_session',
      SessionPortalAction.readSession => 'polyglot_read_session',
      SessionPortalAction.readSessionDiffs => 'polyglot_read_session_diffs',
      SessionPortalAction.branchFanout => 'polyglot_branch_fanout',
      SessionPortalAction.branchPeek => 'polyglot_branch_peek',
      SessionPortalAction.branchReturn => 'polyglot_branch_return',
    };
    final effectiveCanonical =
        (toolName != null ? _extractCanonicalToolName(toolName) : null) ??
        canonical;
    final sid = _cleanResolved(meta.targetSessionId);
    final nodeId = _cleanResolved(meta.targetNodeId);
    final friendlyNodeName =
        _cleanResolved(meta.targetNodeName) ??
        (nodeId != null ? _cleanResolved(nodeNameResolver?.call(nodeId)) : null);
    final nodeLabel =
        friendlyNodeName ??
        (nodeId != null ? formatPolyglotShortId(nodeId) : null);
    final displayTitle =
        _cleanResolved(meta.targetTitle) ??
        (sid != null ? _cleanResolved(sessionTitleResolver?.call(sid)) : null);
    final branchId =
        _cleanResolved(meta.branchId) ??
        (meta.branches.isNotEmpty
            ? _cleanResolved(meta.branches.first.branchId)
            : null);

    final isDenied = meta.outcome == SessionPortalOutcome.denied;
    final hasError =
        isFailed || isDenied || meta.outcome == SessionPortalOutcome.failed;

    final (
      String badgeLabel,
      String title,
      String errorTitle,
      IconData icon,
    ) = switch (meta.action) {
      SessionPortalAction.createSession => (
        'SESSION',
        'Created session',
        'Create session',
        Icons.add_comment_outlined,
      ),
      SessionPortalAction.sendToSession => (
        'SESSION',
        'Sent to session',
        'Send to session',
        Icons.send_rounded,
      ),
      SessionPortalAction.readSession => (
        'SESSION',
        'Read session',
        'Read session',
        Icons.forum_outlined,
      ),
      SessionPortalAction.readSessionDiffs => (
        'SESSION',
        'Read session diffs',
        'Read session diffs',
        Icons.difference_outlined,
      ),
      SessionPortalAction.branchFanout => (
        'BRANCH',
        'Branch fan-out',
        'Branch fan-out',
        Icons.call_split_rounded,
      ),
      SessionPortalAction.branchPeek => (
        'BRANCH',
        'Peeked branch',
        'Peek branch',
        Icons.visibility_outlined,
      ),
      SessionPortalAction.branchReturn => (
        'BRANCH',
        'Returned branch',
        'Return branch',
        Icons.merge_type_rounded,
      ),
    };

    final branchTitles = <String>[
      for (final b in meta.branches)
        if (_cleanResolved(b.title) != null) _cleanResolved(b.title)!,
    ];
    final shortBranch = branchId != null ? formatPolyglotShortId(branchId) : null;
    final primary = switch (meta.action) {
      SessionPortalAction.branchFanout =>
        branchTitles.isNotEmpty
            ? branchTitles.join(', ')
            : (meta.branches.isNotEmpty
                  ? _plural(meta.branches.length, 'branch', 'branches')
                  : (displayTitle ??
                        (sid != null ? formatPolyglotShortId(sid) : null))),
      SessionPortalAction.branchPeek =>
        shortBranch ??
            displayTitle ??
            (sid != null ? formatPolyglotShortId(sid) : null),
      _ =>
        displayTitle ?? (sid != null ? formatPolyglotShortId(sid) : null),
    };

    if (hasError) {
      return PolyglotToolPresentation(
        canonicalToolName: effectiveCanonical,
        category: PolyglotToolCategory.sessionPortal,
        badgeLabel: badgeLabel,
        title: isDenied ? '$errorTitle · Denied' : '$errorTitle · Failed',
        summary: primary,
        accent: PolyglotToolAccent.primary,
        icon: icon,
        isError: true,
        metadataChips: List<String>.unmodifiable(<String>[
          if (isDenied) 'denied',
          if (nodeLabel != null) '@$nodeLabel',
        ]),
      );
    }

    final extraChips = <String>[
      if (meta.outcome == SessionPortalOutcome.dispatched) 'dispatched',
      if (meta.outcome == SessionPortalOutcome.queued) 'queued',
      if (meta.diffCount != null) _plural(meta.diffCount!, 'diff'),
      if (meta.action == SessionPortalAction.branchFanout) ...branchTitles,
      if ((meta.action == SessionPortalAction.readSession ||
              meta.action == SessionPortalAction.branchPeek) &&
          shortBranch != null)
        shortBranch,
    ];

    final cleanPrimary = primary?.trim();
    final cleanNode = nodeLabel?.trim();
    final summary = cleanPrimary != null && cleanPrimary.isNotEmpty
        ? (cleanNode != null && cleanNode.isNotEmpty
              ? '$cleanPrimary · @$cleanNode'
              : cleanPrimary)
        : (cleanNode != null && cleanNode.isNotEmpty ? '@$cleanNode' : null);
    final targetTitle = meta.action == SessionPortalAction.branchFanout
        ? (branchTitles.isNotEmpty ? branchTitles.join(', ') : displayTitle)
        : (meta.action == SessionPortalAction.branchPeek
              ? (shortBranch ?? displayTitle)
              : displayTitle);
    final target = PolyglotSessionPortalTarget(
      sessionId: sid,
      nodeId: nodeId,
      nodeLabel: friendlyNodeName,
      branchId: branchId,
      displayTitle: targetTitle,
    );
    return PolyglotToolPresentation(
      canonicalToolName: effectiveCanonical,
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

  static PolyglotToolPresentation _presentSessionPortal(
    String canonical, {
    required List<Map<Object?, Object?>> inMaps,
    required List<Map<Object?, Object?>> outMaps,
    required _ToolErrorState error,
    String? Function(String sessionId)? sessionTitleResolver,
    String? Function(String nodeId)? nodeNameResolver,
  }) {
    final outSession = _firstNestedMap(outMaps, 'session');
    final allMaps = <Map<Object?, Object?>>[...outMaps, ...inMaps];
    final nodeId = allMaps.firstString(const ['nodeId', 'node_id']);
    final friendlyNodeName =
        allMaps.firstString(const ['nodeName', 'node_name']) ??
        (nodeId != null ? _cleanResolved(nodeNameResolver?.call(nodeId)) : null);
    final nodeLabel =
        friendlyNodeName ??
        (nodeId != null ? formatPolyglotShortId(nodeId) : null);

    String? sessionIdOf({required bool allowGenericIdInArgs}) =>
        (outSession != null
            ? _firstStringInMap(outSession, const ['id', 'sessionId'])
            : null) ??
        outMaps.firstString(const [
          'targetSessionId', 'sessionId', 'session_id',
        ]) ??
        inMaps.firstString(
          allowGenericIdInArgs
              ? const [
                  'targetSessionId', 'target_session_id',
                  'sessionId', 'session_id', 'id',
                ]
              : const ['targetSessionId', 'sessionId', 'session_id'],
        );

    final payloadTitle =
        (outSession != null
            ? _firstStringInMap(outSession, const ['title'])
            : null) ??
        outMaps.firstString(const ['sessionTitle', 'session_title']) ??
        inMaps.firstString(const ['sessionTitle', 'title']);

    String? resolveTitle(String? sid) =>
        payloadTitle ??
        (sid != null ? _cleanResolved(sessionTitleResolver?.call(sid)) : null);

    String? labelFor(String? sid, [String? title]) =>
        title ?? (sid != null ? formatPolyglotShortId(sid) : null);

    PolyglotToolPresentation portal({
      String badgeLabel = 'SESSION',
      required String title,
      required String errorTitle,
      required IconData icon,
      required String? primary,
      required String? sessionId,
      String? branchId,
      String? targetTitle,
      List<String> extraChips = const <String>[],
    }) {
      if (error.hasError) {
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.sessionPortal,
          badgeLabel: badgeLabel,
          title: error.denied ? '$errorTitle · Denied' : '$errorTitle · Failed',
          summary: error.detail ?? primary,
          accent: PolyglotToolAccent.primary,
          icon: icon,
          isError: true,
          metadataChips: List<String>.unmodifiable(<String>[
            ?error.detail,
            if (nodeLabel != null) '@$nodeLabel',
          ]),
        );
      }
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
        displayTitle: targetTitle,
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
        final sid = sessionIdOf(allowGenericIdInArgs: false);
        final displayTitle = resolveTitle(sid);
        final agentId =
            (outSession != null
                ? _firstStringInMap(outSession, const ['agentId'])
                : null) ??
            inMaps.firstString(const ['agentId', 'agent_id']);
        return portal(
          title: 'Created session',
          errorTitle: 'Create session',
          icon: Icons.add_comment_outlined,
          primary: labelFor(sid, displayTitle),
          sessionId: sid,
          targetTitle: displayTitle,
          extraChips: <String>[
            ?agentId,
            if (outMaps.firstBool(const ['dispatched']) == true) 'dispatched',
          ],
        );

      case 'polyglot_send_to_session':
        final sid = sessionIdOf(allowGenericIdInArgs: true);
        final displayTitle = resolveTitle(sid);
        final prompt = inMaps.firstString(const ['prompt', 'message', 'text']);
        return portal(
          title: 'Sent to session',
          errorTitle: 'Send to session',
          icon: Icons.send_rounded,
          primary:
              labelFor(sid, displayTitle) ??
              (prompt != null ? _truncateSingleLine(prompt, 42) : null),
          sessionId: sid,
          targetTitle: displayTitle,
          extraChips: <String>[
            if (outMaps.firstBool(const ['queued']) == true) 'queued',
            if (inMaps.firstBool(const ['waitForTurn', 'wait_for_turn']) == true)
              'waited',
          ],
        );

      case 'polyglot_read_session':
        final sid = sessionIdOf(allowGenericIdInArgs: true);
        final displayTitle = resolveTitle(sid);
        final branchId = allMaps.firstString(const ['branchId', 'branch_id']);
        final entries = outMaps.firstList(const ['entries']);
        final totalTurns = outMaps.firstInt(const ['totalTurns']);
        final tailTurns = inMaps.firstInt(const ['tailTurns']);
        return portal(
          title: 'Read session',
          errorTitle: 'Read session',
          icon: Icons.forum_outlined,
          primary: labelFor(sid, displayTitle),
          sessionId: sid,
          branchId: branchId,
          targetTitle: displayTitle,
          extraChips: <String>[
            if (entries != null)
              _plural(entries.length, 'entry', 'entries')
            else if (totalTurns != null)
              _plural(totalTurns, 'turn')
            else if (tailTurns != null)
              'last ${_plural(tailTurns, 'turn')}',
            if (branchId != null) formatPolyglotShortId(branchId),
          ],
        );

      case 'polyglot_read_session_diffs':
        final sid = sessionIdOf(allowGenericIdInArgs: true);
        final displayTitle = resolveTitle(sid);
        final diffCount =
            outMaps.firstInt(const ['diffCount']) ??
            outMaps.firstList(const ['diffs'])?.length;
        return portal(
          title: 'Read session diffs',
          errorTitle: 'Read session diffs',
          icon: Icons.difference_outlined,
          primary: labelFor(sid, displayTitle),
          sessionId: sid,
          targetTitle: displayTitle,
          extraChips: <String>[if (diffCount != null) _plural(diffCount, 'diff')],
        );

      case 'polyglot_branch_fanout':
        final sid = sessionIdOf(allowGenericIdInArgs: true);
        final targets = _extractFanoutTargets(inMaps);
        final branches = outMaps.firstList(const ['branches']);
        var firstBranchId = allMaps.firstString(const ['branchId', 'branch_id']);
        String? firstBranchTitle;
        if (branches != null &&
            branches.isNotEmpty &&
            branches.first is Map<Object?, Object?>) {
          final first = branches.first! as Map<Object?, Object?>;
          firstBranchId ??= _firstStringInMap(first, const ['branchId', 'id']);
          firstBranchTitle = _firstStringInMap(first, const [
            'title', 'agentProfileId',
          ]);
        }
        final policy = allMaps.firstString(const [
          'returnPolicy', 'return_policy',
        ]);
        return portal(
          badgeLabel: 'BRANCH',
          title: 'Branch fan-out',
          errorTitle: 'Branch fan-out',
          icon: Icons.call_split_rounded,
          primary: targets.isNotEmpty
              ? targets.join(', ')
              : (branches != null && branches.isNotEmpty
                    ? _plural(branches.length, 'branch', 'branches')
                    : labelFor(sid)),
          sessionId: sid,
          branchId: firstBranchId,
          targetTitle: targets.isNotEmpty ? targets.join(', ') : firstBranchTitle,
          extraChips: <String>[...targets, ?policy],
        );

      case 'polyglot_branch_peek':
      default:
        final sid = sessionIdOf(allowGenericIdInArgs: true);
        final branchId = <Map<Object?, Object?>>[...inMaps, ...outMaps]
            .firstString(const [
              'readBranchId', 'read_branch_id',
              'peerBranchId', 'branchId', 'branch_id',
            ]);
        final shortBranch = branchId != null
            ? formatPolyglotShortId(branchId)
            : null;
        return portal(
          badgeLabel: 'BRANCH',
          title: 'Peeked branch',
          errorTitle: 'Peek branch',
          icon: Icons.visibility_outlined,
          primary: shortBranch ?? labelFor(sid),
          sessionId: sid,
          branchId: branchId,
          targetTitle: shortBranch,
          extraChips: <String>[?shortBranch],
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
    required _ToolErrorState error,
  }) {
    final changed = outMaps.firstBool(const ['changed']);

    PolyglotToolPresentation ctrl({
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
          'currentMode',
          'uiMode',
          'current',
          'mode',
        ]);
        final requested = inMaps.firstString(const ['mode', 'uiMode']);
        if (error.hasError) {
          final status = error.reasonLower == 'unsupported'
              ? 'Unsupported'
              : 'Failed';
          return ctrl(
            title: 'UI Mode · $status',
            icon: Icons.view_quilt_outlined,
            summary:
                error.detail ??
                (requested != null ? 'requested $requested' : null),
            isError: true,
          );
        }
        final mode = current ?? requested;
        final previous = outMaps.firstString(const [
          'previousMode',
          'previous',
        ]);
        return ctrl(
          title: mode != null ? 'UI Mode · ${mode.toUpperCase()}' : 'UI Mode',
          icon: Icons.view_quilt_outlined,
          summary: changed == false
              ? 'unchanged'
              : (previous != null &&
                        mode != null &&
                        previous.toLowerCase() != mode.toLowerCase()
                    ? 'from ${previous.toUpperCase()}'
                    : null),
        );

      case 'polyglot_set_cot_visibility':
        if (error.hasError) {
          final status = error.reasonLower == 'unsupported'
              ? 'Unsupported'
              : 'Failed';
          return ctrl(
            title: 'CoT · $status',
            icon: Icons.psychology_outlined,
            summary: error.detail,
            isError: true,
          );
        }
        final visible =
            outMaps.firstBool(const ['showChainOfThought', 'visible']) ??
            inMaps.firstBool(const ['visible', 'showChainOfThought']);
        return ctrl(
          title: 'CoT · ${switch (visible) {
            true => 'Visible',
            false => 'Hidden',
            null => 'Checked',
          }}',
          icon: Icons.psychology_outlined,
          summary: changed == false ? 'unchanged' : null,
        );

      case 'polyglot_set_reasoning_effort':
      default:
        // TD-003: `{ok, nodeId, sessionId, optionId, previous, current, changed, available}`
        // plus rejection reasons `lower_bound_rejected` and `unsupported`.
        final current = outMaps.firstString(const ['current', 'effort']);
        final requested = inMaps.firstString(const ['effort']);
        final isKnownReason =
            error.reasonLower == 'lower_bound_rejected' ||
            error.reasonLower == 'unsupported';
        if (error.hasError || isKnownReason) {
          final title = switch (error.reasonLower) {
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
                    : (!isKnownReason && error.detail != null
                          ? error.detail
                          : (requested != null
                                ? 'requested $requested'
                                : error.detail)));
          return ctrl(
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
        final previous = outMaps.firstString(const ['previous']);
        return ctrl(
          title: effort != null ? 'Effort · $effort' : 'Effort',
          icon: Icons.tune_rounded,
          summary: changed == false
              ? 'unchanged'
              : (previous != null &&
                        effort != null &&
                        previous.toLowerCase() != effort.toLowerCase()
                    ? 'from $previous'
                    : null),
        );
    }
  }

  // ---------------------------------------------------------------------------
  // Family 3: Phone-Use Controls (`pu_*`)
  // ---------------------------------------------------------------------------

  static PolyglotToolPresentation _presentPhoneControl(
    String canonical, {
    required List<Map<Object?, Object?>> inMaps,
    required List<Map<Object?, Object?>> outMaps,
    required _ToolErrorState error,
  }) {
    final allMaps = <Map<Object?, Object?>>[...inMaps, ...outMaps];

    PolyglotToolPresentation phone(
      String title,
      IconData icon, {
      String? summary,
      List<String> chips = const <String>[],
    }) => PolyglotToolPresentation(
      canonicalToolName: canonical,
      category: PolyglotToolCategory.deviceControl,
      badgeLabel: 'PHONE',
      title: error.hasError ? '$title · Failed' : title,
      summary: error.hasError ? (error.detail ?? summary) : summary,
      accent: PolyglotToolAccent.secondary,
      icon: icon,
      isError: error.hasError,
      metadataChips: List<String>.unmodifiable(
        error.hasError ? <String>[?error.detail] : chips,
      ),
    );

    switch (canonical) {
      case 'pu_screenshot':
        final w = outMaps.firstInt(const ['width', 'w']);
        final h = outMaps.firstInt(const ['height', 'h']);
        final dims = w != null && h != null ? '$w×$h' : null;
        final device = allMaps.firstString(const ['device', 'deviceId']);
        return phone(
          'Screenshot',
          Icons.screenshot_outlined,
          summary: dims ?? device,
          chips: <String>[?dims, if (device != null && device != dims) device],
        );

      case 'pu_click':
        final x = inMaps.firstInt(const ['x']);
        final y = inMaps.firstInt(const ['y']);
        final label = inMaps.firstString(const ['label', 'text', 'element']);
        final coords = x != null && y != null ? '($x, $y)' : null;
        return phone(
          inMaps.firstBool(const ['longPress', 'long_press']) == true
              ? 'Long-press'
              : (inMaps.firstBool(const ['doubleTap', 'double_tap']) == true
                    ? 'Double-tap'
                    : 'Tap'),
          Icons.touch_app_outlined,
          summary: label != null && coords != null
              ? '${_truncateSingleLine(label, 28)} $coords'
              : (label != null ? _truncateSingleLine(label, 36) : coords),
          chips: <String>[?coords],
        );

      case 'pu_swipe':
        final direction = inMaps.firstString(const ['direction']);
        final x1 = inMaps.firstInt(const ['startX', 'start_x']);
        final y1 = inMaps.firstInt(const ['startY', 'start_y']);
        final x2 = inMaps.firstInt(const ['endX', 'end_x']);
        final y2 = inMaps.firstInt(const ['endY', 'end_y']);
        final vector = x1 != null && y1 != null && x2 != null && y2 != null
            ? '($x1, $y1) → ($x2, $y2)'
            : null;
        return phone(
          'Swipe',
          Icons.swipe_outlined,
          summary: direction ?? vector,
          chips: <String>[if (direction != null && vector != null) vector],
        );

      case 'pu_type':
        final text = inMaps.firstString(const ['text', 'input']);
        return phone(
          'Type text',
          Icons.keyboard_outlined,
          summary: text != null ? '"${_truncateSingleLine(text, 40)}"' : null,
        );

      case 'pu_open_app':
        final app = allMaps.firstString(const [
          'appName', 'app_name', 'app', 'packageName', 'package_name',
        ]);
        return phone(
          'Open app',
          Icons.apps_rounded,
          summary: app != null ? _truncateSingleLine(app, 42) : null,
        );

      case 'pu_batch':
        final actions = inMaps.firstList(const ['actions', 'steps']);
        final count = actions?.length ?? outMaps.firstInt(const ['count']);
        final names = <String>[
          if (actions != null)
            for (final item in actions)
              if (item is Map<Object?, Object?>)
                ?_firstStringInMap(
                  item,
                  const ['action', 'tool', 'op'],
                )?.replaceFirst(_puPrefixPattern, ''),
        ];
        final countLabel = count != null ? _plural(count, 'action') : null;
        final preview = names.isNotEmpty ? names.take(3).join(', ') : null;
        return phone(
          'Phone batch',
          Icons.playlist_play_rounded,
          summary: countLabel != null && preview != null
              ? '$countLabel · $preview'
              : (countLabel ?? preview),
          chips: names.take(4).toList(growable: false),
        );

      case 'pu_ui_tree':
        final nodeCount =
            outMaps.firstInt(const ['nodeCount', 'node_count', 'count']) ??
            outMaps.firstList(const ['nodes'])?.length;
        final pkg = allMaps.firstString(const ['packageName', 'app']);
        final countLabel = nodeCount != null ? _plural(nodeCount, 'node') : null;
        return phone(
          'Inspect UI tree',
          Icons.account_tree_outlined,
          summary: pkg ?? countLabel,
          chips: <String>[if (pkg != null && countLabel != null) countLabel],
        );

      case 'pu_key':
        final keyName = inMaps.firstString(const ['key', 'keyCode', 'key_code']);
        return phone(
          'Press key',
          Icons.keyboard_command_key_rounded,
          summary: keyName?.toUpperCase(),
        );

      case 'pu_list_apps':
        final count =
            outMaps.firstList(const ['apps', 'packages'])?.length ??
            outMaps.firstInt(const ['count']);
        final filter = inMaps.firstString(const ['query', 'filter']);
        return phone(
          'List apps',
          Icons.grid_view_rounded,
          summary: count != null
              ? _plural(count, 'app')
              : (filter != null ? 'filter: $filter' : null),
          chips: <String>[
            if (count != null && filter != null) 'filter: $filter',
          ],
        );

      case 'pu_status':
      default:
        final model = outMaps.firstString(const ['model', 'deviceName']);
        final state = outMaps.firstString(const ['state', 'status']);
        final foreground = outMaps.firstString(const [
          'foregroundApp', 'packageName',
        ]);
        final parts = <String>[
          ?model,
          ?state,
          if (model == null && state == null) ?foreground,
        ];
        return phone(
          'Phone status',
          Icons.smartphone_outlined,
          summary: parts.isNotEmpty ? parts.join(' · ') : null,
          chips: <String>[
            if (foreground != null && (model != null || state != null))
              foreground,
          ],
        );
    }
  }

  // ---------------------------------------------------------------------------
  // Internal Payload Helpers (real ACP / MCP envelopes only)
  // ---------------------------------------------------------------------------

  static List<Map<Object?, Object?>> _unwrapMaps(Object? raw, {int depth = 0}) {
    if (raw == null || depth > _maxUnwrapDepth) {
      return const <Map<Object?, Object?>>[];
    }
    final root = _decodeJsonMap(raw);
    if (root == null) return const <Map<Object?, Object?>>[];
    return <Map<Object?, Object?>>[
      for (final key in _envelopeKeys)
        if (_lookupIgnoreCase(root, key) case final nested?)
          ..._unwrapMaps(nested, depth: depth + 1),
      if (_lookupIgnoreCase(root, 'content') case final List<Object?> items)
        for (final item in items)
          if (item is Map<Object?, Object?>)
            if (_lookupIgnoreCase(item, 'text') case final String text)
              if (text.trim().startsWith('{'))
                ..._unwrapMaps(text, depth: depth + 1),
      root,
    ];
  }

  static Map<Object?, Object?>? _decodeJsonMap(Object? raw) {
    if (raw is Map<Object?, Object?>) return raw;
    if (raw is! String) return null;
    final trimmed = raw.trim();
    if (!trimmed.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<Object?, Object?>) return decoded;
    } catch (_) {}
    return null;
  }

  static Map<Object?, Object?>? _firstNestedMap(
    List<Map<Object?, Object?>> maps,
    String key,
  ) {
    for (final map in maps) {
      if (_decodeJsonMap(_lookupIgnoreCase(map, key)) case final found?) {
        return found;
      }
    }
    return null;
  }

  static Object? _lookupIgnoreCase(Map<Object?, Object?> map, String key) {
    if (map.containsKey(key)) return map[key];
    final target = key.toLowerCase();
    for (final e in map.entries) {
      if (e.key is String && (e.key! as String).toLowerCase() == target) {
        return e.value;
      }
    }
    return null;
  }

  static String? _firstStringInMap(
    Map<Object?, Object?> map,
    List<String> keys,
  ) {
    for (final key in keys) {
      if (_lookupIgnoreCase(map, key) case final String v
          when v.trim().isNotEmpty) {
        return v.trim();
      }
    }
    return null;
  }

  static List<String> _extractFanoutTargets(List<Map<Object?, Object?>> maps) {
    final targets = <String>[];
    if (maps.firstValue(const ['targets']) case final List<Object?> raw) {
      for (final item in raw) {
        if (item is String && item.trim().isNotEmpty) {
          targets.add(item.trim());
        } else if (item is Map<Object?, Object?>) {
          final id = _firstStringInMap(item, const [
            'agentProfileId', 'agent_profile_id', 'agentId',
          ]);
          if (id != null) targets.add(id);
        }
      }
    }
    return targets;
  }

  static String _plural(int count, String singular, [String? plural]) =>
      '$count ${count == 1 ? singular : (plural ?? '${singular}s')}';

  static String _truncateSingleLine(String text, int maxChars) {
    final flat = text.replaceAll(_whitespacePattern, ' ').trim();
    return flat.length <= maxChars ? flat : '${flat.substring(0, maxChars - 1)}…';
  }
}

final class _ToolErrorState {
  const _ToolErrorState({
    required this.hasError,
    required this.denied,
    this.reasonLower,
    this.detail,
  });

  final bool hasError;
  final bool denied;
  final String? reasonLower;
  final String? detail;
}

extension _MapListLookup on List<Map<Object?, Object?>> {
  String? firstString(List<String> keys) {
    for (final map in this) {
      if (PolyglotToolPresenter._firstStringInMap(map, keys) case final v?) {
        return v;
      }
    }
    return null;
  }

  Object? firstValue(List<String> keys) {
    for (final map in this) {
      for (final key in keys) {
        if (PolyglotToolPresenter._lookupIgnoreCase(map, key) case final v?) {
          return v;
        }
      }
    }
    return null;
  }

  bool? firstBool(List<String> keys) {
    for (final map in this) {
      for (final key in keys) {
        final v = PolyglotToolPresenter._lookupIgnoreCase(map, key);
        if (v is bool) return v;
        if (v is String) {
          final lower = v.trim().toLowerCase();
          if (lower == 'true') return true;
          if (lower == 'false') return false;
        }
      }
    }
    return null;
  }

  int? firstInt(List<String> keys) {
    for (final map in this) {
      for (final key in keys) {
        final v = PolyglotToolPresenter._lookupIgnoreCase(map, key);
        if (v is int) return v;
        if (v is num) return v.round();
        if (v is String) {
          final parsed = num.tryParse(v.trim());
          if (parsed != null) return parsed.round();
        }
      }
    }
    return null;
  }

  List<Object?>? firstList(List<String> keys) {
    for (final map in this) {
      for (final key in keys) {
        if (PolyglotToolPresenter._lookupIgnoreCase(map, key)
            case final List<Object?> list) {
          return list;
        }
      }
    }
    return null;
  }
}
