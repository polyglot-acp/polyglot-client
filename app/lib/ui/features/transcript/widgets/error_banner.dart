import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../agents/agent_error.dart';
import '../../../../infra/process_runner.dart';
import '../../../../l10n/l10n.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/primitives.dart';

final class ErrorBanner extends StatefulWidget {
  const ErrorBanner({
    super.key,
    required this.error,
    required this.loginCommand,
    required this.onRetry,
    required this.onOpenLog,
    this.showLogButton = false,
    this.onSignIn,
    this.onOpenNetworkSettings,
    this.onCopyDiagnostics,
  });

  final AgentError error;
  final String loginCommand;
  final bool showLogButton;
  final VoidCallback? onSignIn;
  final VoidCallback? onOpenNetworkSettings;
  final VoidCallback onRetry;
  final VoidCallback onOpenLog;
  final Future<void> Function()? onCopyDiagnostics;

  @override
  State<ErrorBanner> createState() => _ErrorBannerState();
}

final class _ErrorBannerState extends State<ErrorBanner> {
  bool _copied = false;
  bool _copiedDiagnostics = false;
  ProxyProbeResult? _proxyProbe;

  @override
  void initState() {
    super.initState();
    _checkCustomProxy();
  }

  @override
  void didUpdateWidget(covariant ErrorBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.error != widget.error) {
      _proxyProbe = null;
      _checkCustomProxy();
    }
  }

  void _checkCustomProxy() {
    final activeProxy = DesktopShellEnvironment.activeProxyOverrideUrl;
    if (activeProxy == null || activeProxy.isEmpty) return;
    unawaited(
      DesktopShellEnvironment.probeProxyReachability(activeProxy).then((res) {
        if (!mounted) return;
        setState(() => _proxyProbe = res);
      }),
    );
  }

  Future<void> _copyLoginCommand() async {
    await Clipboard.setData(ClipboardData(text: widget.loginCommand));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  Future<void> _copyDiagnostics() async {
    final fn = widget.onCopyDiagnostics;
    if (fn == null) return;
    await fn();
    if (!mounted) return;
    setState(() => _copiedDiagnostics = true);
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    if (mounted) setState(() => _copiedDiagnostics = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final heading = widget.error.isAuthError
        ? l10n.transcriptErrAuthRequired
        : widget.error.isUnexpectedExit
        ? l10n.transcriptErrAgentExited
        : l10n.transcriptErrConnection;
    final retryLabel = widget.error.isUnexpectedExit
        ? l10n.commonReconnect
        : l10n.commonRetry;
    final activeProxy = DesktopShellEnvironment.activeProxyOverrideUrl;
    final shellProxy = DesktopShellEnvironment.shellDetectedProxyUrl;
    final proxyProbeFailed = _proxyProbe != null && !_proxyProbe!.ok;
    final proxyDiffersFromShell =
        activeProxy != null &&
        shellProxy != null &&
        shellProxy.trim() != activeProxy.trim();
    String? proxyDiagnostic;
    var proxyDiagnosticIsWarning = false;
    if (activeProxy != null) {
      if (proxyProbeFailed) {
        proxyDiagnostic = l10n.transcriptErrProxyUnreachable(
          activeProxy,
          _proxyProbe!.reason ?? 'unreachable',
        );
        proxyDiagnosticIsWarning = true;
      } else if (proxyDiffersFromShell) {
        proxyDiagnostic = l10n.transcriptErrProxyMismatch(
          activeProxy,
          shellProxy,
        );
        proxyDiagnosticIsWarning = true;
      } else if (widget.error.isAuthError) {
        proxyDiagnostic = l10n.transcriptErrProxyActiveNote(activeProxy);
      }
    }
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.statusDanger.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(PolyglotIcons.alert, size: 16, color: colors.statusDanger),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  heading,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 13,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            widget.error.message,
            style: PolyglotTypography.body(colors.textSecondary, size: 12.5),
          ),
          if (widget.error.fixHint != null) ...[
            const SizedBox(height: 4),
            Text(
              widget.error.fixHint!,
              style: PolyglotTypography.body(colors.textMuted, size: 12),
            ),
          ],
          if (proxyDiagnostic != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color:
                    (proxyDiagnosticIsWarning
                            ? colors.statusDanger
                            : colors.accentPrimary)
                        .withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color:
                      (proxyDiagnosticIsWarning
                              ? colors.statusDanger
                              : colors.borderSubtle)
                          .withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.lan_outlined,
                      size: 14,
                      color: proxyDiagnosticIsWarning
                          ? colors.statusDanger
                          : colors.textMuted,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      proxyDiagnostic,
                      style: PolyglotTypography.body(
                        proxyDiagnosticIsWarning
                            ? colors.textPrimary
                            : colors.textSecondary,
                        size: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          SelectionContainer.disabled(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.error.isAuthError && widget.onSignIn != null)
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: widget.onSignIn,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      borderRadius: 7,
                      backgroundColor: colors.accentPrimary,
                      child: Center(
                        child: Text(
                          l10n.transcriptErrSignIn,
                          style: PolyglotTypography.uiLabel(
                            colors.accentOnPrimary,
                            size: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (widget.error.isAuthError)
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: _copyLoginCommand,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      borderRadius: 7,
                      backgroundColor: colors.bgCanvas,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              '\$ ${widget.loginCommand}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.monoBadge(
                                colors.textPrimary,
                                size: 11.5,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          if (_copied) ...[
                            Icon(
                              PolyglotIcons.check,
                              size: 12,
                              color: colors.statusOk,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            _copied ? l10n.commonCopied : l10n.commonCopy,
                            style: PolyglotTypography.uiLabel(
                              _copied ? colors.statusOk : colors.accentPrimary,
                              size: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                SizedBox(
                  height: 28,
                  child: PolyglotChip(
                    onTap: widget.onRetry,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    borderRadius: 7,
                    backgroundColor:
                        widget.error.isAuthError && widget.onSignIn != null
                        ? colors.bgHover
                        : colors.accentPrimary,
                    child: Center(
                      child: Text(
                        retryLabel,
                        style: PolyglotTypography.uiLabel(
                          widget.error.isAuthError && widget.onSignIn != null
                              ? colors.textPrimary
                              : colors.accentOnPrimary,
                          size: 12,
                        ),
                      ),
                    ),
                  ),
                ),
                if (widget.onOpenNetworkSettings != null &&
                    (proxyDiagnostic != null || widget.error.isAuthError))
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: widget.onOpenNetworkSettings,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      borderRadius: 7,
                      backgroundColor: proxyDiagnosticIsWarning
                          ? colors.statusDanger.withValues(alpha: 0.14)
                          : colors.bgHover,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.lan_outlined,
                            size: 13,
                            color: proxyDiagnosticIsWarning
                                ? colors.statusDanger
                                : colors.textSecondary,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            l10n.transcriptErrNetworkSettings,
                            style: PolyglotTypography.uiLabel(
                              proxyDiagnosticIsWarning
                                  ? colors.statusDanger
                                  : colors.textSecondary,
                              size: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (widget.onCopyDiagnostics != null)
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: _copyDiagnostics,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      borderRadius: 7,
                      backgroundColor: colors.bgHover,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_copiedDiagnostics) ...[
                            Icon(
                              PolyglotIcons.check,
                              size: 12,
                              color: colors.statusOk,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            _copiedDiagnostics
                                ? l10n.settingsDiagnosticsCopied
                                : l10n.settingsDiagnosticsCopy,
                            style: PolyglotTypography.uiLabel(
                              _copiedDiagnostics
                                  ? colors.statusOk
                                  : colors.textSecondary,
                              size: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (widget.showLogButton)
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: widget.onOpenLog,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      borderRadius: 7,
                      backgroundColor: colors.bgHover,
                      child: Center(
                        child: Text(
                          l10n.transcriptErrOpenLog,
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
