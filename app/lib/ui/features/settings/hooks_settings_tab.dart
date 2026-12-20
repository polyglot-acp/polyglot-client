import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/hooks_config_service.dart';
import '../../../session/hooks/hook_config_models.dart';
import '../../../session/hooks/hook_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import 'settings_primitives.dart';

/// Settings tab for managing built-in and declarative (`hooks.json`) lifecycle
/// hooks, workspace hook trust approvals, dry-run testing, and
/// redacted execution diagnostics (`ADR 0008 M3`).
final class HooksSettingsTab extends StatefulWidget {
  const HooksSettingsTab({
    super.key,
    required this.settingsService,
    required this.hooksConfigService,
    this.onHooksChanged,
    this.onOpenFilePath,
  });

  final SettingsService settingsService;
  final HooksConfigService hooksConfigService;
  final VoidCallback? onHooksChanged;
  final ValueChanged<String>? onOpenFilePath;

  @override
  State<HooksSettingsTab> createState() => _HooksSettingsTabState();
}

final class _HooksSettingsTabState extends State<HooksSettingsTab> {
  String? _testingRuleId;
  HookExecutionRecord? _lastTestRecord;
  String? _notice;
  SettingsTone _noticeTone = SettingsTone.accent;

  Future<void> _openFile(String filePath) async {
    try {
      if (widget.onOpenFilePath != null) {
        widget.onOpenFilePath!(filePath);
        return;
      }
      if (Platform.isWindows) {
        unawaited(Process.run('explorer', <String>[filePath]));
      } else if (Platform.isMacOS) {
        unawaited(Process.run('open', <String>[filePath]));
      } else {
        unawaited(Process.run('xdg-open', <String>[filePath]));
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = error.toString();
      });
    }
  }

  Future<void> _openUserHooksFile() async {
    try {
      final file = await widget.hooksConfigService.ensureUserConfigFileExists();
      await _openFile(file.path);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = error.toString();
      });
    }
  }

  Future<void> _runTest(HookRuleConfig rule) async {
    setState(() {
      _testingRuleId = rule.id;
      _lastTestRecord = null;
    });
    try {
      final record = await widget.hooksConfigService.testRule(rule);
      if (!mounted) return;
      setState(() {
        _lastTestRecord = record;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = error.toString();
      });
    } finally {
      if (mounted) {
        setState(() {
          _testingRuleId = null;
        });
      }
    }
  }

  Future<void> _openEditor({HookRuleConfig? existing}) async {
    final saved = await showDialog<HookRuleConfig>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.36),
      builder: (_) => _HookRuleEditorDialog(existing: existing),
    );
    if (saved == null || !mounted) return;
    try {
      await widget.hooksConfigService.upsertUserRule(saved);
      widget.onHooksChanged?.call();
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.success;
        _notice = context.l10n.hooksRuleSaved(saved.name);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = error.toString();
      });
    }
  }

  Future<void> _deleteRule(HookRuleConfig rule) async {
    try {
      await widget.hooksConfigService.deleteUserRule(rule.id);
      widget.onHooksChanged?.call();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = error.toString();
      });
    }
  }

  Future<void> _toggleRule(HookRuleConfig rule, bool enabled) async {
    try {
      await widget.hooksConfigService.setUserRuleEnabled(rule.id, enabled);
      widget.onHooksChanged?.call();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = error.toString();
      });
    }
  }

  Future<void> _reloadAll() async {
    try {
      await widget.hooksConfigService.reload();
      widget.onHooksChanged?.call();
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.accent;
        _notice = context.l10n.hooksReloadedNotice;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = error.toString();
      });
    }
  }

  Future<void> _trustWorkspace() async {
    try {
      await widget.hooksConfigService.trustActiveWorkspaceHooks();
      widget.onHooksChanged?.call();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = error.toString();
      });
    }
  }

  Future<void> _revokeWorkspaceTrust() async {
    try {
      await widget.hooksConfigService.revokeActiveWorkspaceTrust();
      widget.onHooksChanged?.call();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        widget.settingsService,
        widget.hooksConfigService,
      ]),
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final settings = widget.settingsService.settings;
    final service = widget.hooksConfigService;
    final wsSnap = service.workspaceSnapshot;
    final userRules = service.userRules;
    final recent = service.recentExecutions;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_notice != null) ...[
          SettingsNoticeBanner(
            message: _notice!,
            tone: _noticeTone,
            onDismiss: () => setState(() => _notice = null),
          ),
          const SizedBox(height: 12),
        ],
        if (_lastTestRecord != null) ...[
          SettingsNoticeBanner(
            message: _lastTestRecord!.formatDiagnosticLine(),
            tone: switch (_lastTestRecord!.outcome) {
              HookExecutionOutcome.ok ||
              HookExecutionOutcome.modified ||
              HookExecutionOutcome.allowed => SettingsTone.success,
              HookExecutionOutcome.skippedUntrusted => SettingsTone.warning,
              _ => SettingsTone.danger,
            },
            onDismiss: () => setState(() => _lastTestRecord = null),
          ),
          const SizedBox(height: 12),
        ],

        // 1. Built-in Host Plugins
        SettingsSectionCard(
          eyebrow: l10n.hooksSectionBuiltinEyebrow,
          title: l10n.hooksSectionBuiltinTitle,
          description: l10n.hooksSectionBuiltinDescription,
          child: SettingsToggleRow(
            title: l10n.hooksBuiltinDigestTitle,
            subtitle: l10n.hooksBuiltinDigestSubtitle,
            value: settings.enableRecentSessionDigestHook,
            onChanged: (enabled) async {
              await widget.settingsService.update(
                (s) => s.copyWith(enableRecentSessionDigestHook: enabled),
              );
              widget.onHooksChanged?.call();
            },
          ),
        ),
        const SizedBox(height: 14),

        // 2. Active Workspace `.polyglot/hooks.json` Trust Gate
        if (wsSnap != null) ...[
          _buildWorkspaceTrustCard(colors, l10n, wsSnap),
          const SizedBox(height: 14),
        ],

        // 3. User Declarative Hooks (`hooks.json`)
        SettingsSectionCard(
          eyebrow: l10n.hooksSectionCustomEyebrow,
          title: l10n.hooksSectionCustomTitle,
          description: l10n.hooksSectionCustomDescription,
          trailing: Wrap(
            spacing: 6,
            children: [
              SettingsButton(
                label: l10n.hooksActionOpenFile,
                icon: PolyglotIcons.changes,
                variant: SettingsButtonVariant.quiet,
                compact: true,
                onTap: _openUserHooksFile,
              ),
              SettingsButton(
                label: l10n.hooksActionReload,
                icon: PolyglotIcons.refresh,
                variant: SettingsButtonVariant.secondary,
                compact: true,
                onTap: _reloadAll,
              ),
              SettingsButton(
                label: l10n.hooksActionAdd,
                icon: PolyglotIcons.newSession,
                variant: SettingsButtonVariant.primary,
                compact: true,
                onTap: () => _openEditor(),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (service.userWarnings.isNotEmpty) ...[
                SettingsNoticeBanner(
                  message: service.userWarnings.join(' · '),
                  tone: SettingsTone.warning,
                ),
                const SizedBox(height: 10),
              ],
              if (userRules.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    l10n.hooksEmptyUserRules,
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 12,
                      weight: FontWeight.w400,
                    ),
                  ),
                )
              else
                for (var i = 0; i < userRules.length; i++) ...[
                  if (i > 0) const SettingsCardDivider(verticalMargin: 10),
                  _buildRuleRow(
                    colors,
                    l10n,
                    userRules[i],
                    editable: true,
                    trusted: true,
                  ),
                ],
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 4. Recent Redacted Hook Diagnostics
        SettingsSectionCard(
          eyebrow: l10n.hooksSectionDiagnosticsEyebrow,
          title: l10n.hooksSectionDiagnosticsTitle,
          description: l10n.hooksSectionDiagnosticsDescription,
          trailing: recent.isNotEmpty
              ? SettingsButton(
                  label: l10n.hooksActionClearLogs,
                  variant: SettingsButtonVariant.quiet,
                  compact: true,
                  onTap: service.clearRecentExecutions,
                )
              : null,
          child: recent.isEmpty
              ? Text(
                  l10n.hooksDiagnosticsEmpty,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final record in recent.take(15))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 5),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SettingsStatusBadge(
                              label: record.outcome.wireValue,
                              tone: switch (record.outcome) {
                                HookExecutionOutcome.ok ||
                                HookExecutionOutcome.modified ||
                                HookExecutionOutcome.allowed =>
                                  SettingsTone.success,
                                HookExecutionOutcome.skippedUntrusted =>
                                  SettingsTone.warning,
                                HookExecutionOutcome.rejected ||
                                HookExecutionOutcome.denied ||
                                HookExecutionOutcome.timeout ||
                                HookExecutionOutcome.error =>
                                  SettingsTone.danger,
                              },
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                record.formatDiagnosticLine(),
                                style: PolyglotTypography.mono(
                                  colors.textSecondary,
                                  size: 11,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildWorkspaceTrustCard(
    PolyglotColors colors,
    AppLocalizations l10n,
    WorkspaceHooksSnapshot snap,
  ) {
    final shortHash = snap.contentSha256.length >= 12
        ? snap.contentSha256.substring(0, 12)
        : snap.contentSha256;
    return SettingsSectionCard(
      eyebrow: l10n.hooksWorkspaceEyebrow,
      title: snap.isTrusted
          ? l10n.hooksWorkspaceTrustedTitle
          : l10n.hooksWorkspaceUntrustedTitle,
      description: '${snap.filePath} · sha256:$shortHash',
      trailing: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          SettingsButton(
            label: l10n.hooksActionOpenFile,
            icon: PolyglotIcons.openInNew,
            variant: SettingsButtonVariant.quiet,
            compact: true,
            onTap: () => _openFile(snap.filePath),
          ),
          if (snap.isTrusted)
            SettingsButton(
              label: l10n.hooksWorkspaceRevokeAction,
              variant: SettingsButtonVariant.danger,
              compact: true,
              onTap: _revokeWorkspaceTrust,
            )
          else
            SettingsButton(
              label: l10n.hooksWorkspaceTrustAction,
              icon: PolyglotIcons.shield,
              variant: SettingsButtonVariant.primary,
              compact: true,
              onTap: _trustWorkspace,
            ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!snap.isTrusted && snap.hasUntrustedHooks) ...[
            SettingsNoticeBanner(
              message: l10n.hooksWorkspaceUntrustedWarning,
              tone: SettingsTone.warning,
            ),
            const SizedBox(height: 10),
          ],
          if (snap.warnings.isNotEmpty) ...[
            SettingsNoticeBanner(
              message: snap.warnings.join(' · '),
              tone: SettingsTone.warning,
            ),
            const SizedBox(height: 10),
          ],
          for (var i = 0; i < snap.rules.length; i++) ...[
            if (i > 0) const SettingsCardDivider(verticalMargin: 8),
            _buildRuleRow(
              colors,
              l10n,
              snap.rules[i],
              editable: false,
              trusted: snap.isTrusted,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRuleRow(
    PolyglotColors colors,
    AppLocalizations l10n,
    HookRuleConfig rule, {
    required bool editable,
    required bool trusted,
  }) {
    final isWorkspaceRule = rule.source == HookRuleSource.workspace;
    final isBlocked = isWorkspaceRule && !trusted;
    final targetSummary = rule.type == HookRuleType.command
        ? [rule.command ?? '', ...rule.args].where((s) => s.isNotEmpty).join(' ')
        : (rule.url ?? '');
    final metadataParts = <String>[
      if (rule.cwd != null && rule.cwd!.trim().isNotEmpty) 'cwd: ${rule.cwd}',
      if (rule.env.isNotEmpty) 'env: ${rule.env.keys.join(', ')}',
      if (rule.headers.isNotEmpty) 'headers: ${rule.headers.keys.join(', ')}',
      if (rule.secretEnv != null && rule.secretEnv!.trim().isNotEmpty)
        'secretEnv: ${rule.secretEnv}',
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    rule.name,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                  SettingsStatusBadge(
                    label: rule.type == HookRuleType.command ? 'CMD' : 'HTTP',
                    tone: rule.type == HookRuleType.command
                        ? SettingsTone.accent
                        : SettingsTone.neutral,
                  ),
                  if (rule.failurePolicy == HookFailurePolicy.failClosed)
                    const SettingsStatusBadge(
                      label: 'fail_closed',
                      tone: SettingsTone.warning,
                    ),
                  if (isBlocked)
                    SettingsStatusBadge(
                      label: l10n.hooksBadgeUntrusted,
                      tone: SettingsTone.danger,
                    ),
                ],
              ),
              if (targetSummary.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  targetSummary,
                  maxLines: isWorkspaceRule ? 3 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.mono(colors.textMuted, size: 11),
                ),
              ],
              if (isWorkspaceRule && metadataParts.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  metadataParts.join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.mono(colors.textMuted, size: 10.5),
                ),
              ],
              const SizedBox(height: 6),
              Wrap(
                spacing: 5,
                runSpacing: 4,
                children: [
                  for (final ev in rule.events)
                    SettingsStatusBadge(
                      label: ev.wireValue,
                      tone: ev.isProtocolEvent
                          ? SettingsTone.accent
                          : SettingsTone.neutral,
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsButton(
              label: l10n.hooksActionTest,
              variant: SettingsButtonVariant.quiet,
              compact: true,
              loading: _testingRuleId == rule.id,
              onTap: _testingRuleId == null ? () => _runTest(rule) : null,
            ),
            if (editable) ...[
              const SizedBox(width: 4),
              SettingsIconButton(
                icon: PolyglotIcons.edit,
                compact: true,
                tooltip: l10n.hooksActionEdit,
                onTap: () => _openEditor(existing: rule),
              ),
              SettingsIconButton(
                icon: PolyglotIcons.delete,
                compact: true,
                danger: true,
                tooltip: l10n.hooksActionDelete,
                onTap: () => _deleteRule(rule),
              ),
              const SizedBox(width: 4),
              SettingsToggleSwitch(
                value: rule.enabled,
                onChanged: (v) => _toggleRule(rule, v),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

final class _HookRuleEditorDialog extends StatefulWidget {
  const _HookRuleEditorDialog({this.existing});

  final HookRuleConfig? existing;

  @override
  State<_HookRuleEditorDialog> createState() => _HookRuleEditorDialogState();
}

final class _HookRuleEditorDialogState extends State<_HookRuleEditorDialog> {
  late final TextEditingController _idCtrl;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _commandCtrl;
  late final TextEditingController _argsCtrl;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _secretEnvCtrl;
  late final TextEditingController _timeoutCtrl;
  late final TextEditingController _agentIdsCtrl;
  late final TextEditingController _globsCtrl;

  late HookRuleType _type;
  late HookFailurePolicy _failurePolicy;
  late Set<HookEventKind> _selectedEvents;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _type = e?.type ?? HookRuleType.http;
    _failurePolicy = e?.failurePolicy ?? HookFailurePolicy.failOpen;
    _selectedEvents = e != null
        ? Set<HookEventKind>.of(e.events)
        : <HookEventKind>{HookEventKind.afterTurn};
    _idCtrl = TextEditingController(
      text: e?.id ?? 'hook-${DateTime.now().millisecondsSinceEpoch % 10000}',
    );
    _nameCtrl = TextEditingController(text: e?.name ?? '');
    _commandCtrl = TextEditingController(text: e?.command ?? '');
    _argsCtrl = TextEditingController(
      text: _formatArgs(e?.args ?? const <String>[]),
    );
    _urlCtrl = TextEditingController(
      text: e?.url ?? 'https://hooks.example.com/polyglot/events',
    );
    _secretEnvCtrl = TextEditingController(text: e?.secretEnv ?? '');
    _timeoutCtrl = TextEditingController(
      text: e?.timeoutMs?.toString() ?? '3000',
    );
    _agentIdsCtrl = TextEditingController(
      text: (e?.matcher.agentIds ?? const []).join(', '),
    );
    _globsCtrl = TextEditingController(
      text: (e?.matcher.workspaceGlobs ?? const []).join(', '),
    );
  }

  @override
  void dispose() {
    _idCtrl.dispose();
    _nameCtrl.dispose();
    _commandCtrl.dispose();
    _argsCtrl.dispose();
    _urlCtrl.dispose();
    _secretEnvCtrl.dispose();
    _timeoutCtrl.dispose();
    _agentIdsCtrl.dispose();
    _globsCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final id = _idCtrl.text.trim();
    final name = _nameCtrl.text.trim().isEmpty ? id : _nameCtrl.text.trim();
    final timeout = int.tryParse(_timeoutCtrl.text.trim());
    final agentIds = _splitCsv(_agentIdsCtrl.text);
    final globs = _splitCsv(_globsCtrl.text);
    final args = _splitArgs(_argsCtrl.text);

    final rule = HookRuleConfig(
      id: id,
      name: name,
      type: _type,
      events: _selectedEvents.toList(growable: false),
      enabled: widget.existing?.enabled ?? true,
      source: HookRuleSource.user,
      timeoutMs: timeout,
      failurePolicy: _failurePolicy,
      matcher: HookRuleMatcher(
        agentIds: agentIds,
        projectIds: widget.existing?.matcher.projectIds ?? const <String>[],
        workspaceGlobs: globs,
        branchScopes: widget.existing?.matcher.branchScopes ?? const <String>[],
      ),
      command: _type == HookRuleType.command ? _commandCtrl.text.trim() : null,
      args: _type == HookRuleType.command ? args : const <String>[],
      cwd: widget.existing?.cwd,
      env: widget.existing?.env ?? const <String, String>{},
      url: _type == HookRuleType.http ? _urlCtrl.text.trim() : null,
      headers: widget.existing?.headers ?? const <String, String>{},
      secret: widget.existing?.secret,
      secretEnv: _type == HookRuleType.http && _secretEnvCtrl.text.trim().isNotEmpty
          ? _secretEnvCtrl.text.trim()
          : null,
    );
    final err = rule.validate();
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    Navigator.of(context).pop(rule);
  }

  List<String> _splitCsv(String raw) => raw
      .split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList(growable: false);

  static List<String> _splitArgs(String raw) {
    final result = <String>[];
    final current = StringBuffer();
    String? quote;
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (quote != null) {
        if (ch == quote) {
          quote = null;
        } else if (ch == '\\' && quote == '"' && i + 1 < raw.length) {
          final next = raw[i + 1];
          if (next == '"' || next == '\\') {
            current.write(next);
            i++;
          } else {
            current.write(ch);
          }
        } else {
          current.write(ch);
        }
      } else if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (RegExp(r'\s').hasMatch(ch)) {
        if (current.isNotEmpty) {
          result.add(current.toString());
          current.clear();
        }
      } else {
        current.write(ch);
      }
    }
    if (current.isNotEmpty) {
      result.add(current.toString());
    }
    return List<String>.unmodifiable(result);
  }

  static String _formatArgs(List<String> args) => args
      .map((arg) {
        if (arg.contains(RegExp(r'\s')) || arg.contains('"')) {
          final escaped = arg
              .replaceAll('\\', r'\\')
              .replaceAll('"', r'\"');
          return '"$escaped"';
        }
        return arg;
      })
      .join(' ');

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 660),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.75),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: 28,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    PolyglotIcons.webhook,
                    size: 16,
                    color: colors.accentPrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.existing == null
                          ? l10n.hooksEditorCreateTitle
                          : l10n.hooksEditorEditTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 14,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  SettingsIconButton(
                    icon: PolyglotIcons.close,
                    compact: true,
                    tooltip: l10n.commonCancel,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SettingsCardDivider(verticalMargin: 12),
              if (_error != null) ...[
                SettingsNoticeBanner(
                  message: _error!,
                  tone: SettingsTone.danger,
                ),
                const SizedBox(height: 10),
              ],
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SettingsSegmentedControl<HookRuleType>(
                        value: _type,
                        items: [
                          (HookRuleType.http, l10n.hooksEditorTypeHttp),
                          (HookRuleType.command, l10n.hooksEditorTypeCommand),
                        ],
                        onChanged: (v) => setState(() => _type = v),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: SettingsTextField(
                              controller: _idCtrl,
                              label: l10n.hooksEditorIdLabel,
                              hintText: 'my-hook-id',
                              mono: true,
                              readOnly: widget.existing != null,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: SettingsTextField(
                              controller: _nameCtrl,
                              label: l10n.hooksEditorNameLabel,
                              hintText: l10n.hooksEditorNameHint,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        l10n.hooksEditorEventsLabel,
                        style: PolyglotTypography.uiLabel(
                          colors.textSecondary,
                          size: 11.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final ev in HookEventKind.values)
                            SettingsFilterChip(
                              label: ev.wireValue,
                              selected: _selectedEvents.contains(ev),
                              onTap: () => setState(() {
                                if (_selectedEvents.contains(ev)) {
                                  _selectedEvents.remove(ev);
                                } else {
                                  _selectedEvents.add(ev);
                                }
                              }),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (_type == HookRuleType.http) ...[
                        SettingsTextField(
                          controller: _urlCtrl,
                          label: l10n.hooksEditorUrlLabel,
                          hintText: 'https://hooks.example.com/polyglot/events',
                          mono: true,
                        ),
                        const SizedBox(height: 10),
                        SettingsTextField(
                          controller: _secretEnvCtrl,
                          label: l10n.hooksEditorSecretEnvLabel,
                          hintText: 'POLYGLOT_HOOK_SECRET',
                          mono: true,
                        ),
                      ] else ...[
                        SettingsTextField(
                          controller: _commandCtrl,
                          label: l10n.hooksEditorCommandLabel,
                          hintText: 'python',
                          mono: true,
                        ),
                        const SizedBox(height: 10),
                        SettingsTextField(
                          controller: _argsCtrl,
                          label: l10n.hooksEditorArgsLabel,
                          hintText: 'scripts/hook.py --strict',
                          mono: true,
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: SettingsTextField(
                              controller: _timeoutCtrl,
                              label: l10n.hooksEditorTimeoutLabel,
                              hintText: '5000',
                              mono: true,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  l10n.hooksEditorFailurePolicyLabel,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textSecondary,
                                    size: 11.5,
                                    weight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 5),
                                SettingsSegmentedControl<HookFailurePolicy>(
                                  value: _failurePolicy,
                                  items: const [
                                    (HookFailurePolicy.failOpen, 'fail_open'),
                                    (
                                      HookFailurePolicy.failClosed,
                                      'fail_closed',
                                    ),
                                  ],
                                  onChanged: (v) =>
                                      setState(() => _failurePolicy = v),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SettingsTextField(
                        controller: _agentIdsCtrl,
                        label: l10n.hooksEditorAgentFilterLabel,
                        hintText: l10n.hooksEditorAgentFilterHint,
                      ),
                      const SizedBox(height: 10),
                      SettingsTextField(
                        controller: _globsCtrl,
                        label: l10n.hooksEditorWorkspaceGlobsLabel,
                        hintText: l10n.hooksEditorWorkspaceGlobsHint,
                        mono: true,
                      ),
                    ],
                  ),
                ),
              ),
              const SettingsCardDivider(verticalMargin: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SettingsButton(
                    label: l10n.commonCancel,
                    variant: SettingsButtonVariant.quiet,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 8),
                  SettingsButton(
                    label: l10n.hooksEditorSaveAction,
                    variant: SettingsButtonVariant.primary,
                    onTap: _save,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
