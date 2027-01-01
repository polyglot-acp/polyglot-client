import 'dart:async';
import 'dart:convert';

import 'package:acp/acp.dart' show ToolCallStatus;
import 'package:flutter/foundation.dart';

import '../../agents/agent_registry.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/desktop_window.dart';
import '../../infra/quick_prompt_bridge.dart';
import '../../infra/quick_prompt_hotkey.dart';
import '../../infra/quick_prompt_ipc.dart';
import '../../services/app_settings.dart';
import '../../session/session_controller.dart';
import '../../session/session_manager.dart';
import '../../session/transcript_models.dart';
import '../features/quick_prompt/quick_prompt_window.dart';
import '../features/settings/shortcuts_settings_tab.dart';

/// Coordinates both the dedicated floating Quick-Prompt host (isolated child
/// process on Windows / lazy borderless panel on macOS) and the in-window
/// fallback Quick-Prompt mode, plus global hotkey registration and live
/// session state synchronization.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell` so floating window
/// IPC, throttled state sync, and fallback mode lifecycle stay cohesive and
/// independently testable.
final class ShellQuickPromptCoordinator extends ChangeNotifier {
  ShellQuickPromptCoordinator({
    required this._autoDetectOnInit,
    required this._sessionManagerProvider,
    required this._settingsServiceProvider,
    required this._agentRegistryProvider,
    required this._brightnessProvider,
    required this._localeCodeProvider,
    required this._onSubmitPrompt,
    required this._onExpandToMain,
    required this._onResolvePermissionDecision,
    required this._onDismissPalette,
    required this._onRestoreMainFocus,
    GlobalHotkeyBackend? globalHotkeyBackend,
  }) {
    _floatingAgentId = _settingsServiceProvider().settings.defaultAgentId;
    _hostBridge = QuickPromptHostBridge(
      onSubmit: (req) => unawaited(_handleFloatingSubmit(req)),
      onExpandToMain: expandToMain,
      onDismissed: _handleFloatingDismissed,
      onSelectTarget: _handleFloatingSelectTarget,
      onSelectAgent: _handleFloatingSelectAgent,
      onRespondPermission: _handleQuickPromptPermissionDecision,
    );
    _processHost = QuickPromptProcessHost(
      getMainWindowHandle: _hostBridge.getMainWindowHandle,
      onSubmit: (req) => unawaited(_handleFloatingSubmit(req)),
      onExpandToMain: expandToMain,
      onDismissed: _handleFloatingDismissed,
      onSelectTarget: _handleFloatingSelectTarget,
      onSelectAgent: _handleFloatingSelectAgent,
      onRespondPermission: _handleQuickPromptPermissionDecision,
    );
    _hotkey = QuickPromptHotkeyController(
      onTriggered: toggleQuickPromptMode,
      backend: globalHotkeyBackend,
    );
  }

  /// Throttle window for pushing streaming session deltas to the floating
  /// Quick-Prompt child process / panel (~30 fps cap).
  static const Duration floatingSyncInterval = Duration(milliseconds: 32);

  final bool _autoDetectOnInit;
  final SessionManager Function() _sessionManagerProvider;
  final SettingsService Function() _settingsServiceProvider;
  final AgentRegistry Function() _agentRegistryProvider;
  final Brightness Function() _brightnessProvider;
  final String Function() _localeCodeProvider;
  final Future<SessionController?> Function({
    required String text,
    required List<ComposerAttachment> attachments,
    required String? targetSessionId,
    required String agentId,
  })
  _onSubmitPrompt;
  final void Function(String? sessionId) _onExpandToMain;
  final void Function({
    required String sessionId,
    required String decision,
    String? optionId,
  })
  _onResolvePermissionDecision;
  final VoidCallback _onDismissPalette;
  final VoidCallback _onRestoreMainFocus;

  late final QuickPromptHostBridge _hostBridge;
  late final QuickPromptProcessHost _processHost;
  late final QuickPromptHotkeyController _hotkey;

  bool _disposed = false;
  bool _nativeSupported = false;
  bool _floatingVisible = false;
  String? _floatingTargetSessionId;
  late String _floatingAgentId;
  SessionController? _floatingTrackedSession;
  Timer? _floatingSyncTimer;

  // Fallback single-window Quick-Prompt mode state.
  bool _fallbackMode = false;
  String? _fallbackInitialSessionId;
  List<String> _fallbackInitialAttachments = const <String>[];
  double _fallbackInitialHeight = QuickPromptWindow.compactHeight;
  QuickPromptWindowSnapshot? _fallbackWindowSnapshot;

  bool get isFallbackMode => _fallbackMode;
  String? get fallbackInitialSessionId => _fallbackInitialSessionId;
  List<String> get fallbackInitialAttachments => _fallbackInitialAttachments;
  double get fallbackInitialHeight => _fallbackInitialHeight;
  bool get isFloatingVisible => _floatingVisible;

  bool get _usesChildProcess => _autoDetectOnInit && _processHost.isSupported;

  bool get hasDedicatedFloatingHost => _usesChildProcess || _nativeSupported;

  QuickPromptHotkeyHealth get hotkeyHealth => switch (_hotkey.status.value) {
    QuickPromptHotkeyState.active => QuickPromptHotkeyHealth.active,
    QuickPromptHotkeyState.disabled => QuickPromptHotkeyHealth.disabled,
    QuickPromptHotkeyState.unsupported => QuickPromptHotkeyHealth.unsupported,
    QuickPromptHotkeyState.conflict => QuickPromptHotkeyHealth.conflict,
  };

  /// Lazily checks native floating panel support without prewarming any engine.
  Future<void> initNativeHost() async {
    if (_usesChildProcess) {
      _nativeSupported = false;
      return;
    }
    final supported = await _hostBridge.isSupported();
    if (_disposed) return;
    _nativeSupported = supported;
  }

  /// Syncs the global Quick-Prompt OS shortcut from current settings.
  void syncGlobalHotkey() {
    final s = _settingsServiceProvider().settings;
    _hotkey.sync(
      enabled: s.quickPromptEnabled,
      accelerator: s.quickPromptHotkey.toNativeAccelerator(),
    );
  }

  SessionController? _findSessionById(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final s in _sessionManagerProvider().sessions) {
      if (s.state.id == id) return s;
    }
    return null;
  }

  void _attachFloatingSession(SessionController? controller) {
    if (identical(_floatingTrackedSession, controller)) return;
    _floatingTrackedSession?.removeListener(scheduleFloatingSync);
    _floatingTrackedSession = controller;
    if (controller != null) {
      controller.ensureEntriesLoaded();
      controller.addListener(scheduleFloatingSync);
    }
  }

  void _detachFloatingSession() {
    _floatingTrackedSession?.removeListener(scheduleFloatingSync);
    _floatingTrackedSession = null;
  }

  QuickPromptStatePayload _buildFloatingState() {
    final settings = _settingsServiceProvider().settings;
    final sessionManager = _sessionManagerProvider();
    final target = _findSessionById(_floatingTargetSessionId);
    final state = target?.state;
    final turnView = state != null ? extractQuickPromptTurnView(state) : null;

    final brightness = _brightnessProvider();
    final localeCode = switch (settings.localePreference) {
      LocalePreference.en => 'en',
      LocalePreference.zhHans => 'zh',
      LocalePreference.system => _localeCodeProvider(),
    };

    QuickPromptPermissionDto? pendingPermissionDto;
    final pendingPerm = state?.pendingPermission;
    if (target != null && pendingPerm != null) {
      final req = pendingPerm.request;
      final allow = req.primaryAllowOption;
      final allowAlways = req.primaryAllowAlwaysOption;
      final reject = req.primaryRejectOption;
      pendingPermissionDto = QuickPromptPermissionDto(
        sessionId: target.state.id,
        toolTitle: (req.title ?? req.toolName ?? '').trim(),
        commandPreview: req.commandPreview,
        allowOptionId: allow?.optionId,
        allowLabel: allow?.name,
        allowAlwaysOptionId: allowAlways?.optionId,
        allowAlwaysLabel: allowAlways?.name,
        rejectOptionId: reject?.optionId,
        rejectLabel: reject?.name,
      );
    }

    return QuickPromptStatePayload(
      isDark: brightness == Brightness.dark,
      accentId: settings.accentColorId,
      localeCode: localeCode,
      fileIconThemeId: settings.fileIconThemeId,
      glowEnabled: settings.glowEffectsEnabled,
      targetSessionId: target?.state.id,
      selectedAgentId: target?.profile.id ?? _floatingAgentId,
      sessions: sessionManager.sessions
          .take(12)
          .map(
            (s) => QuickPromptSessionItem(
              id: s.state.id,
              title: s.state.displayTitle,
              agentId: s.profile.id,
              workspacePath: s.state.workspacePath,
              isBusy: s.state.isBusy,
            ),
          )
          .toList(growable: false),
      agents: _agentRegistryProvider().adapters
          .map((a) => QuickPromptAgentItem(id: a.id, name: a.name))
          .toList(growable: false),
      latestAssistantMarkdown: turnView?.latestAssistantMarkdown,
      isBusy: state?.isBusy ?? false,
      liveState: turnView?.liveState,
      liveStatus: turnView?.liveStatus,
      liveSteps: turnView?.liveSteps ?? const <QuickPromptActivityStep>[],
      hasPendingPermission: pendingPerm != null,
      hasPendingQuestion: state?.pendingQuestion != null,
      pendingPermission: pendingPermissionDto,
      errorMessage: state?.error?.message,
    );
  }

  /// Pushes the latest Quick-Prompt state payload immediately to the floating
  /// host if active.
  void pushFloatingStateNow() {
    if (_disposed) return;
    final payload = _buildFloatingState();
    if (_usesChildProcess) {
      unawaited(_processHost.pushState(payload));
    } else if (_nativeSupported) {
      unawaited(_hostBridge.pushState(payload));
    }
  }

  /// Schedules a throttled state sync to the floating Quick-Prompt host.
  void scheduleFloatingSync() {
    if (_disposed || !hasDedicatedFloatingHost || !_floatingVisible) {
      return;
    }
    if (_floatingSyncTimer?.isActive ?? false) return;
    _floatingSyncTimer = Timer(floatingSyncInterval, () {
      _floatingSyncTimer = null;
      if (_disposed || !_floatingVisible) return;
      pushFloatingStateNow();
    });
  }

  /// Toggles the floating Quick-Prompt window (or fallback in-window mode).
  void toggleQuickPromptMode() {
    if (_disposed) return;
    if (hasDedicatedFloatingHost) {
      unawaited(_toggleFloating());
      return;
    }
    if (_fallbackMode) {
      exitFallbackMode(expandToMain: false);
      return;
    }
    enterFallbackMode();
  }

  Future<void> _toggleFloating() async {
    if (_disposed) return;
    if (_floatingVisible) {
      _floatingVisible = false;
      _floatingSyncTimer?.cancel();
      _detachFloatingSession();
      if (_usesChildProcess) {
        await _processHost.hide();
      } else {
        await _hostBridge.hide();
      }
      return;
    }

    final settings = _settingsServiceProvider().settings;
    final sessionManager = _sessionManagerProvider();
    final initialTarget =
        settings.quickPromptTargetMode == QuickPromptTargetMode.newGeneral
        ? null
        : (sessionManager.activeSessionId ??
              sessionManager.sessions.firstOrNull?.state.id);
    _floatingTargetSessionId = initialTarget;
    _floatingAgentId = settings.defaultAgentId;
    _attachFloatingSession(_findSessionById(initialTarget));
    final payload = _buildFloatingState();
    _floatingVisible = true;
    final shown = _usesChildProcess
        ? await _processHost.show(
            state: payload,
            height: payload.preferredHeight,
          )
        : await _hostBridge.show(
            state: payload,
            height: payload.preferredHeight,
          );
    if (!shown && !_disposed) {
      _floatingVisible = false;
      _detachFloatingSession();
      enterFallbackMode();
    }
  }

  /// Opens Quick-Prompt targeting [sessionId] (e.g. from the 3D Desktop Pet),
  /// optionally anchored to [anchorRect] and pre-loaded with dropped files.
  Future<void> openForSession(
    String? sessionId, {
    List<int>? anchorRect,
    List<String>? initialAttachmentPaths,
  }) async {
    if (_disposed) return;
    final sessionManager = _sessionManagerProvider();
    final targetId = (sessionId != null && sessionId.isNotEmpty)
        ? sessionId
        : (sessionManager.activeSessionId ??
              sessionManager.sessions.firstOrNull?.state.id);
    final hasAttachments =
        initialAttachmentPaths != null && initialAttachmentPaths.isNotEmpty;
    if (!hasDedicatedFloatingHost) {
      enterFallbackMode(
        initialTargetOverride: targetId,
        initialAttachmentPaths: initialAttachmentPaths,
      );
      return;
    }
    _floatingTargetSessionId = targetId;
    _floatingAgentId = _settingsServiceProvider().settings.defaultAgentId;
    _attachFloatingSession(_findSessionById(targetId));
    final payload = _buildFloatingState();
    final desiredHeight = (!payload.hasResponsePane && hasAttachments)
        ? QuickPromptStatePayload.compactWithAttachmentsHeight
        : payload.preferredHeight;
    _floatingVisible = true;
    final shown = _usesChildProcess
        ? await _processHost.show(
            state: payload,
            height: desiredHeight,
            anchorRect: anchorRect,
            initialPaths: initialAttachmentPaths,
          )
        : await _hostBridge.show(
            state: payload,
            height: desiredHeight,
            anchorRect: anchorRect,
            initialPaths: initialAttachmentPaths,
          );
    if (!shown && !_disposed) {
      _floatingVisible = false;
      _detachFloatingSession();
      enterFallbackMode(
        initialTargetOverride: targetId,
        initialAttachmentPaths: initialAttachmentPaths,
      );
    }
  }

  Future<void> _handleFloatingSubmit(QuickPromptSubmitRequest req) async {
    if (_disposed) return;
    final attachments = <ComposerAttachment>[];
    for (final dto in req.attachments) {
      final kind = switch (dto.kind) {
        'folder' => ComposerAttachmentKind.folder,
        'image' => ComposerAttachmentKind.image,
        _ => ComposerAttachmentKind.file,
      };
      final bytes = dto.bytesBase64 != null
          ? base64Decode(dto.bytesBase64!)
          : null;
      attachments.add(
        ComposerAttachment(
          id: dto.id,
          kind: kind,
          displayName: dto.displayName,
          path: dto.path,
          relativePath: dto.relativePath,
          mimeType: dto.mimeType,
          bytes: bytes,
          byteSize: dto.byteSize ?? bytes?.length,
        ),
      );
    }

    final controller = await _onSubmitPrompt(
      text: req.text,
      attachments: attachments,
      targetSessionId: req.targetSessionId,
      agentId: req.agentId,
    );
    if (_disposed) return;
    if (controller != null) {
      _floatingTargetSessionId = controller.state.id;
      _attachFloatingSession(controller);
    }
    if (_floatingVisible) {
      pushFloatingStateNow();
    }
  }

  /// Brings the main workbench window to the front and selects [sessionId].
  void expandToMain(String? sessionId) {
    if (_disposed) return;
    _floatingVisible = false;
    _floatingSyncTimer?.cancel();
    _detachFloatingSession();
    if (_usesChildProcess) {
      unawaited(_hostBridge.focusMainWindow());
    }
    _onExpandToMain(sessionId);
  }

  void _handleFloatingDismissed() {
    _floatingVisible = false;
    _floatingSyncTimer?.cancel();
    _detachFloatingSession();
  }

  void _handleFloatingSelectTarget(String? sessionId) {
    if (_disposed) return;
    _floatingTargetSessionId = sessionId;
    _attachFloatingSession(_findSessionById(sessionId));
    if (_floatingVisible) {
      pushFloatingStateNow();
    }
  }

  void _handleFloatingSelectAgent(String agentId) {
    if (_disposed) return;
    _floatingAgentId = agentId;
    if (_floatingVisible) {
      pushFloatingStateNow();
    }
  }

  void _handleQuickPromptPermissionDecision(
    QuickPromptPermissionDecision decision,
  ) {
    if (_disposed) return;
    _onResolvePermissionDecision(
      sessionId: decision.sessionId,
      decision: decision.decision,
      optionId: decision.optionId,
    );
    if (_floatingVisible) {
      pushFloatingStateNow();
    }
  }

  /// Enters single-engine fallback Quick-Prompt mode inside the main window.
  void enterFallbackMode({
    String? initialTargetOverride,
    List<String>? initialAttachmentPaths,
  }) {
    if (_disposed) return;
    final settings = _settingsServiceProvider().settings;
    final sessionManager = _sessionManagerProvider();
    final initialTarget =
        initialTargetOverride ??
        (settings.quickPromptTargetMode == QuickPromptTargetMode.newGeneral
            ? null
            : (sessionManager.activeSessionId ??
                  sessionManager.sessions.firstOrNull?.state.id));
    final initialSession = _findSessionById(initialTarget);
    initialSession?.ensureEntriesLoaded();
    final attachments = initialAttachmentPaths ?? const <String>[];
    final baseHeight = QuickPromptWindow.preferredHeightFor(
      initialSession?.state,
    );
    final initialHeight =
        attachments.isNotEmpty &&
            baseHeight < QuickPromptStatePayload.compactWithAttachmentsHeight
        ? QuickPromptStatePayload.compactWithAttachmentsHeight
        : baseHeight;
    final snapshot = _autoDetectOnInit
        ? DesktopWindow.captureQuickPromptSnapshot()
        : null;
    _onDismissPalette();
    _fallbackWindowSnapshot = snapshot;
    _fallbackInitialSessionId = initialTarget;
    _fallbackInitialAttachments = List<String>.unmodifiable(attachments);
    _fallbackInitialHeight = initialHeight;
    _fallbackMode = true;
    notifyListeners();
    if (_autoDetectOnInit) {
      DesktopWindow.enterQuickPromptMode(
        snapshot: snapshot,
        height: initialHeight,
      );
    }
  }

  /// Exits single-engine fallback Quick-Prompt mode.
  void exitFallbackMode({required bool expandToMain, String? selectSessionId}) {
    if (_disposed || !_fallbackMode) return;
    final snapshot = _fallbackWindowSnapshot;
    if (expandToMain && selectSessionId != null) {
      _sessionManagerProvider().selectSession(selectSessionId);
    }
    _fallbackMode = false;
    _fallbackWindowSnapshot = null;
    _fallbackInitialAttachments = const <String>[];
    notifyListeners();
    if (_autoDetectOnInit) {
      DesktopWindow.exitQuickPromptMode(snapshot, expandToMain: expandToMain);
    }
    if (expandToMain) {
      _onRestoreMainFocus();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _floatingSyncTimer?.cancel();
    _detachFloatingSession();
    _processHost.dispose();
    _hostBridge.dispose();
    _hotkey.dispose();
    super.dispose();
  }
}

/// Extracted current-turn view for the floating Quick-Prompt window.
@immutable
final class QuickPromptTurnView {
  const QuickPromptTurnView({
    this.latestAssistantMarkdown,
    this.liveState,
    this.liveStatus,
    this.liveSteps = const <QuickPromptActivityStep>[],
  });

  final String? latestAssistantMarkdown;
  final String? liveState;
  final String? liveStatus;
  final List<QuickPromptActivityStep> liveSteps;
}

/// Derives Quick-Prompt's display snapshot from [state]:
/// - While [state.isBusy], focuses strictly on the current turn (after the
///   latest [UserPromptEntry]) so live thinking/tool progress and streaming
///   output appear immediately rather than showing stale previous-turn text.
/// - When idle, displays the latest assistant markdown response as before.
QuickPromptTurnView extractQuickPromptTurnView(SessionSnapshot state) {
  String cleanLine(String raw, {int maxChars = 110}) {
    final lines = raw
        .replaceAll('\r', '\n')
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);
    if (lines.isEmpty) return '';
    final picked = lines.last;
    if (picked.length <= maxChars) return picked;
    return '${picked.substring(0, maxChars - 1)}…';
  }

  final entries = state.activeMainlineEntries;
  var lastUserIdx = -1;
  for (var i = entries.length - 1; i >= 0; i--) {
    if (entries[i] is UserPromptEntry) {
      lastUserIdx = i;
      break;
    }
  }

  String? currentTurnMarkdown;
  final turnSteps = <QuickPromptActivityStep>[];
  QuickPromptActivityStep? lastRunningTool;
  QuickPromptActivityStep? lastRunningThought;

  for (var i = lastUserIdx + 1; i < entries.length; i++) {
    final entry = entries[i];
    if (entry is AssistantMessageEntry && entry.text.trim().isNotEmpty) {
      currentTurnMarkdown = entry.text;
    } else if (entry is ToolCallEntry) {
      final rawTitle = entry.title.trim().isNotEmpty
          ? entry.title.trim()
          : ((entry.commandPreview ?? '').trim().isNotEmpty
                ? entry.commandPreview!.trim()
                : (entry.kind ?? 'Tool'));
      final title = cleanLine(rawTitle);
      if (title.isEmpty) continue;
      final status = switch (entry.status) {
        ToolCallStatus.pending || ToolCallStatus.inProgress => 'running',
        ToolCallStatus.failed => 'failed',
        ToolCallStatus.completed => 'completed',
      };
      final step = QuickPromptActivityStep(
        kind: 'tool',
        title: title,
        status: status,
      );
      turnSteps.add(step);
      if (status == 'running') {
        lastRunningTool = step;
      }
    } else if (entry is ThoughtEntry) {
      final snippet = cleanLine(entry.text);
      if (snippet.isNotEmpty) {
        final status = entry.isCompleted ? 'completed' : 'running';
        final step = QuickPromptActivityStep(
          kind: 'thought',
          title: snippet,
          status: status,
        );
        turnSteps.add(step);
        if (!entry.isCompleted) {
          lastRunningThought = step;
        }
      }
    }
  }

  if (state.isBusy) {
    final clippedSteps = turnSteps.length > 6
        ? turnSteps.sublist(turnSteps.length - 6)
        : turnSteps;
    String liveState;
    String? liveStatus;
    if (state.pendingPermission != null) {
      liveState = 'needs_permission';
      final req = state.pendingPermission!.request;
      final t = (req.title ?? req.toolName ?? '').trim();
      liveStatus = t.isNotEmpty ? cleanLine(t) : null;
    } else if (lastRunningTool != null) {
      liveState = 'working';
      liveStatus = lastRunningTool.title;
    } else if (currentTurnMarkdown != null) {
      liveState = 'talking';
      liveStatus = null;
    } else if (lastRunningThought != null) {
      liveState = 'thinking';
      liveStatus = lastRunningThought.title;
    } else {
      liveState = 'working';
      liveStatus = clippedSteps.isNotEmpty ? clippedSteps.last.title : null;
    }
    return QuickPromptTurnView(
      latestAssistantMarkdown: currentTurnMarkdown,
      liveState: liveState,
      liveStatus: liveStatus,
      liveSteps: List<QuickPromptActivityStep>.unmodifiable(clippedSteps),
    );
  }

  var latestMarkdown = currentTurnMarkdown;
  if (latestMarkdown == null) {
    for (var i = entries.length - 1; i >= 0; i--) {
      final entry = entries[i];
      if (entry is AssistantMessageEntry && entry.text.trim().isNotEmpty) {
        latestMarkdown = entry.text;
        break;
      }
    }
  }
  return QuickPromptTurnView(latestAssistantMarkdown: latestMarkdown);
}
