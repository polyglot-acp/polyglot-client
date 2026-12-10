import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/composer_attachment.dart';
import '../../../infra/clipboard_image.dart';
import '../../../infra/quick_prompt_bridge.dart';
import '../../../infra/quick_prompt_ipc.dart';
import '../../../l10n/l10n.dart';
import '../../../services/command_registry.dart';
import '../../design/glow_layer.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../composer/composer_overlays.dart';
import '../transcript/markdown_view.dart';

/// Standalone root widget for the dedicated, frameless, transparent floating
/// Quick-Prompt OS window launched via `@pragma('vm:entry-point') quickPromptMain`.
///
/// Supports two transports:
/// - **Windows isolated child process (`ipcPort` + `ipcToken`)**: talks to the
///   main Polyglot process over authenticated loopback TCP IPC while using
///   [QuickPromptPanelWindowBridge] for purely local Win32 window controls.
/// - **macOS in-process floating `NSPanel`**: talks directly to
///   `MainFlutterWindow.swift` over [QuickPromptPanelBridge].
final class QuickPromptPanelApp extends StatefulWidget {
  const QuickPromptPanelApp({
    super.key,
    this.bridge,
    this.ipcPort,
    this.ipcToken,
    this.initialState,
    this.initialDraftText,
  });

  final QuickPromptPanelBridge? bridge;
  final int? ipcPort;
  final String? ipcToken;

  /// Optional initial snapshot used by golden/widget previews without IPC.
  final QuickPromptStatePayload? initialState;

  /// Optional prefilled composer text for preview or test harnesses.
  final String? initialDraftText;

  @override
  State<QuickPromptPanelApp> createState() => _QuickPromptPanelAppState();
}

final class _QuickPromptPanelAppState extends State<QuickPromptPanelApp> {
  QuickPromptPanelBridge? _inProcessBridge;
  bool _ownsInProcessBridge = false;

  QuickPromptIpcClient? _ipcClient;
  QuickPromptPanelWindowBridge? _windowBridge;

  final TextEditingController _inputController = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode(
    debugLabel: 'floating-quick-prompt-input',
  );
  final ScrollController _responseScrollController = ScrollController();
  final GlobalKey _targetChipKey = GlobalKey();
  final GlobalKey _agentChipKey = GlobalKey();
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

  late QuickPromptStatePayload _state;
  final List<ComposerAttachment> _attachments = <ComposerAttachment>[];
  int _attCounter = 0;
  bool _hasSubmittedSinceShown = false;
  bool _lastReportedHasDraft = false;
  double _lastReportedHeight = QuickPromptStatePayload.compactHeight;

  bool get _isChildIpcMode => _ipcClient != null;
  bool get _hasUnsentDraft =>
      _inputController.text.trim().isNotEmpty || _attachments.isNotEmpty;

  void _syncDraftStateToHost({bool force = false}) {
    if (!_isChildIpcMode) return;
    final hasDraft = _hasUnsentDraft;
    if (!force && hasDraft == _lastReportedHasDraft) return;
    _lastReportedHasDraft = hasDraft;
    _ipcClient?.sendDraftState(hasDraft: hasDraft);
  }

  @override
  void initState() {
    super.initState();
    _state = widget.initialState ?? const QuickPromptStatePayload();
    if (widget.initialDraftText != null &&
        widget.initialDraftText!.isNotEmpty) {
      _inputController.text = widget.initialDraftText!;
    }
    _lastReportedHeight = _state.preferredHeight;
    _inputController.addListener(_onInputChanged);
    HardwareKeyboard.instance.addHandler(_handlePanelGlobalKeyEvent);

    final port = widget.ipcPort;
    final token = widget.ipcToken;
    if (port != null && token != null && token.isNotEmpty) {
      _windowBridge = QuickPromptPanelWindowBridge(
        onDroppedFiles: (paths) => unawaited(_attachLocalPaths(paths)),
        onHiddenByUser: () {
          _lastReportedHasDraft = _hasUnsentDraft;
          _ipcClient?.sendDismissed(hasDraft: _lastReportedHasDraft);
        },
      );
      _ipcClient = QuickPromptIpcClient(
        port: port,
        token: token,
        onShow: ({
          required width,
          required height,
          required state,
          anchorRect,
          initialPaths,
        }) {
          if (!mounted) return;
          _hasSubmittedSinceShown = false;
          _lastReportedHeight = height;
          setState(() => _state = state);
          unawaited(
            _windowBridge?.show(
              width: width,
              height: height,
              anchorRect: anchorRect,
            ),
          );
          if (initialPaths != null && initialPaths.isNotEmpty) {
            unawaited(_attachLocalPaths(initialPaths));
          }
          _handleShown();
        },
        onHide: () {
          unawaited(_windowBridge?.hide());
          _syncDraftStateToHost(force: true);
        },
        onState: _handleRemoteState,
        onShutdown: _exitChildProcess,
        onDisconnected: _exitChildProcess,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_connectChildIpc());
      });
    } else if (widget.bridge != null) {
      _inProcessBridge = widget.bridge!;
      _ownsInProcessBridge = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_inProcessBridge?.notifyReady());
      });
    } else {
      _inProcessBridge = QuickPromptPanelBridge(
        onState: _handleRemoteState,
        onShown: _handleShown,
        onDroppedFiles: (paths) => unawaited(_attachLocalPaths(paths)),
      );
      _ownsInProcessBridge = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_inProcessBridge?.notifyReady());
      });
    }
  }

  Future<void> _connectChildIpc() async {
    final connected = await _ipcClient?.connect() ?? false;
    if (!connected) {
      _exitChildProcess();
    }
  }

  void _exitChildProcess() {
    unawaited(_windowBridge?.exitApp());
    // Fallback hard exit in case the Win32 message loop is already tearing down.
    Timer(const Duration(milliseconds: 250), () => exit(0));
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handlePanelGlobalKeyEvent);
    if (_ownsInProcessBridge) {
      _inProcessBridge?.dispose();
    }
    _windowBridge?.dispose();
    unawaited(_ipcClient?.dispose());
    _inputController
      ..removeListener(_onInputChanged)
      ..dispose();
    _inputFocusNode.dispose();
    _responseScrollController.dispose();
    super.dispose();
  }

  void _sendResize(double height) {
    if (_isChildIpcMode) {
      unawaited(_windowBridge?.resize(height: height));
    } else {
      unawaited(_inProcessBridge?.resize(height: height));
    }
  }

  Future<void> _sendSubmit(QuickPromptSubmitRequest req) async {
    if (_isChildIpcMode) {
      _ipcClient?.sendSubmit(req);
    } else {
      await _inProcessBridge?.submit(req);
    }
  }

  void _sendDismiss() {
    if (_isChildIpcMode) {
      unawaited(_windowBridge?.hide());
      _lastReportedHasDraft = _hasUnsentDraft;
      _ipcClient?.sendDismissed(hasDraft: _lastReportedHasDraft);
    } else {
      unawaited(_inProcessBridge?.dismiss());
    }
  }

  void _sendExpandToMain(String? sessionId) {
    if (_isChildIpcMode) {
      unawaited(_windowBridge?.focusMainWindow());
      _ipcClient?.sendExpandToMain(sessionId);
    } else {
      unawaited(_inProcessBridge?.expandToMain(sessionId));
    }
  }

  void _sendStartDrag() {
    if (_isChildIpcMode) {
      unawaited(_windowBridge?.startDrag());
    } else {
      unawaited(_inProcessBridge?.startDrag());
    }
  }

  Future<void> _sendSelectTarget(String? sessionId) async {
    if (_isChildIpcMode) {
      _ipcClient?.sendSelectTarget(sessionId);
    } else {
      await _inProcessBridge?.selectTarget(sessionId);
    }
  }

  Future<void> _sendSelectAgent(String agentId) async {
    if (_isChildIpcMode) {
      _ipcClient?.sendSelectAgent(agentId);
    } else {
      await _inProcessBridge?.selectAgent(agentId);
    }
  }

  Future<void> _sendRespondPermission(
    QuickPromptPermissionDecision decision,
  ) async {
    if (_isChildIpcMode) {
      _ipcClient?.sendRespondPermission(decision);
    } else {
      await _inProcessBridge?.respondPermission(decision);
    }
  }

  void _onInputChanged() {
    _syncDraftStateToHost();
    if (mounted) setState(() {});
  }

  void _handleRemoteState(QuickPromptStatePayload next) {
    if (!mounted) return;
    final wasBusy = _state.isBusy;
    setState(() {
      _state = next;
    });
    _syncPreferredWindowHeight(next);
    if (next.isBusy || (wasBusy && !next.isBusy)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _responseScrollController.hasClients) {
          _responseScrollController.jumpTo(
            _responseScrollController.position.maxScrollExtent,
          );
        }
      });
    }
  }

  void _handleShown() {
    if (!mounted) return;
    _hasSubmittedSinceShown = false;
    _lastReportedHeight = _state.preferredHeight;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _inputFocusNode.requestFocus();
      }
    });
  }

  void _syncPreferredWindowHeight(QuickPromptStatePayload payload) {
    final desired =
        (_hasSubmittedSinceShown || payload.hasResponsePane)
        ? QuickPromptStatePayload.expandedHeight
        : (_attachments.isNotEmpty
              ? QuickPromptStatePayload.compactWithAttachmentsHeight
              : QuickPromptStatePayload.compactHeight);
    if ((desired - _lastReportedHeight).abs() < 10) return;
    _lastReportedHeight = desired;
    // Native runner handles resize asynchronously via PostMessage / main.async.
    _sendResize(desired);
  }

  Future<void> _attachLocalPaths(List<String> paths) async {
    final added = await ComposerAttachment.fromLocalPaths(
      paths,
      nextId: () => 'fqp-att-${++_attCounter}',
      workspacePath: _state.targetSession?.workspacePath,
    );
    if (!mounted || added.isEmpty) return;
    setState(() {
      for (final att in added) {
        final dup =
            att.path != null &&
            _attachments.any(
              (existing) =>
                  existing.path != null &&
                  existing.path == att.path &&
                  existing.kind == att.kind,
            );
        if (!dup) _attachments.add(att);
      }
    });
    _syncDraftStateToHost();
    _syncPreferredWindowHeight(_state);
  }

  Future<void> _pasteClipboardAttachments() async {
    final payload = await ClipboardImageReader.readNonTextAttachments();
    if (!mounted || payload == null || payload.isEmpty) return;
    final added = await ComposerAttachment.fromClipboardPayload(
      payload,
      nextId: () => 'fqp-att-${++_attCounter}',
      workspacePath: _state.targetSession?.workspacePath,
    );
    if (!mounted || added.isEmpty) return;
    setState(() => _attachments.addAll(added));
    _syncDraftStateToHost();
    _syncPreferredWindowHeight(_state);
  }

  Future<void> _submit() async {
    if (_state.isBusy) return;
    final text = _inputController.text.trim();
    if (text.isEmpty && _attachments.isEmpty) return;

    final dtoAttachments = _attachments
        .map(
          (a) => QuickPromptAttachmentDto(
            id: a.id,
            kind: a.kind.name,
            displayName: a.displayName,
            path: a.path,
            relativePath: a.relativePath,
            mimeType: a.mimeType,
            bytesBase64: a.bytes != null ? base64Encode(a.bytes!) : null,
            byteSize: a.byteSize,
          ),
        )
        .toList(growable: false);

    _inputController.clear();
    setState(() {
      _attachments.clear();
      _hasSubmittedSinceShown = true;
    });
    _syncDraftStateToHost();
    _syncPreferredWindowHeight(_state);

    await _sendSubmit(
      QuickPromptSubmitRequest(
        text: text,
        agentId: _state.selectedAgentId,
        targetSessionId: _state.targetSessionId,
        attachments: dtoAttachments,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocusNode.requestFocus();
    });
  }

  bool _handlePanelGlobalKeyEvent(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    if (event.logicalKey != LogicalKeyboardKey.escape) return false;
    // CJK IME safety: never dismiss while composing Pinyin/Kanji.
    final composing = _inputController.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return false;
    }
    // If a dropdown menu route is open, let Esc close the menu first.
    final nav = _navigatorKey.currentState;
    if (nav != null && nav.canPop()) {
      nav.pop();
      return true;
    }
    _sendDismiss();
    return true;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    // CJK IME safety: never dismiss or submit while composing Pinyin/Kanji.
    final composing = _inputController.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _sendDismiss();
      return KeyEventResult.handled;
    }

    final primaryDown = Platform.isMacOS
        ? HardwareKeyboard.instance.isMetaPressed
        : HardwareKeyboard.instance.isControlPressed;
    final shiftDown = HardwareKeyboard.instance.isShiftPressed;
    final altDown = HardwareKeyboard.instance.isAltPressed;

    if (primaryDown &&
        !altDown &&
        !shiftDown &&
        event.logicalKey == LogicalKeyboardKey.keyV) {
      if (ClipboardImageReader.hasNonTextAttachmentSync()) {
        unawaited(_pasteClipboardAttachments());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (isEnter && primaryDown && !altDown) {
      _sendExpandToMain(_state.targetSessionId);
      return KeyEventResult.handled;
    }
    if (isEnter && !shiftDown && !primaryDown && !altDown) {
      unawaited(_submit());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final brightness = _state.isDark ? Brightness.dark : Brightness.light;
    final baseTheme = buildPolyglotTheme(
      brightness: brightness,
      accentId: _state.accentId,
    );
    final transparentTheme = baseTheme.copyWith(
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: Colors.transparent,
    );
    final locale = _state.localeCode.toLowerCase().startsWith('zh')
        ? const Locale('zh')
        : const Locale('en');

    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'Polyglot Quick-Prompt',
      debugShowCheckedModeBanner: false,
      themeAnimationDuration: Duration.zero,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: transparentTheme,
      home: PolyglotWindowScope(
        isWindowFocused: true,
        glowEnabled: _state.glowEnabled,
        fileIconThemeId: _state.fileIconThemeId,
        accentId: _state.accentId,
        child: Builder(builder: _buildSurface),
      ),
    );
  }

  Widget _buildSurface(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final showResponsePane =
        _hasSubmittedSinceShown || _state.hasResponsePane;
    final canSend =
        !_state.isBusy &&
        (_inputController.text.trim().isNotEmpty || _attachments.isNotEmpty);

    // Match Windows 11 DWM rounded corner radius and macOS floating NSPanel.
    final radius = BorderRadius.circular(Platform.isWindows ? 10 : 12);
    final surfaceColor = colors.bgCanvas.withValues(
      alpha: _state.isDark ? 0.96 : 0.98,
    );
    final dividerColor = colors.borderSubtle.withValues(alpha: 0.48);

    Widget buildComposerField({required bool expanded}) => Focus(
      onKeyEvent: _handleKeyEvent,
      child: TextField(
        controller: _inputController,
        focusNode: _inputFocusNode,
        minLines: 1,
        maxLines: expanded ? 3 : 4,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        style: PolyglotTypography.body(
          colors.textPrimary,
          size: expanded ? 13.5 : 14.5,
        ).copyWith(height: 1.45),
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: l10n.quickPromptPlaceholder,
          hintStyle: PolyglotTypography.body(
            colors.textMuted,
            size: expanded ? 13.5 : 14.5,
          ).copyWith(height: 1.45),
        ),
      ),
    );

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ClipRRect(
        borderRadius: radius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: surfaceColor,
            borderRadius: radius,
            border: Border.all(
              color: colors.borderStrong.withValues(
                alpha: _state.isDark ? 0.82 : 0.92,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeaderBar(context, colors, l10n),
              Divider(height: 1, thickness: 1, color: dividerColor),
              if (showResponsePane) ...[
                Expanded(child: _buildResponseViewport(colors, l10n)),
                Divider(height: 1, thickness: 1, color: dividerColor),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_attachments.isNotEmpty) ...[
                        ComposerAttachmentStrip(
                          attachments: _attachments,
                          onRemove: (id) {
                            setState(
                              () => _attachments.removeWhere((a) => a.id == id),
                            );
                            _syncDraftStateToHost();
                            _syncPreferredWindowHeight(_state);
                          },
                        ),
                        const SizedBox(height: 6),
                      ],
                      buildComposerField(expanded: true),
                    ],
                  ),
                ),
              ] else
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_attachments.isNotEmpty) ...[
                          ComposerAttachmentStrip(
                            attachments: _attachments,
                            onRemove: (id) {
                              setState(
                                () => _attachments.removeWhere(
                                  (a) => a.id == id,
                                ),
                              );
                              _syncDraftStateToHost();
                              _syncPreferredWindowHeight(_state);
                            },
                          ),
                          const SizedBox(height: 8),
                        ],
                        Expanded(child: buildComposerField(expanded: false)),
                      ],
                    ),
                  ),
                ),
              Divider(height: 1, thickness: 1, color: dividerColor),
              _buildFooterBar(colors, l10n, canSend: canSend),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFooterBar(
    PolyglotColors colors,
    AppLocalizations l10n, {
    required bool canSend,
  }) {
    final hint = l10n.quickPromptFooterHint(
      DefaultShortcuts.expandQuickPrompt.platformLabel,
    );
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: colors.bgElevated.withValues(alpha: _state.isDark ? 0.72 : 0.85),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: _QuickPromptFooterHints(hintText: hint)),
          const SizedBox(width: 10),
          _FloatingSendButton(
            enabled: canSend,
            isBusy: _state.isBusy,
            label: _state.isBusy ? l10n.quickPromptWorking : l10n.commonSend,
            onTap: _submit,
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderBar(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n,
  ) {
    final target = _state.targetSession;
    final targetLabel = target != null
        ? (target.title.isNotEmpty ? target.title : l10n.quickPromptTargetRecent)
        : l10n.quickPromptTargetNewGeneral;
    final activeAgentId = target?.agentId ?? _state.selectedAgentId;
    final activeAgent = _state.agents.firstWhere(
      (a) => a.id == activeAgentId,
      orElse: () => QuickPromptAgentItem(id: activeAgentId, name: activeAgentId),
    );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => _sendStartDrag(),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        color: colors.bgElevated.withValues(alpha: _state.isDark ? 0.82 : 0.92),
        child: Row(
          children: [
            Tooltip(
              message: l10n.quickPromptTitle,
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: colors.bgAccentSubtle,
                  borderRadius: BorderRadius.circular(6),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.bolt_rounded,
                  size: 13.5,
                  color: colors.accentPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: _TargetSelectorChip(
                      key: _targetChipKey,
                      label: targetLabel,
                      isActiveSession: target != null,
                      onTap: () => _showTargetMenu(context, l10n),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _AgentBadgeChip(
                    key: _agentChipKey,
                    agentId: activeAgent.id,
                    name: activeAgent.name,
                    interactive: target == null && _state.agents.length > 1,
                    onTap: target == null && _state.agents.length > 1
                        ? () => _showAgentMenu(context)
                        : null,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message:
                  '${l10n.quickPromptExpandMain} (${DefaultShortcuts.expandQuickPrompt.platformLabel})',
              child: _HeaderIconButton(
                icon: Icons.open_in_full_rounded,
                onTap: () => _sendExpandToMain(_state.targetSessionId),
              ),
            ),
            const SizedBox(width: 3),
            Tooltip(
              message: l10n.quickPromptDismissTooltip,
              child: _HeaderIconButton(
                icon: PolyglotIcons.close,
                onTap: _sendDismiss,
              ),
            ),
          ],
        ),
      ),
    );
  }

  RelativeRect _menuPositionForKey(
    BuildContext context,
    GlobalKey key, {
    required RelativeRect fallback,
  }) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return fallback;
    final topLeft = box.localToGlobal(
      Offset(0, box.size.height + 4),
      ancestor: overlay,
    );
    return RelativeRect.fromLTRB(
      topLeft.dx,
      topLeft.dy,
      overlay.size.width - topLeft.dx - box.size.width,
      overlay.size.height - topLeft.dy,
    );
  }

  Future<void> _showTargetMenu(
    BuildContext context,
    AppLocalizations l10n,
  ) async {
    final colors = context.colors;
    const newGeneralSentinel = '__new_general__';
    final selected = await showMenu<String>(
      context: context,
      color: colors.bgElevated,
      position: _menuPositionForKey(
        context,
        _targetChipKey,
        fallback: const RelativeRect.fromLTRB(42, 42, 200, 0),
      ),
      items: <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: newGeneralSentinel,
          height: 32,
          child: Row(
            children: [
              Icon(
                PolyglotIcons.newSession,
                size: 14,
                color: _state.targetSessionId == null
                    ? colors.accentPrimary
                    : colors.textMuted,
              ),
              const SizedBox(width: 8),
              Text(
                l10n.quickPromptTargetNewGeneral,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12,
                ),
              ),
            ],
          ),
        ),
        if (_state.sessions.isNotEmpty) const PopupMenuDivider(height: 8),
        for (final session in _state.sessions.take(8))
          PopupMenuItem<String>(
            value: session.id,
            height: 32,
            child: Row(
              children: [
                ProviderIcon.forAgentId(
                  session.agentId,
                  size: 13,
                  branded: true,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    session.title.isNotEmpty
                        ? session.title
                        : l10n.quickPromptTargetRecent,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      session.id == _state.targetSessionId
                          ? colors.accentPrimary
                          : colors.textPrimary,
                      size: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (!mounted || selected == null) return;
    final nextId = selected == newGeneralSentinel ? null : selected;
    setState(() {
      _hasSubmittedSinceShown = false;
    });
    await _sendSelectTarget(nextId);
  }

  Future<void> _showAgentMenu(BuildContext context) async {
    final colors = context.colors;
    final picked = await showMenu<String>(
      context: context,
      color: colors.bgElevated,
      position: _menuPositionForKey(
        context,
        _agentChipKey,
        fallback: const RelativeRect.fromLTRB(200, 42, 40, 0),
      ),
      items: [
        for (final agent in _state.agents)
          PopupMenuItem<String>(
            value: agent.id,
            height: 32,
            child: Row(
              children: [
                ProviderIcon.forAgentId(agent.id, size: 13, branded: true),
                const SizedBox(width: 8),
                Text(
                  agent.name,
                  style: PolyglotTypography.uiLabel(
                    agent.id == _state.selectedAgentId
                        ? colors.accentPrimary
                        : colors.textPrimary,
                    size: 12,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (!mounted || picked == null) return;
    await _sendSelectAgent(picked);
  }

  Widget _buildResponseViewport(PolyglotColors colors, AppLocalizations l10n) {
    final markdown = _state.latestAssistantMarkdown?.trim() ?? '';
    return SingleChildScrollView(
      controller: _responseScrollController,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_state.hasPendingPermission && _state.pendingPermission != null) ...[
            _FloatingPermissionCard(
              permission: _state.pendingPermission!,
              onDecision: (decision) => unawaited(_sendRespondPermission(decision)),
              onOpenMain: () => _sendExpandToMain(_state.targetSessionId),
            ),
          ] else if (_state.hasPendingPermission || _state.hasPendingQuestion) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: colors.bgAccentSubtle,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colors.accentPrimary.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    PolyglotIcons.shield,
                    size: 15,
                    color: colors.accentPrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _state.hasPendingPermission
                          ? l10n.quickPromptApprovalNotice
                          : l10n.quickPromptQuestionNotice,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  PolyglotChip(
                    backgroundColor: colors.accentPrimary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    onTap: () => _sendExpandToMain(_state.targetSessionId),
                    child: Text(
                      l10n.quickPromptExpandMain,
                      style: PolyglotTypography.uiLabel(
                        colors.accentOnPrimary,
                        size: 11.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_state.errorMessage != null &&
              _state.errorMessage!.trim().isNotEmpty) ...[
            Text(
              _state.errorMessage!,
              style: PolyglotTypography.body(colors.statusDanger, size: 12.5),
            ),
          ] else ...[
            if (_state.isBusy) ...[
              _LiveTurnStatusPanel(
                liveState: _state.liveState,
                liveStatus: _state.liveStatus,
                steps: _state.liveSteps,
                l10n: l10n,
              ),
              if (markdown.isNotEmpty) const SizedBox(height: 10),
            ],
            if (markdown.isNotEmpty)
              PolyglotMarkdownView(
                data: markdown,
                isStreaming: _state.isBusy,
              ),
          ],
        ],
      ),
    );
  }
}

final class _LiveTurnStatusPanel extends StatelessWidget {
  const _LiveTurnStatusPanel({
    required this.liveState,
    required this.liveStatus,
    required this.steps,
    required this.l10n,
  });

  final String? liveState;
  final String? liveStatus;
  final List<QuickPromptActivityStep> steps;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final headerLabel = switch (liveState) {
      'thinking' => l10n.quickPromptThinking,
      _ => l10n.quickPromptWorking,
    };
    final summary = liveStatus?.trim() ?? '';

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: colors.bgElevated.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: colors.borderSubtle.withValues(alpha: 0.75),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: colors.accentPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                headerLabel,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12,
                  weight: FontWeight.w600,
                ),
              ),
              if (summary.isNotEmpty && steps.isEmpty) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      colors.textSecondary,
                      size: 11.5,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (steps.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final step in steps)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: Center(
                        child: step.isRunning
                            ? SizedBox(
                                width: 10,
                                height: 10,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.5,
                                  color: colors.accentPrimary,
                                ),
                              )
                            : Icon(
                                step.isFailed
                                    ? Icons.error_outline_rounded
                                    : Icons.check_circle_outline_rounded,
                                size: 13,
                                color: step.isFailed
                                    ? colors.statusDanger
                                    : colors.statusOk,
                              ),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        step.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: step.kind == 'tool'
                            ? PolyglotTypography.mono(
                                step.isRunning
                                    ? colors.textPrimary
                                    : colors.textSecondary,
                                size: 11.5,
                              )
                            : PolyglotTypography.body(
                                step.isRunning
                                    ? colors.textPrimary
                                    : colors.textSecondary,
                                size: 12,
                              ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

final class _FloatingPermissionCard extends StatelessWidget {
  const _FloatingPermissionCard({
    required this.permission,
    required this.onDecision,
    required this.onOpenMain,
  });

  final QuickPromptPermissionDto permission;
  final ValueChanged<QuickPromptPermissionDecision> onDecision;
  final VoidCallback onOpenMain;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final title = permission.toolTitle.isNotEmpty
        ? permission.toolTitle
        : l10n.quickPromptApprovalNotice;
    final cmd = permission.commandPreview?.trim() ?? '';

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: colors.accentPrimary.withValues(alpha: 0.42)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(PolyglotIcons.shield, size: 15, color: colors.accentPrimary),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (cmd.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: colors.bgCanvas.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: colors.borderSubtle.withValues(alpha: 0.65),
                ),
              ),
              child: Text(
                cmd,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.mono(colors.textSecondary, size: 11),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (permission.allowOptionId != null &&
                  permission.allowOptionId!.isNotEmpty)
                PolyglotChip(
                  backgroundColor: colors.accentPrimary,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  onTap: () => onDecision(
                    QuickPromptPermissionDecision(
                      sessionId: permission.sessionId,
                      decision: 'allow',
                      optionId: permission.allowOptionId,
                    ),
                  ),
                  child: Text(
                    (permission.allowLabel != null &&
                            permission.allowLabel!.isNotEmpty)
                        ? permission.allowLabel!
                        : l10n.permissionAllowOnce,
                    style: PolyglotTypography.uiLabel(
                      colors.accentOnPrimary,
                      size: 11.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              if (permission.allowAlwaysOptionId != null &&
                  permission.allowAlwaysOptionId!.isNotEmpty)
                PolyglotChip(
                  backgroundColor: colors.bgElevated,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  onTap: () => onDecision(
                    QuickPromptPermissionDecision(
                      sessionId: permission.sessionId,
                      decision: 'allow_always',
                      optionId: permission.allowAlwaysOptionId,
                    ),
                  ),
                  child: Text(
                    (permission.allowAlwaysLabel != null &&
                            permission.allowAlwaysLabel!.isNotEmpty)
                        ? permission.allowAlwaysLabel!
                        : l10n.permissionAllowAlways,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 11.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
              PolyglotChip(
                backgroundColor: colors.statusDanger.withValues(alpha: 0.14),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                onTap: () => onDecision(
                  QuickPromptPermissionDecision(
                    sessionId: permission.sessionId,
                    decision: 'reject',
                    optionId: permission.rejectOptionId,
                  ),
                ),
                child: Text(
                  (permission.rejectLabel != null &&
                          permission.rejectLabel!.isNotEmpty)
                      ? permission.rejectLabel!
                      : l10n.permissionDeny,
                  style: PolyglotTypography.uiLabel(
                    colors.statusDanger,
                    size: 11.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              PolyglotChip(
                backgroundColor: colors.bgSubtle,
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 5,
                ),
                onTap: onOpenMain,
                child: Text(
                  l10n.quickPromptExpandMain,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

final class _TargetSelectorChip extends StatefulWidget {
  const _TargetSelectorChip({
    super.key,
    required this.label,
    required this.isActiveSession,
    required this.onTap,
  });

  final String label;
  final bool isActiveSession;
  final VoidCallback onTap;

  @override
  State<_TargetSelectorChip> createState() => _TargetSelectorChipState();
}

final class _TargetSelectorChipState extends State<_TargetSelectorChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 8.5),
          decoration: BoxDecoration(
            color: _hovered ? colors.bgHover : colors.bgCanvas,
            borderRadius: BorderRadius.circular(6.5),
            border: Border.all(
              color: _hovered
                  ? colors.borderStrong
                  : colors.borderSubtle.withValues(alpha: 0.78),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: widget.isActiveSession
                      ? colors.statusOk
                      : colors.accentPrimary,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    _hovered ? colors.textPrimary : colors.textSecondary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                PolyglotIcons.chevronDown,
                size: 12.5,
                color: colors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _AgentBadgeChip extends StatefulWidget {
  const _AgentBadgeChip({
    super.key,
    required this.agentId,
    required this.name,
    required this.interactive,
    this.onTap,
  });

  final String agentId;
  final String name;
  final bool interactive;
  final VoidCallback? onTap;

  @override
  State<_AgentBadgeChip> createState() => _AgentBadgeChipState();
}

final class _AgentBadgeChipState extends State<_AgentBadgeChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: widget.interactive
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) {
        if (widget.interactive) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: _hovered ? colors.bgHover : colors.bgCanvas,
            borderRadius: BorderRadius.circular(6.5),
            border: Border.all(
              color: _hovered
                  ? colors.borderStrong
                  : colors.borderSubtle.withValues(alpha: 0.78),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ProviderIcon.forAgentId(
                widget.agentId,
                size: 12.5,
                branded: true,
              ),
              const SizedBox(width: 5.5),
              Text(
                widget.name,
                style: PolyglotTypography.uiLabel(
                  _hovered ? colors.textPrimary : colors.textSecondary,
                  size: 11.5,
                  weight: FontWeight.w500,
                ),
              ),
              if (widget.interactive) ...[
                const SizedBox(width: 3.5),
                Icon(
                  PolyglotIcons.chevronDown,
                  size: 12,
                  color: colors.textMuted,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _HeaderIconButton extends StatefulWidget {
  const _HeaderIconButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  State<_HeaderIconButton> createState() => _HeaderIconButtonState();
}

final class _HeaderIconButtonState extends State<_HeaderIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: _hovered
                ? colors.bgHover
                : colors.bgHover.withValues(alpha: 0.0),
            borderRadius: BorderRadius.circular(6),
          ),
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: 14,
            color: _hovered ? colors.textPrimary : colors.textMuted,
          ),
        ),
      ),
    );
  }
}

final class _QuickPromptFooterHints extends StatelessWidget {
  const _QuickPromptFooterHints({required this.hintText});

  final String hintText;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final parts = hintText
        .split(' · ')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const NeverScrollableScrollPhysics(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < parts.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            _buildHintPair(colors, parts[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildHintPair(PolyglotColors colors, String segment) {
    final idx = segment.indexOf(' ');
    if (idx <= 0 || idx == segment.length - 1) {
      return Text(
        segment,
        style: PolyglotTypography.uiLabel(
          colors.textMuted,
          size: 11,
          weight: FontWeight.w400,
        ),
      );
    }
    final keyCap = segment.substring(0, idx);
    final action = segment.substring(idx + 1);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
          decoration: BoxDecoration(
            color: colors.bgCanvas,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.85),
            ),
          ),
          child: Text(
            keyCap,
            style: PolyglotTypography.monoBadge(
              colors.textSecondary,
              size: 9.5,
              weight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 4.5),
        Text(
          action,
          style: PolyglotTypography.uiLabel(
            colors.textMuted,
            size: 11,
            weight: FontWeight.w400,
          ),
        ),
      ],
    );
  }
}

final class _FloatingSendButton extends StatefulWidget {
  const _FloatingSendButton({
    required this.enabled,
    required this.isBusy,
    required this.label,
    required this.onTap,
  });

  final bool enabled;
  final bool isBusy;
  final String label;
  final VoidCallback onTap;

  @override
  State<_FloatingSendButton> createState() => _FloatingSendButtonState();
}

final class _FloatingSendButtonState extends State<_FloatingSendButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: widget.enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            color: widget.enabled
                ? (_hovered
                      ? colors.accentPrimary.withValues(alpha: 0.88)
                      : colors.accentPrimary)
                : colors.bgCanvas,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: widget.enabled
                  ? colors.accentPrimary
                  : colors.borderSubtle.withValues(alpha: 0.8),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.isBusy)
                SizedBox(
                  width: 11.5,
                  height: 11.5,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: colors.accentPrimary,
                  ),
                )
              else
                Icon(
                  PolyglotIcons.send,
                  size: 13,
                  color: widget.enabled
                      ? colors.accentOnPrimary
                      : colors.textMuted,
                ),
              const SizedBox(width: 5),
              Text(
                widget.label,
                style: PolyglotTypography.uiLabel(
                  widget.enabled ? colors.accentOnPrimary : colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
