import 'dart:async';

import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../agents/agent_profile.dart';
import '../../../../services/shell_assistant_service.dart';
import '../../../../services/skills_registry.dart';
import '../../../../services/workspace_file_indexer.dart';
import '../../../../session/slash_command_catalog.dart';
import '../composer_overlays.dart';
import '../markdown_text_controller.dart';

/// Inline shell execution mode triggered by typing `!` (agent-aware) or `!!`
/// (local-only private) at the start of the composer textarea.
enum ComposerShellMode {
  /// `!cmd`: executes locally and buffers command + output for the next agent prompt.
  agentAware,

  /// `!!cmd`: executes locally only; hidden from the agent and cross-session readers.
  localOnly,
}

/// Snapshot of composer inputs inspected by [ComposerPopoverCoordinator] when
/// recalculating inline `/` slash commands, `@` mentions, and `!`/`!!` shell state.
typedef ComposerPopoverContext = ({
  TextEditingController controller,
  bool focusDialogOpen,
  bool heroMode,
  bool canRunShellCommand,
  ComposerWorkflowMode? activeWorkflowMode,
  AgentProviderKind providerKind,
  String agentName,
  List<AvailableCommand> availableCommands,
  List<AgentProfile> availableProfiles,
  List<PolyglotSkill> hubSkills,
  String? workspacePath,
  List<SessionReferenceOption> availableSessions,
  ShellAssistantProvider? shellAssistant,
  bool Function(ComposerWorkflowMode mode) supportsWorkflowMode,
  VoidCallback onSchedulePostFrameUpdate,
  VoidCallback onExitMarkdownPreview,
  ValueChanged<ComposerWorkflowMode> onPromoteWorkflowMode,
});

/// Coordinates inline composer popovers (`/` slash commands, `@` session &
/// workspace context mentions, and `!`/`!!` shell mode with syntax highlighting
/// and `Tab` completion).
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar`.
final class ComposerPopoverCoordinator extends ChangeNotifier {
  ComposerPopoverCoordinator({
    Future<List<WorkspaceContextItem>> Function({
      required String workspacePath,
      required String query,
      required int limit,
    })?
    workspaceSearch,
  }) : _workspaceSearch = workspaceSearch ?? WorkspaceFileIndexer.search;

  final Future<List<WorkspaceContextItem>> Function({
    required String workspacePath,
    required String query,
    required int limit,
  })
  _workspaceSearch;

  bool _disposed = false;

  // Floating grouped `/` slash-command state
  SlashCommandCatalogResult _slashCatalog = const SlashCommandCatalogResult(
    entries: [],
    sections: [],
  );
  int _slashSelectedIndex = 0;
  String? _dismissedSlashToken;
  UnsupportedCommandNotice? _unsupportedNotice;

  // Inline `!` / `!!` shell state
  ComposerShellMode? _shellMode;
  ShellCompletionResult? _shellCompletion;
  int _shellCompletionSelectedIndex = 0;
  int _shellCompletionEpoch = 0;
  int _shellHighlightEpoch = 0;
  bool _shellHighlightInFlight = false;
  ({
    TextEditingController controller,
    ShellAssistantProvider shellAssistant,
    String text,
    String? cwd,
  })?
  _pendingShellHighlight;
  String? _lastShellHighlightQueryText;
  String? _lastShellHighlightQueryCwd;
  String _lastObservedShellText = '';
  bool _suppressNextShellCompletionClear = false;

  // Floating `@` workspace/session context picker state
  String? _activeMentionQuery;
  int _mentionStartOffset = -1;
  int? _dismissedMentionOffset;
  String? _dismissedMentionToken;
  List<WorkspaceContextItem> _mentionMatches = const <WorkspaceContextItem>[];
  List<SessionReferenceOption> _mentionSessionMatches =
      const <SessionReferenceOption>[];
  int _mentionSelectedIndex = 0;
  bool _mentionScanning = false;
  int _mentionSearchEpoch = 0;

  SlashCommandCatalogResult get slashCatalog => _slashCatalog;
  int get slashSelectedIndex => _slashSelectedIndex;
  UnsupportedCommandNotice? get unsupportedNotice => _unsupportedNotice;

  ComposerShellMode? get shellMode => _shellMode;
  ShellCompletionResult? get shellCompletion => _shellCompletion;
  int get shellCompletionSelectedIndex => _shellCompletionSelectedIndex;

  String? get activeMentionQuery => _activeMentionQuery;
  int get mentionStartOffset => _mentionStartOffset;
  List<WorkspaceContextItem> get mentionMatches => _mentionMatches;
  List<SessionReferenceOption> get mentionSessionMatches =>
      _mentionSessionMatches;
  int get mentionSelectedIndex => _mentionSelectedIndex;
  int get mentionTotalCount =>
      _mentionSessionMatches.length + _mentionMatches.length;
  bool get mentionScanning => _mentionScanning;

  bool get hasSlashPopover => !_slashCatalog.isEmpty;
  bool get hasMentionPopover => _activeMentionQuery != null;
  bool get hasShellCompletionPopover =>
      _shellMode != null &&
      _shellCompletion != null &&
      !_shellCompletion!.isEmpty;
  bool get hasAnyPopover =>
      hasSlashPopover || hasMentionPopover || hasShellCompletionPopover;

  /// Extracts the leading `/token` when [text] starts with `/`.
  static String? leadingSlashToken(String text) {
    if (!text.startsWith('/')) return null;
    final m = RegExp(r'^/[^\s]*').firstMatch(text);
    return m?.group(0);
  }

  /// Extracts the `@token` starting at [atIndex] in [text].
  static String? mentionTokenAt(String text, int atIndex) {
    if (atIndex < 0 || atIndex >= text.length || text[atIndex] != '@') {
      return null;
    }
    final m = RegExp(r'^@[^\s@]*').firstMatch(text.substring(atIndex));
    return m?.group(0);
  }

  void clearSlashState() {
    _slashCatalog = const SlashCommandCatalogResult(entries: [], sections: []);
    _slashSelectedIndex = 0;
  }

  void clearMentionState() {
    _activeMentionQuery = null;
    _mentionStartOffset = -1;
    _mentionMatches = const <WorkspaceContextItem>[];
    _mentionSessionMatches = const <SessionReferenceOption>[];
    _mentionSelectedIndex = 0;
    _mentionScanning = false;
  }

  void clearShellCompletionState() {
    _shellCompletion = null;
    _shellCompletionSelectedIndex = 0;
    _shellCompletionEpoch++;
  }

  void clearUnsupportedNotice() {
    _unsupportedNotice = null;
  }

  void clearDismissedTokens() {
    _dismissedSlashToken = null;
    _dismissedMentionOffset = null;
    _dismissedMentionToken = null;
  }

  void clearDismissedSlashToken() {
    _dismissedSlashToken = null;
  }

  void clearDismissedMentionToken() {
    _dismissedMentionOffset = null;
    _dismissedMentionToken = null;
  }

  /// Suppresses auto-opening `/` or `@` popovers while skimming recalled
  /// history entries.
  void suppressPopoversForRecalledText(String text) {
    _dismissedSlashToken = leadingSlashToken(text);
    final lastAt = text.lastIndexOf('@');
    if (lastAt >= 0) {
      _dismissedMentionOffset = lastAt;
      _dismissedMentionToken = mentionTokenAt(text, lastAt);
    } else {
      _dismissedMentionOffset = null;
      _dismissedMentionToken = null;
    }
  }

  void dismissSlashForText(String text) {
    _dismissedSlashToken = leadingSlashToken(text);
    clearSlashState();
  }

  void dismissMentionForText(String text) {
    final offset = _mentionStartOffset;
    _dismissedMentionOffset = offset >= 0 ? offset : null;
    _dismissedMentionToken = mentionTokenAt(text, offset);
    clearMentionState();
  }

  void moveSlashSelection(int delta) {
    final count = _slashCatalog.entries.length;
    if (count <= 0) return;
    _slashSelectedIndex = (_slashSelectedIndex + delta + count) % count;
  }

  void moveMentionSelection(int delta) {
    final count = mentionTotalCount;
    if (count <= 0) return;
    _mentionSelectedIndex = (_mentionSelectedIndex + delta + count) % count;
  }

  void moveShellCompletionSelection(int delta) {
    final count = _shellCompletion?.items.length ?? 0;
    if (count <= 0) return;
    _shellCompletionSelectedIndex =
        (_shellCompletionSelectedIndex + delta + count) % count;
  }

  void setShellMode(ComposerShellMode? mode) {
    _shellMode = mode;
  }

  /// Exits inline `!`/`!!` shell mode and disables shell syntax spans on [controller].
  void exitShellMode(TextEditingController controller) {
    _pendingShellHighlight = null;
    _shellHighlightInFlight = false;
    _shellHighlightEpoch++;
    _shellMode = null;
    _lastShellHighlightQueryText = null;
    _lastShellHighlightQueryCwd = null;
    _lastObservedShellText = '';
    clearShellCompletionState();
    if (controller is MarkdownTextEditingController) {
      controller.setShellHighlight(active: false);
    }
  }

  /// Synchronizes inline shell syntax highlighting with zero-delay in-flight
  /// coalescing.
  void syncShellHighlight({
    required TextEditingController controller,
    required ShellAssistantProvider? shellAssistant,
    required String? workspacePath,
    bool immediate = false,
    bool force = false,
  }) {
    if (_shellMode == null) {
      _pendingShellHighlight = null;
      _shellHighlightInFlight = false;
      _shellHighlightEpoch++;
      _lastShellHighlightQueryText = null;
      _lastShellHighlightQueryCwd = null;
      if (controller is MarkdownTextEditingController) {
        controller.setShellHighlight(active: false);
      }
      return;
    }

    final text = controller.text;

    // Ensure Markdown styling is disabled while in shell mode without
    // wiping projected spans for the current command.
    if (controller is MarkdownTextEditingController &&
        !controller.isShellModeActive) {
      controller.setShellHighlight(active: true);
    }

    if (shellAssistant == null) return;
    if (text.isEmpty) {
      _pendingShellHighlight = null;
      _shellHighlightEpoch++;
      _lastShellHighlightQueryText = '';
      _lastShellHighlightQueryCwd = workspacePath;
      if (controller is MarkdownTextEditingController) {
        controller.setShellHighlight(active: true, text: '', spans: const []);
      }
      unawaited(shellAssistant.ensureReady());
      return;
    }

    if (!force &&
        _lastShellHighlightQueryText == text &&
        _lastShellHighlightQueryCwd == workspacePath) {
      return;
    }
    _lastShellHighlightQueryText = text;
    _lastShellHighlightQueryCwd = workspacePath;

    // Zero-delay in-flight coalescing: dispatch immediately if idle (~1-3ms
    // local IPC), or coalesce bursts into a single latest-wins follow-up
    // without artificial debounce frames.
    if (_shellHighlightInFlight && !force) {
      _pendingShellHighlight = (
        controller: controller,
        shellAssistant: shellAssistant,
        text: text,
        cwd: workspacePath,
      );
      return;
    }

    unawaited(
      _dispatchShellHighlight(
        controller: controller,
        shellAssistant: shellAssistant,
        text: text,
        cwd: workspacePath,
      ),
    );
  }

  Future<void> _dispatchShellHighlight({
    required TextEditingController controller,
    required ShellAssistantProvider shellAssistant,
    required String text,
    required String? cwd,
  }) async {
    if (_disposed || _shellMode == null) return;

    final epoch = ++_shellHighlightEpoch;
    _shellHighlightInFlight = true;
    _pendingShellHighlight = null;

    try {
      final spans = await shellAssistant.highlight(text, cwd: cwd);
      if (_disposed || _shellMode == null || epoch != _shellHighlightEpoch) {
        return;
      }
      if (controller is MarkdownTextEditingController) {
        // Apply even if the user already typed another character: controller's
        // prefix/suffix projection carries these fresh spans smoothly onto the
        // newest text while the coalesced follow-up query completes.
        controller.setShellHighlight(active: true, text: text, spans: spans);
      }
    } finally {
      if (epoch == _shellHighlightEpoch) {
        _shellHighlightInFlight = false;
        final next = _pendingShellHighlight;
        _pendingShellHighlight = null;
        if (next != null && !_disposed && _shellMode != null) {
          unawaited(
            _dispatchShellHighlight(
              controller: next.controller,
              shellAssistant: next.shellAssistant,
              text: next.text,
              cwd: next.cwd,
            ),
          );
        }
      }
    }
  }

  /// Invalidates any in-flight shell syntax highlight or Tab completion
  /// requests (e.g. when `controller` or `shellAssistant` swaps across a
  /// local <-> remote target switch in `didUpdateWidget`).
  void invalidateShellRequests() {
    _shellHighlightEpoch++;
    _shellCompletionEpoch++;
    _shellHighlightInFlight = false;
    _pendingShellHighlight = null;
    _lastShellHighlightQueryText = null;
    _lastShellHighlightQueryCwd = null;
    _shellCompletion = null;
    _shellCompletionSelectedIndex = 0;
  }

  /// Requests shell `Tab` completion for the active `!`/`!!` command line.
  Future<void> triggerShellTabCompletion({
    required TextEditingController controller,
    required ShellAssistantProvider? shellAssistant,
    required String? workspacePath,
    required VoidCallback onRequestFocus,
  }) async {
    if (shellAssistant == null || _shellMode == null || _disposed) return;
    final text = controller.text;
    final sel = controller.selection;
    final cursor = sel.isValid && sel.baseOffset >= 0
        ? sel.baseOffset.clamp(0, text.length)
        : text.length;
    final epoch = ++_shellCompletionEpoch;

    final result = await shellAssistant.complete(
      text,
      cursorOffset: cursor,
      cwd: workspacePath,
    );
    if (_disposed ||
        epoch != _shellCompletionEpoch ||
        _shellMode == null ||
        controller.text != text) {
      return;
    }

    if (result.isEmpty) {
      if (_shellCompletion != null) {
        clearShellCompletionState();
        notifyListeners();
      }
      return;
    }

    if (result.items.length == 1) {
      applyShellCompletionItem(
        controller: controller,
        item: result.items.first,
        explicitResult: result,
        onRequestFocus: onRequestFocus,
      );
      return;
    }

    var effectiveResult = result;
    if (result.commonPrefix.length > result.prefix.length &&
        result.replaceStart >= 0 &&
        result.replaceEnd <= text.length &&
        result.replaceStart <= result.replaceEnd) {
      final expanded =
          '${text.substring(0, result.replaceStart)}${result.commonPrefix}${text.substring(result.replaceEnd)}';
      final nextCursor = result.replaceStart + result.commonPrefix.length;
      _suppressNextShellCompletionClear = true;
      controller.value = TextEditingValue(
        text: expanded,
        selection: TextSelection.collapsed(offset: nextCursor),
      );
      _suppressNextShellCompletionClear = false;
      effectiveResult = ShellCompletionResult(
        replaceStart: result.replaceStart,
        replaceEnd: nextCursor,
        prefix: result.commonPrefix,
        commonPrefix: result.commonPrefix,
        items: result.items,
      );
    }

    _shellCompletion = effectiveResult;
    _shellCompletionSelectedIndex = 0;
    notifyListeners();
  }

  /// Applies a selected shell completion candidate into [controller].
  void applyShellCompletionItem({
    required TextEditingController controller,
    required ShellCompletionItem item,
    ShellCompletionResult? explicitResult,
    required VoidCallback onRequestFocus,
  }) {
    final result = explicitResult ?? _shellCompletion;
    if (result == null) return;
    final text = controller.text;
    final start = result.replaceStart.clamp(0, text.length);
    final end = result.replaceEnd.clamp(start, text.length);
    final after = text.substring(end);
    final needsSpace =
        item.appendSpaceOnComplete &&
        (after.isEmpty || (!after.startsWith(' ') && !after.startsWith('\t')));
    final insertion = needsSpace ? '${item.value} ' : item.value;
    final nextText = '${text.substring(0, start)}$insertion$after';
    final nextCursor = start + insertion.length;

    clearShellCompletionState();
    controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextCursor),
    );
    notifyListeners();
    onRequestFocus();
  }

  /// Recomputes `!`/`!!` shell triggers, `/<workflow> ` promotions, `/` slash
  /// catalogs, and `@` session/file mentions from the current composer context.
  void updateInlinePopovers(
    ComposerPopoverContext ctx, {
    bool allowControllerMutation = true,
  }) {
    if (ctx.focusDialogOpen || _disposed) return;
    final text = ctx.controller.text;

    // Detect leading `!` (agent-aware shell) or `!!` (local-only private shell)
    // and transition smoothly into Aerospace terminal command mode.
    if (ctx.canRunShellCommand && ctx.activeWorkflowMode == null) {
      if (_shellMode == null && text.startsWith('!')) {
        if (!allowControllerMutation) {
          ctx.onSchedulePostFrameUpdate();
          return;
        }
        final isDouble = text.startsWith('!!');
        final remainder = text.substring(isDouble ? 2 : 1);
        _shellMode = isDouble
            ? ComposerShellMode.localOnly
            : ComposerShellMode.agentAware;
        ctx.onExitMarkdownPreview();
        _dismissedSlashToken = null;
        clearSlashState();
        _unsupportedNotice = null;
        clearMentionState();
        clearShellCompletionState();
        ctx.controller.value = TextEditingValue(
          text: remainder,
          selection: TextSelection.collapsed(offset: remainder.length),
        );
        syncShellHighlight(
          controller: ctx.controller,
          shellAssistant: ctx.shellAssistant,
          workspacePath: ctx.workspacePath,
          immediate: true,
        );
        return;
      }
      if (_shellMode == ComposerShellMode.agentAware && text.startsWith('!')) {
        if (!allowControllerMutation) {
          ctx.onSchedulePostFrameUpdate();
          return;
        }
        final remainder = text.substring(1);
        _shellMode = ComposerShellMode.localOnly;
        clearShellCompletionState();
        ctx.controller.value = TextEditingValue(
          text: remainder,
          selection: TextSelection.collapsed(offset: remainder.length),
        );
        syncShellHighlight(
          controller: ctx.controller,
          shellAssistant: ctx.shellAssistant,
          workspacePath: ctx.workspacePath,
          immediate: true,
        );
        return;
      }
    }

    if (_shellMode != null) {
      clearSlashState();
      clearMentionState();
      _unsupportedNotice = null;
      final textChanged = text != _lastObservedShellText;
      _lastObservedShellText = text;
      if (textChanged && !_suppressNextShellCompletionClear) {
        clearShellCompletionState();
      }
      syncShellHighlight(
        controller: ctx.controller,
        shellAssistant: ctx.shellAssistant,
        workspacePath: ctx.workspacePath,
      );
      return;
    }

    // Automatically promote `/<workflow> <...>` into a crisp WorkflowModePill
    // when the active provider supports that workflow mode (or cross-provider
    // `/goal` & `/plan`).
    if (ctx.activeWorkflowMode == null && text.startsWith('/')) {
      final wfMatch = RegExp(
        r'^/([a-zA-Z0-9_-]+)\s+([\s\S]*)$',
      ).firstMatch(text);
      if (wfMatch != null) {
        final mode = ComposerWorkflowMode.fromCommandName(wfMatch.group(1)!);
        if (mode != null && ctx.supportsWorkflowMode(mode)) {
          if (!allowControllerMutation) {
            ctx.onSchedulePostFrameUpdate();
          } else {
            final remainder = wfMatch.group(2) ?? '';
            ctx.onPromoteWorkflowMode(mode);
            _dismissedSlashToken = null;
            clearSlashState();
            _unsupportedNotice = null;
            clearMentionState();
            ctx.controller.value = TextEditingValue(
              text: remainder,
              selection: TextSelection.collapsed(offset: remainder.length),
            );
            return;
          }
        }
      }
    }

    // Detect unsupported provider-specific commands (e.g. `/browser` on Codex)
    // to show a calm 1-click Switch Provider fallback banner (Figma 06A).
    _unsupportedNotice = ctx.activeWorkflowMode == null
        ? SlashCommandCatalog.detectUnsupportedCommand(
            rawInput: text,
            providerKind: ctx.providerKind,
            currentProviderName: ctx.agentName,
            advertisedCommands: ctx.availableCommands,
            availableProfiles: ctx.availableProfiles,
            hubSkills: ctx.hubSkills,
          )
        : null;

    final currentSlashToken = leadingSlashToken(text);
    if (_dismissedSlashToken != null &&
        currentSlashToken != _dismissedSlashToken) {
      _dismissedSlashToken = null;
    }
    if (_dismissedMentionOffset != null) {
      final currentDismissedMention = mentionTokenAt(
        text,
        _dismissedMentionOffset!,
      );
      if (currentDismissedMention != _dismissedMentionToken) {
        _dismissedMentionOffset = null;
        _dismissedMentionToken = null;
      }
    }

    final sel = ctx.controller.selection;
    final cursor = sel.isValid && sel.baseOffset >= 0
        ? sel.baseOffset.clamp(0, text.length)
        : text.length;
    final beforeCursor = text.substring(0, cursor);

    // 1. Check leading `/` slash command trigger (always active via Polyglot
    // Universal Commands & Skills Hub even before provider advertises commands!)
    if (ctx.activeWorkflowMode == null &&
        beforeCursor.startsWith('/') &&
        !beforeCursor.contains(' ') &&
        !beforeCursor.contains('\n')) {
      if (_dismissedSlashToken != null &&
          currentSlashToken == _dismissedSlashToken) {
        clearSlashState();
        clearMentionState();
        return;
      }
      final q = beforeCursor.substring(1);
      final nextCatalog = SlashCommandCatalog.build(
        query: q,
        providerKind: ctx.providerKind,
        providerName: ctx.agentName,
        advertisedCommands: ctx.availableCommands,
        hubSkills: ctx.hubSkills,
        hasActiveSession: !ctx.heroMode,
      );
      _slashCatalog = nextCatalog;
      if (_slashSelectedIndex >= nextCatalog.entries.length) {
        _slashSelectedIndex = 0;
      }
      clearMentionState();
      return;
    }
    clearSlashState();

    // 2. Check `@` context mention trigger (sessions + workspace files/folders)
    final ws = ctx.workspacePath;
    final hasWs = ws != null && ws.isNotEmpty;
    final hasSessions = ctx.availableSessions.isNotEmpty;
    if (hasWs || hasSessions) {
      final atMatch = RegExp(r'(?:^|\s)@([^\s@]*)$').firstMatch(beforeCursor);
      if (atMatch != null) {
        final query = atMatch.group(1) ?? '';
        final atIndex = beforeCursor.lastIndexOf('@');
        if (_dismissedMentionOffset == atIndex &&
            mentionTokenAt(text, atIndex) == _dismissedMentionToken) {
          clearMentionState();
          return;
        }
        final sessionMatches = filterSessionMentions(
          ctx.availableSessions,
          query,
        );
        if (_activeMentionQuery != query ||
            _mentionStartOffset != atIndex ||
            sessionMatches.length != _mentionSessionMatches.length) {
          _activeMentionQuery = query;
          _mentionStartOffset = atIndex;
          _mentionSessionMatches = sessionMatches;
          _mentionSelectedIndex = 0;
          if (hasWs) {
            unawaited(_runWorkspaceSearch(ws, query));
          } else {
            _mentionMatches = const <WorkspaceContextItem>[];
            _mentionScanning = false;
          }
        }
        return;
      }
    }
    clearMentionState();
  }

  /// Filters available local and remote sessions against a `@` mention query.
  static List<SessionReferenceOption> filterSessionMentions(
    List<SessionReferenceOption> all,
    String query,
  ) {
    if (all.isEmpty) return const <SessionReferenceOption>[];
    final trimmed = query.trim().toLowerCase();
    if (trimmed.isEmpty) {
      final locals = all.where((s) => !s.isRemote).toList(growable: false);
      final remotes = all.where((s) => s.isRemote).toList(growable: false);
      if (locals.isNotEmpty && remotes.isNotEmpty) {
        return <SessionReferenceOption>[...locals.take(4), ...remotes.take(3)];
      }
      return all.take(6).toList(growable: false);
    }
    final tokens = trimmed
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    return all
        .where((s) {
          final hay =
              '${s.title} ${s.projectName ?? ''} ${s.worktreeBranch ?? ''} ${s.remoteNodeName ?? ''} ${s.remoteNodeId ?? ''} ${s.id}'
                  .toLowerCase();
          return tokens.every(hay.contains);
        })
        .take(8)
        .toList(growable: false);
  }

  Future<void> _runWorkspaceSearch(String workspacePath, String query) async {
    final epoch = ++_mentionSearchEpoch;
    _mentionScanning = true;
    if (!_disposed) notifyListeners();
    final matches = await _workspaceSearch(
      workspacePath: workspacePath,
      query: query,
      limit: 8,
    );
    if (_disposed || epoch != _mentionSearchEpoch) return;
    _mentionMatches = matches;
    _mentionScanning = false;
    if (_mentionSelectedIndex >= mentionTotalCount) {
      _mentionSelectedIndex = 0;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingShellHighlight = null;
    super.dispose();
  }
}
