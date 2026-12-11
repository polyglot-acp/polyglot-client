import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../infra/hub_protocol.dart';
import '../../../l10n/l10n.dart';
import '../../../services/hub_relay_service.dart';
import '../../design/polyglot_theme.dart';
import '../settings/settings_primitives.dart';
import 'markdown_view.dart';

/// First-class main-workspace canvas for a session running on a remote peer
/// Node over `polyglot-server` (Hub Protocol v1).
///
/// Renders live `session.snapshot` / `session.delta` transcripts with the
/// unified [PolyglotMarkdownView], single-winner remote approval controls,
/// remote model/thought/mode configuration chips (`session.config.set`), and
/// a CJK-IME-safe prompt composer (`prompt.send` / `prompt.cancel`).
final class RemoteSessionView extends StatefulWidget {
  const RemoteSessionView({
    super.key,
    required this.hubRelayService,
    required this.nodeId,
    required this.sessionId,
  });

  final HubRelayService hubRelayService;
  final String nodeId;
  final String sessionId;

  @override
  State<RemoteSessionView> createState() => _RemoteSessionViewState();
}

final class _RemoteSessionViewState extends State<RemoteSessionView> {
  final TextEditingController _composerController = TextEditingController();
  final FocusNode _composerFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  String? _errorNotice;
  bool _updatingConfig = false;
  int _lastEntryCount = 0;

  @override
  void initState() {
    super.initState();
    widget.hubRelayService.addListener(_onRelayChanged);
  }

  @override
  void didUpdateWidget(covariant RemoteSessionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hubRelayService != widget.hubRelayService) {
      oldWidget.hubRelayService.removeListener(_onRelayChanged);
      widget.hubRelayService.addListener(_onRelayChanged);
    }
    if (oldWidget.nodeId != widget.nodeId ||
        oldWidget.sessionId != widget.sessionId) {
      _lastEntryCount = 0;
      _errorNotice = null;
    }
  }

  @override
  void dispose() {
    widget.hubRelayService.removeListener(_onRelayChanged);
    _composerController.dispose();
    _composerFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onRelayChanged() {
    if (!mounted) return;
    final mirror = widget.hubRelayService.mirrorFor(
      widget.nodeId,
      widget.sessionId,
    );
    final count = mirror?.entries.length ?? 0;
    if (count > _lastEntryCount) {
      _lastEntryCount = count;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      });
    }
  }

  bool get _isComposingIme {
    final composing = _composerController.value.composing;
    return composing.isValid && !composing.isCollapsed;
  }

  void _submitPrompt({String dispatchMode = 'normal'}) {
    final text = _composerController.text.trim();
    if (text.isEmpty) return;
    try {
      widget.hubRelayService.sendRemotePrompt(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        prompt: text,
        dispatchMode: dispatchMode,
      );
      _composerController.clear();
      if (_errorNotice != null) {
        setState(() => _errorNotice = null);
      }
    } catch (err) {
      setState(() => _errorNotice = err.toString());
    }
  }

  Future<void> _applyConfigOption(String configId, String value) async {
    if (_updatingConfig) return;
    setState(() {
      _updatingConfig = true;
      _errorNotice = null;
    });
    try {
      await widget.hubRelayService.setRemoteSessionConfig(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        configId: configId,
        value: value,
      );
    } catch (err) {
      if (mounted) {
        setState(() => _errorNotice = err.toString());
      }
    } finally {
      if (mounted) setState(() => _updatingConfig = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;

    return ListenableBuilder(
      listenable: widget.hubRelayService,
      builder: (context, _) {
        final node = widget.hubRelayService.nodeById(widget.nodeId);
        final mirror = widget.hubRelayService.mirrorFor(
          widget.nodeId,
          widget.sessionId,
        );
        final header = mirror?.header;
        final entries = mirror?.entries ?? const <HubRemoteTranscriptEntry>[];
        final approvals =
            mirror?.pendingApprovals ?? const <HubRemoteApprovalRequest>[];
        final configOptions =
            mirror?.configOptions ?? const <HubRemoteConfigOption>[];
        final isRunning =
            mirror?.status == 'running' || mirror?.status == 'connecting';
        final nodeLabel = node?.name ?? widget.nodeId;
        final wsPath = header?.workspacePath ?? '';
        final wsName = wsPath.isNotEmpty ? p.basename(wsPath) : null;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Quiet remote-origin context strip at top of main canvas
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              decoration: BoxDecoration(
                color: colors.bgSubtle.withValues(alpha: 0.55),
                border: Border(
                  bottom: BorderSide(
                    color: colors.borderSubtle.withValues(alpha: 0.65),
                  ),
                ),
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: Row(
                    children: [
                      SettingsStatusBadge(
                        label: node?.platform.isNotEmpty == true
                            ? '$nodeLabel · ${node!.platform}'
                            : nodeLabel,
                        icon: Icons.hub_outlined,
                        tone: SettingsTone.accent,
                      ),
                      if (wsName != null && wsName.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        SettingsStatusBadge(
                          label: header?.worktreeBranch != null
                              ? '$wsName (${header!.worktreeBranch})'
                              : wsName,
                          icon: Icons.folder_outlined,
                          tone: SettingsTone.neutral,
                        ),
                      ],
                      const Spacer(),
                      SettingsStatusBadge(
                        label: mirror?.status ?? 'idle',
                        tone: switch (mirror?.status) {
                          'running' ||
                          'connecting' ||
                          'awaitingApproval' ||
                          'needsPermission' ||
                          'needs_permission' => SettingsTone.accent,
                          'error' => SettingsTone.danger,
                          _ => SettingsTone.success,
                        },
                        showDot: true,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (_errorNotice != null)
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                    child: SettingsNoticeBanner(
                      tone: SettingsTone.danger,
                      message: _errorNotice!,
                      onDismiss: () => setState(() => _errorNotice = null),
                    ),
                  ),
                ),
              ),
            // Main document-style transcript list
            Expanded(
              child: entries.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          l10n.relayNoTranscriptEntries,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 13,
                          ),
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                      itemCount: entries.length,
                      itemBuilder: (context, index) => Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 820),
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: _buildTranscriptEntry(
                              context,
                              colors,
                              entries[index],
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            // Remote single-winner approval bar above composer
            if (approvals.isNotEmpty)
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                    child: _buildApprovalBar(
                      context,
                      colors,
                      l10n,
                      approvals.first,
                    ),
                  ),
                ),
              ),
            // Bottom Aerospace composer
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                  child: _buildComposer(
                    context,
                    colors,
                    l10n,
                    header: header,
                    configOptions: configOptions,
                    isRunning: isRunning,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTranscriptEntry(
    BuildContext context,
    PolyglotColors colors,
    HubRemoteTranscriptEntry entry,
  ) {
    switch (entry.type) {
      case 'user_prompt':
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: colors.accentPrimary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    context.l10n.transcriptSenderYou,
                    style: PolyglotTypography.monoBadge(
                      colors.accentPrimary,
                      size: 10.5,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              PolyglotMarkdownView(data: entry.text),
            ],
          ),
        );
      case 'assistant_message':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PolyglotMarkdownView(
              data: entry.text,
              isStreaming: entry.isStreaming,
            ),
            if (entry.modelLabel != null && entry.modelLabel!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: SettingsStatusBadge(
                  label: entry.modelLabel!,
                  tone: SettingsTone.neutral,
                ),
              ),
            ],
          ],
        );
      case 'thought':
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            entry.text,
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 12,
            ),
          ),
        );
      default:
        final title = entry.title ?? entry.command ?? entry.type;
        final status = entry.status;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.terminal_rounded,
                    size: 13,
                    color: colors.textMuted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      style: PolyglotTypography.monoBadge(
                        colors.textPrimary,
                        size: 11.5,
                      ),
                    ),
                  ),
                  if (status != null && status.isNotEmpty)
                    SettingsStatusBadge(
                      label: status,
                      tone: SettingsTone.neutral,
                    ),
                ],
              ),
              if (entry.output != null && entry.output!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  entry.output!,
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    colors.textSecondary,
                    size: 11,
                  ),
                ),
              ],
            ],
          ),
        );
    }
  }

  Widget _buildApprovalBar(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n,
    HubRemoteApprovalRequest approval,
  ) {
    final perm = approval.permission;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.accentPrimary.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${l10n.relayPendingApprovalTitle}: '
            '${perm?.title ?? perm?.toolName ?? approval.kind}',
            style: PolyglotTypography.uiLabel(
              colors.textPrimary,
              size: 12.5,
              weight: FontWeight.w600,
            ),
          ),
          if (perm?.commandPreview != null) ...[
            const SizedBox(height: 6),
            Text(
              perm!.commandPreview!,
              style: PolyglotTypography.monoBadge(
                colors.textSecondary,
                size: 11.5,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final opt
                  in perm?.options ?? const <HubRemotePermissionOption>[])
                SettingsButton(
                  label: opt.name,
                  variant: opt.kind.startsWith('allow')
                      ? SettingsButtonVariant.primary
                      : SettingsButtonVariant.secondary,
                  onTap: () => widget.hubRelayService.decideRemoteApproval(
                    approvalId: approval.approvalId,
                    nodeId: approval.nodeId,
                    sessionId: approval.sessionId,
                    outcome: HubApprovalOutcome.permissionSelected(
                      opt.optionId,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildComposer(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n, {
    required HubRemoteSession? header,
    required List<HubRemoteConfigOption> configOptions,
    required bool isRunning,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.borderStrong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Focus(
            onKeyEvent: (node, event) {
              if (event is! KeyDownEvent) return KeyEventResult.ignored;
              if (_isComposingIme) return KeyEventResult.ignored;
              if (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.numpadEnter) {
                final pressed = HardwareKeyboard.instance.logicalKeysPressed;
                final hasShift =
                    pressed.contains(LogicalKeyboardKey.shiftLeft) ||
                    pressed.contains(LogicalKeyboardKey.shiftRight);
                if (hasShift) return KeyEventResult.ignored;
                final hasCtrlOrMeta =
                    pressed.contains(LogicalKeyboardKey.controlLeft) ||
                    pressed.contains(LogicalKeyboardKey.controlRight) ||
                    pressed.contains(LogicalKeyboardKey.metaLeft) ||
                    pressed.contains(LogicalKeyboardKey.metaRight);
                _submitPrompt(
                  dispatchMode: hasCtrlOrMeta && isRunning ? 'steer' : 'normal',
                );
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: TextField(
              controller: _composerController,
              focusNode: _composerFocusNode,
              minLines: 1,
              maxLines: 6,
              style: PolyglotTypography.uiLabel(colors.textPrimary, size: 13.5),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: l10n.relayRemotePromptHint,
                hintStyle: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 13.5,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (configOptions.isNotEmpty)
                      for (final opt in configOptions)
                        if (opt.options.isNotEmpty)
                          _RemoteConfigChip(
                            option: opt,
                            disabled: _updatingConfig,
                            onSelected: (val) =>
                                unawaited(_applyConfigOption(opt.id, val)),
                          )
                    else ...[
                      if (header?.currentModelLabel != null)
                        SettingsStatusBadge(
                          label: header!.currentModelLabel!,
                          tone: SettingsTone.neutral,
                        ),
                      if (header?.currentThoughtLevelLabel != null)
                        SettingsStatusBadge(
                          label: header!.currentThoughtLevelLabel!,
                          tone: SettingsTone.neutral,
                        ),
                      if (header?.currentModeId != null)
                        SettingsStatusBadge(
                          label: header!.currentModeId!,
                          tone: SettingsTone.neutral,
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (isRunning) ...[
                SettingsButton(
                  label: l10n.relayCancelTurnButton,
                  icon: Icons.stop_rounded,
                  onTap: () => widget.hubRelayService.cancelRemoteTurn(
                    nodeId: widget.nodeId,
                    sessionId: widget.sessionId,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              SettingsButton(
                label: l10n.relaySendPromptButton,
                icon: Icons.arrow_upward_rounded,
                variant: SettingsButtonVariant.primary,
                onTap: () => _submitPrompt(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

final class _RemoteConfigChip extends StatelessWidget {
  const _RemoteConfigChip({
    required this.option,
    required this.disabled,
    required this.onSelected,
  });

  final HubRemoteConfigOption option;
  final bool disabled;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return PopupMenuButton<String>(
      enabled: !disabled,
      tooltip: option.name,
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final choice in option.options)
          PopupMenuItem<String>(
            value: choice.value,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (choice.value == option.currentValue)
                  Icon(
                    Icons.check_rounded,
                    size: 14,
                    color: colors.accentPrimary,
                  )
                else
                  const SizedBox(width: 14),
                const SizedBox(width: 6),
                Text(choice.name),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: colors.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              option.currentLabel,
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 11.5,
                weight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 3),
            Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 13,
              color: colors.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}
