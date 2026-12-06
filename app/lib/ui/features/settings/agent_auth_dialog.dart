import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_detector.dart';
import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../infra/platform_browser.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/provider_icon.dart';

/// Neutral per-agent ACP `authenticate` dialog (`03B` spec).
///
/// Presents all offered auth methods equally with zero opinionated
/// "Recommended" badge, handles ACP `elicitation/create` (`mode: "url"`)
/// browser & device-code sign-in flows natively via [PlatformBrowser], allows
/// optional API-key entry, supports signing out / switching accounts, and keeps
/// Cancel active at every stage.
final class AgentAuthDialog extends StatefulWidget {
  const AgentAuthDialog({
    super.key,
    required this.adapter,
    required this.agentRegistry,
    this.workingDirectory,
  });

  final AgentAdapter adapter;
  final AgentRegistry agentRegistry;
  final String? workingDirectory;

  static Future<bool?> show(
    BuildContext context, {
    required AgentAdapter adapter,
    required AgentRegistry agentRegistry,
    String? workingDirectory,
  }) => showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss sign-in dialog',
    barrierColor: Colors.black.withValues(alpha: 0.4),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => AgentAuthDialog(
      adapter: adapter,
      agentRegistry: agentRegistry,
      workingDirectory: workingDirectory,
    ),
    transitionBuilder: (_, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: PolyglotMotion.easeOut,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );

  @override
  State<AgentAuthDialog> createState() => _AgentAuthDialogState();
}

final class _AgentAuthDialogState extends State<AgentAuthDialog> {
  final TextEditingController _apiKeyController = TextEditingController();
  late List<AuthMethod> _methods;
  late String _selectedId;
  bool _running = false;
  bool _signingOut = false;
  String? _error;
  ElicitationRequest? _urlPrompt;
  VoidCallback? _cancelInFlight;
  bool _copiedCode = false;
  bool _copiedLink = false;

  static const AuthMethod _codexDeviceCodeFallback = AuthMethod(
    id: 'chat-gpt-device-code',
    name: 'ChatGPT (device code)',
    description:
        'Sign in to ChatGPT by opening a verification page and entering a one-time code.',
  );

  static const List<AuthMethod> _grokAuthMethods = [
    AuthMethod(
      id: GrokAgentAdapter.browserAuthMethodId,
      name: 'Grok Subscription (Browser)',
      description: 'Sign in with your Grok / X account in the browser.',
    ),
    AuthMethod(
      id: GrokAgentAdapter.deviceAuthMethodId,
      name: 'Grok (device code)',
      description:
          'Sign in to Grok by opening a verification page and entering a one-time code.',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _methods = _resolveInitialMethods();
    _selectedId = _methods.first.id;
  }

  List<AuthMethod> _resolveInitialMethods() {
    // Grok's live `initialize` advertises a single `grok.com` method whose
    // transport is selected via `_meta` (browser OIDC loopback vs device code).
    // Always present both native interactive methods symmetrically like Codex.
    if (widget.adapter.providerKind == AgentProviderKind.grok) {
      return _grokAuthMethods;
    }

    final cached = widget.agentRegistry.capabilitiesFor(widget.adapter.id);
    if (cached != null && cached.authMethods.isNotEmpty) {
      final list = List<AuthMethod>.of(cached.authMethods);
      // Older SQLite caches predating `elicitation.url` only stored api-key +
      // chat-gpt for Codex; expose the native device-code method immediately.
      if (widget.adapter.providerKind == AgentProviderKind.codex &&
          !list.any((m) => m.id == 'chat-gpt-device-code')) {
        final chatGptIdx = list.indexWhere((m) => m.id == 'chat-gpt');
        if (chatGptIdx >= 0) {
          list.insert(chatGptIdx + 1, _codexDeviceCodeFallback);
        } else {
          list.add(_codexDeviceCodeFallback);
        }
      }
      return list;
    }

    if (widget.adapter.providerKind == AgentProviderKind.codex) {
      return const [
        AuthMethod(
          id: 'chat-gpt',
          name: 'ChatGPT Subscription (OAuth)',
          description:
              'Sign in with your ChatGPT Plus / Pro account in the browser.',
        ),
        _codexDeviceCodeFallback,
        AuthMethod(
          id: 'api-key',
          name: 'OpenAI API Key',
          description:
              'Use a pay-as-you-go OPENAI_API_KEY from your environment or input.',
        ),
      ];
    }

    return [
      AuthMethod(
        id: 'default',
        name: 'Sign in with ${widget.adapter.name}',
        description: 'Authenticate via ACP.',
      ),
    ];
  }

  AuthMethod get _selectedMethod => _methods.firstWhere(
    (m) => m.id == _selectedId,
    orElse: () => _methods.first,
  );

  bool get _isAlreadySignedIn =>
      widget.agentRegistry.detectionFor(widget.adapter.id)?.authStatus ==
      AgentAuthStatus.signedIn;

  @override
  void dispose() {
    _cancelInFlight?.call();
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _continue({String? overrideMethodId}) async {
    final targetId = overrideMethodId ?? _selectedId;
    final method = _methods.firstWhere(
      (m) => m.id == targetId,
      orElse: () => _selectedMethod,
    );

    Map<String, Object?>? meta;
    if (method.isApiKey) {
      final key = _apiKeyController.text.trim();
      if (key.isNotEmpty) {
        meta = <String, Object?>{
          'api-key': <String, Object?>{'apiKey': key},
        };
      }
    }

    // If the user explicitly opened Sign-in while already signed in and picked
    // an OAuth method, sign out first so the agent actually launches a fresh
    // browser sign-in instead of silently reusing the existing session.
    final shouldLogoutFirst = _isAlreadySignedIn && !method.isApiKey;

    setState(() {
      _selectedId = targetId;
      _running = true;
      _error = null;
      _urlPrompt = null;
      _copiedCode = false;
      _copiedLink = false;
    });

    final err = await widget.agentRegistry.runAuthenticate(
      agentId: widget.adapter.id,
      methodId: targetId,
      meta: meta,
      logoutFirst: shouldLogoutFirst,
      workingDirectory: widget.workingDirectory,
      onRegisterCancel: (cancel) => _cancelInFlight = cancel,
      onUrlPrompt: (req) {
        if (!mounted) return;
        setState(() => _urlPrompt = req);
      },
    );
    _cancelInFlight = null;
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _running = false;
        _urlPrompt = null;
        _error = err;
      });
    }
  }

  String? get _deviceCodeFallbackMethodId {
    if (_selectedId == 'chat-gpt' &&
        _methods.any((m) => m.id == 'chat-gpt-device-code')) {
      return 'chat-gpt-device-code';
    }
    if (_selectedId == GrokAgentAdapter.browserAuthMethodId &&
        _methods.any((m) => m.id == GrokAgentAdapter.deviceAuthMethodId)) {
      return GrokAgentAdapter.deviceAuthMethodId;
    }
    return null;
  }

  Future<void> _switchToDeviceCode() async {
    final fallbackId = _deviceCodeFallbackMethodId;
    if (fallbackId == null) return;
    _cancelInFlight?.call();
    _cancelInFlight = null;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (!mounted) return;
    await _continue(overrideMethodId: fallbackId);
  }

  void _cancelOrClose() {
    if (_running) {
      _cancelInFlight?.call();
      _cancelInFlight = null;
      return;
    }
    Navigator.of(context).pop();
  }

  Future<void> _signOutOnly() async {
    setState(() {
      _signingOut = true;
      _error = null;
    });
    final err = await widget.agentRegistry.runLogout(
      agentId: widget.adapter.id,
      workingDirectory: widget.workingDirectory,
    );
    if (!mounted) return;
    setState(() {
      _signingOut = false;
      _error = err;
    });
  }

  static String? _extractDeviceCode(String message, {String? url}) {
    final match = RegExp(
      r'code[:\s]+([A-Z0-9]{3,}(?:-[A-Z0-9]{3,})+)',
      caseSensitive: false,
    ).firstMatch(message);
    if (match != null) return match.group(1)?.toUpperCase();
    if (url != null && url.isNotEmpty) {
      final parsed = Uri.tryParse(url);
      final q = parsed?.queryParameters['user_code']?.trim();
      if (q != null && q.isNotEmpty) return q.toUpperCase();
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tier = widget.agentRegistry.tierLabelFor(widget.adapter.id);
    final signedIn = _isAlreadySignedIn;
    final fallbackId = _deviceCodeFallbackMethodId;
    final fallbackMethod = fallbackId == null
        ? null
        : _methods.where((m) => m.id == fallbackId).firstOrNull;
    final canFallbackToDeviceCode =
        _running && _urlPrompt == null && fallbackMethod != null;

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 448),
        child: Container(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.75),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: context.isDark ? 0.45 : 0.16,
                ),
                offset: const Offset(0, 16),
                blurRadius: 36,
                spreadRadius: -6,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: colors.bgElevated,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Center(
                      child: ProviderIcon(
                        kind: widget.adapter.providerKind,
                        size: 18,
                        branded: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Sign in to ${widget.adapter.name}',
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 14,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Choose an authentication method',
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: _cancelOrClose,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          PolyglotIcons.close,
                          size: 15,
                          color: colors.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ),

              if (signedIn && !_running) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: colors.statusOk,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          tier != null && tier.isNotEmpty
                              ? 'Currently signed in ($tier)'
                              : 'Currently signed in',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11.5,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _QuietDialogChip(
                        label: _signingOut ? 'Signing out…' : 'Sign out',
                        onTap: _signingOut ? null : _signOutOnly,
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 14),
              for (var i = 0; i < _methods.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                _NeutralAuthOptionCard(
                  method: _methods[i],
                  selected: _methods[i].id == _selectedId,
                  onTap: _running
                      ? null
                      : () => setState(() {
                          _selectedId = _methods[i].id;
                          _error = null;
                        }),
                ),
              ],

              // Inline masked API key field when an API Key method is chosen
              if (_selectedMethod.isApiKey && !_running) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: colors.borderSubtle.withValues(alpha: 0.7),
                    ),
                  ),
                  child: TextField(
                    controller: _apiKeyController,
                    obscureText: true,
                    style: PolyglotTypography.mono(
                      colors.textPrimary,
                      size: 12,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText:
                          'Paste API key (or leave blank to use environment variable)',
                      hintStyle: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                    onSubmitted: (_) => unawaited(_continue()),
                  ),
                ),
              ],

              // Live URL / Device-code verification card (from ACP elicitation)
              if (_urlPrompt != null) ...[
                const SizedBox(height: 12),
                _buildUrlVerificationCard(colors, _urlPrompt!),
              ] else if (_running) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.7,
                              color: colors.accentPrimary,
                            ),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              _selectedMethod.isApiKey
                                  ? 'Verifying API key…'
                                  : 'Opening your default browser to complete sign-in…',
                              style: PolyglotTypography.uiLabel(
                                colors.textSecondary,
                                size: 11.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (canFallbackToDeviceCode) ...[
                        const SizedBox(height: 8),
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => unawaited(_switchToDeviceCode()),
                            child: Text(
                              'Browser didn’t open? Switch to ${fallbackMethod.name} →',
                              style: PolyglotTypography.uiLabel(
                                colors.accentPrimary,
                                size: 11.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],

              if (_error != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.statusDanger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _error!,
                    style: PolyglotTypography.uiLabel(
                      colors.statusDanger,
                      size: 11.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: _cancelOrClose,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgElevated,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'Cancel',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  MouseRegion(
                    cursor: _running
                        ? SystemMouseCursors.basic
                        : SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: _running ? null : () => unawaited(_continue()),
                      child: AnimatedOpacity(
                        duration: PolyglotMotion.fast(context),
                        opacity: _running ? 0.65 : 1.0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: colors.accentPrimary,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            _running ? 'Waiting…' : 'Continue →',
                            style: PolyglotTypography.uiLabel(
                              colors.accentOnPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUrlVerificationCard(
    PolyglotColors colors,
    ElicitationRequest req,
  ) {
    final code = _extractDeviceCode(req.message, url: req.url);
    final url = req.url ?? '';
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: colors.accentPrimary.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.7,
                  color: colors.accentPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Complete sign-in in your browser',
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (code != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: colors.bgSubtle,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Text(
                    code,
                    style: PolyglotTypography.mono(
                      colors.textPrimary,
                      size: 16,
                      weight: FontWeight.w600,
                    ).copyWith(letterSpacing: 1.5),
                  ),
                  const Spacer(),
                  _QuietDialogChip(
                    label: _copiedCode ? 'Copied' : 'Copy code',
                    onTap: () {
                      unawaited(Clipboard.setData(ClipboardData(text: code)));
                      setState(() => _copiedCode = true);
                    },
                  ),
                ],
              ),
            ),
          ] else if (req.message.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              req.message.trim(),
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 11.5,
              ),
            ),
          ],
          if (url.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                _QuietDialogChip(
                  label: 'Open in browser',
                  icon: PolyglotIcons.openInNew,
                  accent: true,
                  onTap: () => unawaited(PlatformBrowser.openUrl(url)),
                ),
                const SizedBox(width: 8),
                _QuietDialogChip(
                  label: _copiedLink ? 'Link copied' : 'Copy link',
                  onTap: () {
                    unawaited(Clipboard.setData(ClipboardData(text: url)));
                    setState(() => _copiedLink = true);
                  },
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

final class _QuietDialogChip extends StatefulWidget {
  const _QuietDialogChip({
    required this.label,
    required this.onTap,
    this.icon,
    this.accent = false,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool accent;

  @override
  State<_QuietDialogChip> createState() => _QuietDialogChipState();
}

final class _QuietDialogChipState extends State<_QuietDialogChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onTap != null;
    final fg = widget.accent ? colors.accentPrimary : colors.textSecondary;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: widget.accent
                ? colors.bgAccentSubtle.withValues(
                    alpha: _hovered ? 0.95 : 0.72,
                  )
                : (_hovered ? colors.bgHover : colors.bgSubtle),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 12.5, color: fg),
                const SizedBox(width: 5),
              ],
              Text(
                widget.label,
                style: PolyglotTypography.uiLabel(
                  fg,
                  size: 11,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _NeutralAuthOptionCard extends StatelessWidget {
  const _NeutralAuthOptionCard({
    required this.method,
    required this.selected,
    required this.onTap,
  });

  final AuthMethod method;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(10),
            border: selected
                ? Border.all(
                    color: colors.accentPrimary.withValues(alpha: 0.78),
                    width: 1.2,
                  )
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: selected
                          ? colors.accentPrimary
                          : Colors.transparent,
                      border: selected
                          ? null
                          : Border.all(
                              color: colors.textMuted.withValues(alpha: 0.7),
                              width: 1.4,
                            ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      method.name,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: selected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              if (method.description != null &&
                  method.description!.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  method.description!,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
