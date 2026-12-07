import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_registry.dart';
import '../../../services/app_settings.dart';
import '../../design/aerospace_icons.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/provider_icon.dart';

/// User selection returned from [ForkReviewDialog].
final class ForkReviewRequest {
  const ForkReviewRequest({
    required this.agentId,
    required this.modelId,
    required this.thoughtLevel,
    required this.modeId,
    required this.prompt,
    required this.includeSummary,
    required this.includeDiffs,
    required this.includeTerminal,
    this.switchInThread = false,
  });

  final String agentId;
  final String? modelId;
  final String? thoughtLevel;
  final String? modeId;
  final String prompt;
  final bool includeSummary;
  final bool includeDiffs;
  final bool includeTerminal;
  final bool switchInThread;
}

/// Compact 1-click `Fork & Review` dialog (`03E` spec) with:
/// - Remembered default reviewer provider + model + effort + options
/// - Clean structured scrollable model list (zero tag-cloud clustering) &
///   separated lunar effort control
/// - Editable review prompt pre-populated with a sensible default (and optional
///   1-click `Save default` / `Reset`)
/// - Progressive disclosure: `▸ Options` collapsed by default for instant launch
final class ForkReviewDialog extends StatefulWidget {
  const ForkReviewDialog({
    super.key,
    required this.agentRegistry,
    required this.settingsService,
    required this.sourceAgentId,
    required this.diffCount,
    this.sourceTitle = 'Session',
  });

  final AgentRegistry agentRegistry;
  final SettingsService settingsService;
  final String sourceAgentId;
  final String sourceTitle;
  final int diffCount;

  static String buildDefaultPrompt(String sourceTitle) {
    final title = sourceTitle.trim().isEmpty ? 'Session' : sourceTitle.trim();
    return 'Review the work from "$title" for correctness, edge cases, regressions, and architectural clarity.';
  }

  static Future<ForkReviewRequest?> show(
    BuildContext context, {
    required AgentRegistry agentRegistry,
    required SettingsService settingsService,
    required String sourceAgentId,
    required int diffCount,
    String sourceTitle = 'Session',
  }) => showGeneralDialog<ForkReviewRequest>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss Fork & Review',
    barrierColor: Colors.black.withValues(alpha: 0.36),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => ForkReviewDialog(
      agentRegistry: agentRegistry,
      settingsService: settingsService,
      sourceAgentId: sourceAgentId,
      sourceTitle: sourceTitle,
      diffCount: diffCount,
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
  State<ForkReviewDialog> createState() => _ForkReviewDialogState();
}

final class _ForkReviewDialogState extends State<ForkReviewDialog> {
  late String _agentId;
  String? _modelId;
  String? _thoughtLevel;
  late String _modeId;
  late bool _includeSummary;
  late bool _includeDiffs;
  late bool _includeTerminal;
  bool _optionsExpanded = false;
  bool _pickerExpanded = false;

  late final TextEditingController _promptController;
  final FocusNode _promptFocusNode = FocusNode();
  bool _promptFocused = false;
  bool _savedPromptToast = false;

  String get _builtInDefaultPrompt =>
      ForkReviewDialog.buildDefaultPrompt(widget.sourceTitle);

  String get _effectiveDefaultPrompt {
    final saved = widget.settingsService.settings.preferredReviewPrompt;
    if (saved == null || saved.trim().isEmpty) return _builtInDefaultPrompt;
    final title = widget.sourceTitle.trim().isEmpty
        ? 'Session'
        : widget.sourceTitle.trim();
    return saved.replaceAll('{title}', title);
  }

  @override
  void initState() {
    super.initState();
    final s = widget.settingsService.settings;
    // Prefer remembered reviewer; otherwise pick an alternate provider cleanly
    // (e.g. if source is Antigravity, default reviewer to Codex!).
    final adapters = widget.agentRegistry.adapters;
    final savedAgent = s.preferredReviewAgentId;
    if (savedAgent != null && adapters.any((a) => a.id == savedAgent)) {
      _agentId = savedAgent;
    } else {
      final alternate = adapters
          .where((a) => a.id != widget.sourceAgentId)
          .firstOrNull;
      _agentId = alternate?.id ?? adapters.first.id;
    }

    _modeId = s.preferredReviewModeId;
    _includeSummary = s.preferredReviewIncludeSummary;
    _includeDiffs = s.preferredReviewIncludeDiffs;
    _includeTerminal = s.preferredReviewIncludeTerminal;
    _syncModelAndEffortForAgent(
      preferredModel: s.preferredReviewModelId,
      preferredEffort: s.preferredReviewThoughtLevel,
    );

    _promptController = TextEditingController(text: _effectiveDefaultPrompt)
      ..addListener(_onPromptChanged);
    _promptFocusNode.addListener(_onPromptFocusChanged);
    widget.agentRegistry.addListener(_onRegistryChanged);
  }

  void _onRegistryChanged() {
    if (!mounted) return;
    final caps = widget.agentRegistry.capabilitiesFor(_agentId);
    final boundEff = caps?.thoughtLevelForModel(_modelId);
    setState(() {
      if (boundEff == null || boundEff.options.isEmpty) {
        _thoughtLevel = null;
      } else if (_thoughtLevel == null ||
          !boundEff.options.any((o) => o.value == _thoughtLevel)) {
        _thoughtLevel = boundEff.currentValue;
      }
    });
  }

  @override
  void dispose() {
    widget.agentRegistry.removeListener(_onRegistryChanged);
    _promptController
      ..removeListener(_onPromptChanged)
      ..dispose();
    _promptFocusNode
      ..removeListener(_onPromptFocusChanged)
      ..dispose();
    super.dispose();
  }

  void _onPromptChanged() {
    if (mounted) {
      setState(() => _savedPromptToast = false);
    }
  }

  void _onPromptFocusChanged() {
    if (mounted && _promptFocused != _promptFocusNode.hasFocus) {
      setState(() => _promptFocused = _promptFocusNode.hasFocus);
    }
  }

  void _syncModelAndEffortForAgent({
    String? preferredModel,
    String? preferredEffort,
  }) {
    final caps = widget.agentRegistry.capabilitiesFor(_agentId);
    final modelOpt = caps?.optionForSlot(AgentConfigSlot.model);
    if (modelOpt != null && modelOpt.options.isNotEmpty) {
      _modelId =
          (preferredModel != null &&
              modelOpt.options.any((o) => o.value == preferredModel))
          ? preferredModel
          : modelOpt.currentValue;
    } else {
      _modelId = null;
    }

    final effOpt = caps?.thoughtLevelForModel(_modelId);
    if (effOpt != null && effOpt.options.isNotEmpty) {
      _thoughtLevel =
          (preferredEffort != null &&
              effOpt.options.any((o) => o.value == preferredEffort))
          ? preferredEffort
          : effOpt.currentValue;
    } else {
      _thoughtLevel = null;
    }
    if (caps == null || !caps.hasThoughtLevelMetadataForModel(_modelId)) {
      unawaited(widget.agentRegistry.probeModelThoughtLevels(_agentId));
    }
  }

  void _savePrefs() {
    unawaited(
      widget.settingsService.saveReviewPreferences(
        agentId: _agentId,
        modelId: _modelId,
        thoughtLevel: _thoughtLevel,
        modeId: _modeId,
        includeSummary: _includeSummary,
        includeDiffs: _includeDiffs,
        includeTerminal: _includeTerminal,
      ),
    );
  }

  Future<void> _saveCurrentPromptAsDefault() async {
    final text = _promptController.text.trim();
    if (text.isEmpty || text == _builtInDefaultPrompt) {
      await widget.settingsService.saveReviewPreferences(
        clearPromptTemplate: true,
      );
    } else {
      // Preserve `{title}` placeholder if the current session title appears verbatim
      final title = widget.sourceTitle.trim();
      final template = (title.isNotEmpty && text.contains('"$title"'))
          ? text.replaceAll('"$title"', '"{title}"')
          : text;
      await widget.settingsService.saveReviewPreferences(
        promptTemplate: template,
      );
    }
    if (mounted) setState(() => _savedPromptToast = true);
  }

  void _resetPromptToDefault() {
    _promptController.text = _builtInDefaultPrompt;
    _promptController.selection = TextSelection.collapsed(
      offset: _promptController.text.length,
    );
    unawaited(
      widget.settingsService.saveReviewPreferences(clearPromptTemplate: true),
    );
  }

  void _submit({bool switchInThread = false}) {
    _savePrefs();
    final trimmed = _promptController.text.trim();
    Navigator.of(context).pop(
      ForkReviewRequest(
        agentId: _agentId,
        modelId: _modelId,
        thoughtLevel: _thoughtLevel,
        modeId: _modeId,
        prompt: trimmed.isNotEmpty ? trimmed : _builtInDefaultPrompt,
        includeSummary: _includeSummary,
        includeDiffs: _includeDiffs,
        includeTerminal: _includeTerminal,
        switchInThread: switchInThread,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final adapter =
        widget.agentRegistry.adapterById(_agentId) ??
        widget.agentRegistry.defaultAdapter;
    final caps = widget.agentRegistry.capabilitiesFor(_agentId);
    final modelOpt = caps?.optionForSlot(AgentConfigSlot.model);
    final effOpt = caps?.thoughtLevelForModel(_modelId);
    final modeOpt = caps?.optionForSlot(AgentConfigSlot.mode);

    final modelLabel = _labelFor(modelOpt, _modelId) ?? adapter.name;
    final effLabel = _labelFor(effOpt, _thoughtLevel);
    final modeLabel = _labelFor(modeOpt, _modeId) ?? 'Read-only';

    final summaryParts = <String>[modeLabel];
    if (_includeSummary && _includeDiffs && widget.diffCount > 0) {
      summaryParts.add(
        'Summary + ${widget.diffCount} ${widget.diffCount == 1 ? 'diff' : 'diffs'}',
      );
    } else if (_includeSummary) {
      summaryParts.add('Summary');
    } else if (_includeDiffs && widget.diffCount > 0) {
      summaryParts.add('${widget.diffCount} diffs');
    }

    final currentPrompt = _promptController.text.trim();
    final isModifiedFromSaved = currentPrompt != _effectiveDefaultPrompt.trim();
    final isDifferentFromBuiltIn = currentPrompt != _builtInDefaultPrompt.trim();

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 492, maxHeight: 680),
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.75),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: context.isDark ? 0.48 : 0.16,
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
              // Pinned Header
              Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: colors.bgElevated,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Center(
                      child: ForkBranchGlyph(
                        color: colors.textPrimary,
                        size: 14,
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Text(
                    'Fork & Review',
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 13.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgElevated,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      'Saved default',
                      style: PolyglotTypography.mono(
                        colors.textMuted,
                        size: 10,
                      ),
                    ),
                  ),
                  const Spacer(),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () => Navigator.of(context).pop(),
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
              const SizedBox(height: 14),

              // Scrollable body (so header & Start Review footer never clip)
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [

                // Reviewer summary bar — click to expand structured Provider/Model/Effort picker
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: () =>
                        setState(() => _pickerExpanded = !_pickerExpanded),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgElevated,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                ProviderIcon(
                                  kind: adapter.providerKind,
                                  size: 14.5,
                                  branded: true,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  adapter.name,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textSecondary,
                                    size: 12,
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  child: Text(
                                    '·',
                                    style: PolyglotTypography.uiLabel(
                                      colors.textMuted,
                                      size: 12,
                                    ),
                                  ),
                                ),
                                Flexible(
                                  child: Text(
                                    modelLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.uiLabel(
                                      colors.textPrimary,
                                      size: 12.5,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (effLabel != null && effOpt != null) ...[
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                    ),
                                    child: Text(
                                      '·',
                                      style: PolyglotTypography.uiLabel(
                                        colors.textMuted,
                                        size: 12,
                                      ),
                                    ),
                                  ),
                                  LunarPhaseIcon(
                                    phase: lunarPhaseForOption(
                                      effOpt.options,
                                      _thoughtLevel ?? effOpt.currentValue,
                                    ),
                                    size: 13,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    effLabel,
                                    style: PolyglotTypography.uiLabel(
                                      colors.textSecondary,
                                      size: 12,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          AnimatedRotation(
                            turns: _pickerExpanded ? 0.5 : 0.0,
                            duration: PolyglotMotion.fast(context),
                            child: Icon(
                              PolyglotIcons.chevronDown,
                              size: 15,
                              color: colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // Inline structured Provider + Scrollable Model List + Effort chooser
                if (_pickerExpanded) ...[
                  const SizedBox(height: 12),
                  _buildProviderModelPicker(colors, modelOpt, effOpt),
                ],
                const SizedBox(height: 12),

                // Editable Review Prompt (pre-filled with default, customizable in 1 click)
                Row(
                  children: [
                    Text(
                      'REVIEW PROMPT',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 10,
                        weight: FontWeight.w600,
                      ).copyWith(letterSpacing: 0.65),
                    ),
                    const Spacer(),
                    if (_savedPromptToast)
                      Text(
                        'Saved as default',
                        style: PolyglotTypography.uiLabel(
                          colors.statusOk,
                          size: 10.5,
                          weight: FontWeight.w500,
                        ),
                      )
                    else ...[
                      if (isModifiedFromSaved && currentPrompt.isNotEmpty) ...[
                        _TinyInlineAction(
                          label: 'Save as default',
                          accented: true,
                          onTap: () => unawaited(_saveCurrentPromptAsDefault()),
                        ),
                        if (isDifferentFromBuiltIn) const SizedBox(width: 10),
                      ],
                      if (isDifferentFromBuiltIn)
                        _TinyInlineAction(
                          label: 'Reset',
                          onTap: _resetPromptToDefault,
                        ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Focus(
                  onKeyEvent: (_, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.enter) {
                      final primary = Platform.isMacOS
                          ? HardwareKeyboard.instance.isMetaPressed
                          : HardwareKeyboard.instance.isControlPressed;
                      if (primary) {
                        _submit();
                        return KeyEventResult.handled;
                      }
                    }
                    return KeyEventResult.ignored;
                  },
                  child: AnimatedContainer(
                    duration: PolyglotMotion.fast(context),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgCanvas.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: _promptFocused
                            ? colors.accentPrimary.withValues(alpha: 0.5)
                            : colors.accentPrimary.withValues(alpha: 0.0),
                      ),
                    ),
                    child: TextField(
                      controller: _promptController,
                      focusNode: _promptFocusNode,
                      minLines: 2,
                      maxLines: 4,
                      style: PolyglotTypography.body(
                        colors.textPrimary,
                        size: 12.5,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                        hintText: 'Customize review instructions…',
                        hintStyle: PolyglotTypography.body(
                          colors.textMuted,
                          size: 12.5,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),

                // Progressive Disclosure Options Row (collapsed by default!)
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: () =>
                        setState(() => _optionsExpanded = !_optionsExpanded),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgCanvas.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          AnimatedRotation(
                            turns: _optionsExpanded ? 0.25 : 0.0,
                            duration: PolyglotMotion.fast(context),
                            child: Icon(
                              PolyglotIcons.chevronRight,
                              size: 14,
                              color: colors.textMuted,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            'Options',
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11.5,
                              weight: FontWeight.w500,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            summaryParts.join(' · '),
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                if (_optionsExpanded) ...[
                  const SizedBox(height: 10),
                  _buildExpandedOptions(colors, modeOpt),
                ],
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 14),
              // Pinned Footer — instant 1-click launch!
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => _submit(switchInThread: true),
                        child: Text(
                          'Switch in thread instead',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11.5,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () => _submit(switchInThread: false),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: colors.accentPrimary,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'Start Review →',
                          style: PolyglotTypography.uiLabel(
                            colors.accentOnPrimary,
                            size: 12,
                            weight: FontWeight.w600,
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

  Widget _buildProviderModelPicker(
    PolyglotColors colors,
    ConfigOption? modelOpt,
    ConfigOption? effOpt,
  ) {
    final adapters = widget.agentRegistry.adapters;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Segmented borderless provider bar
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: colors.bgCanvas,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            children: [
              for (final a in adapters)
                Expanded(
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        setState(() {
                          _agentId = a.id;
                          _syncModelAndEffortForAgent();
                        });
                        _savePrefs();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: a.id == _agentId
                              ? colors.bgElevated
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            ProviderIcon(
                              kind: a.providerKind,
                              size: 12,
                              color: a.id == _agentId
                                  ? colors.textPrimary
                                  : colors.textMuted,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                a.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.uiLabel(
                                  a.id == _agentId
                                      ? colors.textPrimary
                                      : colors.textMuted,
                                  size: 11.5,
                                  weight: a.id == _agentId
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),

        // Clean structured scrollable model list (no dense tag-cloud pill wall!)
        if (modelOpt != null && modelOpt.options.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'MODEL',
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 10,
              weight: FontWeight.w600,
            ).copyWith(letterSpacing: 0.65),
          ),
          const SizedBox(height: 6),
          Container(
            constraints: const BoxConstraints(maxHeight: 148),
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: colors.bgCanvas,
              borderRadius: BorderRadius.circular(9),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final choice in modelOpt.options)
                    _ModelListRow(
                      label: choice.name,
                      selected: choice.value == _modelId,
                      onTap: () {
                        final caps = widget.agentRegistry.capabilitiesFor(
                          _agentId,
                        );
                        setState(() {
                          _modelId = choice.value;
                          final boundEff = caps?.thoughtLevelForModel(
                            choice.value,
                          );
                          if (boundEff == null || boundEff.options.isEmpty) {
                            _thoughtLevel = null;
                          } else if (_thoughtLevel == null ||
                              !boundEff.options.any(
                                (o) => o.value == _thoughtLevel,
                              )) {
                            _thoughtLevel = boundEff.currentValue;
                          }
                        });
                        if (caps == null ||
                            !caps.hasThoughtLevelMetadataForModel(
                              choice.value,
                            )) {
                          unawaited(
                            widget.agentRegistry.probeModelThoughtLevels(
                              _agentId,
                            ),
                          );
                        }
                        _savePrefs();
                      },
                    ),
                ],
              ),
            ),
          ),
        ],

        // Separated Effort selector
        if (effOpt != null && effOpt.options.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'EFFORT',
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 10,
              weight: FontWeight.w600,
            ).copyWith(letterSpacing: 0.65),
          ),
          const SizedBox(height: 6),
          if (effOpt.options.length <= 4)
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: colors.bgCanvas,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Row(
                children: [
                  for (final choice in effOpt.options)
                    Expanded(
                      child: _EffortSegmentButton(
                        label: choice.name,
                        phase: lunarPhaseForOption(
                          effOpt.options,
                          choice.value,
                        ),
                        selected: choice.value == _thoughtLevel,
                        onTap: () {
                          setState(() => _thoughtLevel = choice.value);
                          _savePrefs();
                        },
                      ),
                    ),
                ],
              ),
            )
          else
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: colors.bgCanvas,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final choice in effOpt.options)
                    _SelectablePill(
                      label: choice.name,
                      leading: LunarPhaseIcon(
                        phase: lunarPhaseForOption(
                          effOpt.options,
                          choice.value,
                        ),
                        size: 12,
                      ),
                      selected: choice.value == _thoughtLevel,
                      onTap: () {
                        setState(() => _thoughtLevel = choice.value);
                        _savePrefs();
                      },
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildExpandedOptions(PolyglotColors colors, ConfigOption? modeOpt) {
    final modes = modeOpt?.options ?? const <ConfigOptionChoice>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (modes.isNotEmpty) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final m in modes)
                _SelectablePill(
                  label: m.name,
                  selected: m.value == _modeId,
                  onTap: () {
                    setState(() => _modeId = m.value);
                    _savePrefs();
                  },
                ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        _CheckRow(
          label: 'Condensed turn summary',
          checked: _includeSummary,
          onToggle: () {
            setState(() => _includeSummary = !_includeSummary);
            _savePrefs();
          },
        ),
        const SizedBox(height: 6),
        _CheckRow(
          label: widget.diffCount > 0
              ? 'Workspace diffs (${widget.diffCount})'
              : 'Workspace diffs',
          checked: _includeDiffs,
          onToggle: () {
            setState(() => _includeDiffs = !_includeDiffs);
            _savePrefs();
          },
        ),
        const SizedBox(height: 6),
        _CheckRow(
          label: 'Include raw terminal output',
          checked: _includeTerminal,
          onToggle: () {
            setState(() => _includeTerminal = !_includeTerminal);
            _savePrefs();
          },
        ),
      ],
    );
  }

  static String? _labelFor(ConfigOption? opt, String? value) {
    if (opt == null || value == null) return null;
    for (final c in opt.options) {
      if (c.value == value) return c.name;
    }
    return null;
  }
}

final class _ModelListRow extends StatefulWidget {
  const _ModelListRow({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_ModelListRow> createState() => _ModelListRowState();
}

final class _ModelListRowState extends State<_ModelListRow> {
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
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: widget.selected
                ? colors.bgElevated
                : _hovered
                ? colors.bgElevated.withValues(alpha: 0.55)
                : colors.bgElevated.withValues(alpha: 0.0),
            borderRadius: BorderRadius.circular(6.5),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    widget.selected
                        ? colors.textPrimary
                        : _hovered
                        ? colors.textPrimary
                        : colors.textSecondary,
                    size: 12,
                    weight: widget.selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              if (widget.selected) ...[
                const SizedBox(width: 8),
                Icon(PolyglotIcons.check, size: 14, color: colors.accentPrimary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _EffortSegmentButton extends StatefulWidget {
  const _EffortSegmentButton({
    required this.label,
    required this.phase,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final double phase;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_EffortSegmentButton> createState() => _EffortSegmentButtonState();
}

final class _EffortSegmentButtonState extends State<_EffortSegmentButton> {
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
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          decoration: BoxDecoration(
            color: widget.selected
                ? colors.bgElevated
                : _hovered
                ? colors.bgElevated.withValues(alpha: 0.45)
                : colors.bgElevated.withValues(alpha: 0.0),
            borderRadius: BorderRadius.circular(6.5),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              LunarPhaseIcon(phase: widget.phase, size: 12),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    widget.selected ? colors.textPrimary : colors.textSecondary,
                    size: 11.5,
                    weight: widget.selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _TinyInlineAction extends StatefulWidget {
  const _TinyInlineAction({
    required this.label,
    required this.onTap,
    this.accented = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool accented;

  @override
  State<_TinyInlineAction> createState() => _TinyInlineActionState();
}

final class _TinyInlineActionState extends State<_TinyInlineAction> {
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
        child: Text(
          widget.label,
          style: PolyglotTypography.uiLabel(
            widget.accented
                ? colors.accentPrimary
                : _hovered
                ? colors.textPrimary
                : colors.textMuted,
            size: 10.5,
            weight: widget.accented ? FontWeight.w500 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

final class _SelectablePill extends StatelessWidget {
  const _SelectablePill({
    required this.label,
    required this.selected,
    required this.onTap,
    this.leading,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? colors.bgElevated : Colors.transparent,
            borderRadius: BorderRadius.circular(6.5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: 5)],
              Text(
                label,
                style: PolyglotTypography.uiLabel(
                  selected ? colors.textPrimary : colors.textSecondary,
                  size: 11.5,
                  weight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _CheckRow extends StatelessWidget {
  const _CheckRow({
    required this.label,
    required this.checked,
    required this.onToggle,
  });

  final String label;
  final bool checked;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onToggle,
        child: Row(
          children: [
            Container(
              width: 15,
              height: 15,
              decoration: BoxDecoration(
                color: checked ? colors.statusOk : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
                border: checked
                    ? null
                    : Border.all(
                        color: colors.textMuted.withValues(alpha: 0.55),
                      ),
              ),
              child: checked
                  ? const Icon(
                      PolyglotIcons.check,
                      size: 11,
                      color: Colors.white,
                    )
                  : null,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                label,
                style: PolyglotTypography.uiLabel(
                  checked ? colors.textPrimary : colors.textMuted,
                  size: 12,
                  weight: FontWeight.w400,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
