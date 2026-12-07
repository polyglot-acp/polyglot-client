import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../session/user_question.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';

/// Border-diet interactive Question / Form Elicitation card docked directly
/// above the Composer whenever an agent asks structured questions (Antigravity
/// `ask_question` or ACP/Codex `elicitation/create` `form`/`url`).
final class QuestionPromptCard extends StatefulWidget {
  const QuestionPromptCard({
    super.key,
    required this.prompt,
    required this.onSubmit,
    required this.onDismiss,
    this.onDecline,
  });

  final PendingQuestionPrompt prompt;
  final ValueChanged<Map<String, UserQuestionAnswer>> onSubmit;
  final VoidCallback onDismiss;
  final VoidCallback? onDecline;

  @override
  State<QuestionPromptCard> createState() => _QuestionPromptCardState();
}

final class _QuestionPromptCardState extends State<QuestionPromptCard> {
  int _activeIndex = 0;
  final Map<String, Set<String>> _selectedByQuestion = {};
  final Map<String, bool> _otherEnabledByQuestion = {};
  final Map<String, TextEditingController> _otherControllers = {};
  final Map<String, FocusNode> _otherFocusNodes = {};

  @override
  void initState() {
    super.initState();
    _syncControllers();
  }

  @override
  void didUpdateWidget(covariant QuestionPromptCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.prompt.id != widget.prompt.id ||
        oldWidget.prompt.mode != widget.prompt.mode) {
      _disposeControllers();
      _selectedByQuestion.clear();
      _otherEnabledByQuestion.clear();
      _activeIndex = 0;
    }
    _syncControllers();
    if (widget.prompt.questions.isNotEmpty &&
        _activeIndex >= widget.prompt.questions.length) {
      _activeIndex = widget.prompt.questions.length - 1;
    }
  }

  TextEditingController _controllerFor(String questionId) =>
      _otherControllers.putIfAbsent(
        questionId,
        () => TextEditingController()..addListener(_onTextChanged),
      );

  FocusNode _focusNodeFor(String questionId) => _otherFocusNodes.putIfAbsent(
    questionId,
    () => FocusNode()..addListener(_onTextChanged),
  );

  void _syncControllers() {
    for (final q in widget.prompt.questions) {
      _controllerFor(q.id);
      _focusNodeFor(q.id);
      if (q.options.isEmpty) {
        _otherEnabledByQuestion[q.id] = true;
      }
    }
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  void _disposeControllers() {
    for (final c in _otherControllers.values) {
      c
        ..removeListener(_onTextChanged)
        ..dispose();
    }
    _otherControllers.clear();
    for (final f in _otherFocusNodes.values) {
      f
        ..removeListener(_onTextChanged)
        ..dispose();
    }
    _otherFocusNodes.clear();
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  UserQuestionAnswer _answerFor(UserQuestionItem q) {
    final selected = _selectedByQuestion[q.id]?.toList(growable: false) ??
        const <String>[];
    final otherActive = q.options.isEmpty || (_otherEnabledByQuestion[q.id] ?? false);
    final custom = otherActive ? _otherControllers[q.id]?.text.trim() : null;
    return UserQuestionAnswer(
      selectedValues: selected,
      customText: (custom != null && custom.isNotEmpty) ? custom : null,
    );
  }

  bool _isQuestionAnswered(UserQuestionItem q) => _answerFor(q).isNotEmpty;

  bool get _hasAnyAnswer =>
      widget.prompt.isUrlPrompt ||
      widget.prompt.questions.any(_isQuestionAnswered);

  Map<String, UserQuestionAnswer> _collectAllAnswers() => {
    for (final q in widget.prompt.questions) q.id: _answerFor(q),
  };

  void _toggleOption(UserQuestionItem q, UserQuestionOption opt) {
    setState(() {
      final set = _selectedByQuestion.putIfAbsent(q.id, () => <String>{});
      if (q.isMultiSelect) {
        if (!set.remove(opt.value)) {
          set.add(opt.value);
        }
      } else {
        set
          ..clear()
          ..add(opt.value);
        _otherEnabledByQuestion[q.id] = false;
      }
    });
  }

  void _toggleOther(UserQuestionItem q) {
    setState(() {
      final next = !(_otherEnabledByQuestion[q.id] ?? false);
      _otherEnabledByQuestion[q.id] = next;
      if (next && !q.isMultiSelect) {
        _selectedByQuestion[q.id]?.clear();
      }
      if (next) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _otherFocusNodes[q.id]?.requestFocus();
        });
      }
    });
  }

  void _handlePrimaryAction() {
    if (widget.prompt.isUrlPrompt) {
      widget.onSubmit(const {});
      return;
    }
    final questions = widget.prompt.questions;
    if (_activeIndex < questions.length - 1) {
      setState(() => _activeIndex++);
      return;
    }
    if (_hasAnyAnswer) {
      widget.onSubmit(_collectAllAnswers());
    }
  }

  bool get _isAnyInputComposing => _otherControllers.values.any((c) {
    final comp = c.value.composing;
    return comp.isValid && !comp.isCollapsed;
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final questions = widget.prompt.questions;
    final isMultiStep = questions.length > 1;
    final currentQuestion = questions.isNotEmpty
        ? questions[_activeIndex.clamp(0, questions.length - 1)]
        : null;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          // CJK IME safety: let Esc close the OS candidate list without
          // dismissing the question prompt card.
          if (_isAnyInputComposing) return;
          widget.onDismiss();
        },
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: colors.bgElevated,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(
                alpha: context.isDark ? 0.38 : 0.10,
              ),
              offset: const Offset(0, 8),
              blurRadius: 24,
              spreadRadius: -4,
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Quiet 2px accent top signal edge (matches ApprovalBar border-diet language)
            Container(
              height: 2,
              color: colors.accentPrimary.withValues(alpha: 0.85),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 14, 13),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Header row
                  Row(
                    children: [
                      Icon(
                        widget.prompt.isUrlPrompt
                            ? PolyglotIcons.openInNew
                            : Icons.help_outline_rounded,
                        size: 14.5,
                        color: colors.accentPrimary,
                      ),
                      const SizedBox(width: 7),
                      Text(
                        widget.prompt.isUrlPrompt
                            ? l10n.questionActionRequired
                            : (isMultiStep
                                  ? l10n.questionStepTitle(
                                      _activeIndex + 1,
                                      questions.length,
                                    )
                                  : l10n.questionTitle),
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12,
                          weight: FontWeight.w600,
                        ),
                      ),
                      if (isMultiStep) ...[
                        const SizedBox(width: 10),
                        for (var i = 0; i < questions.length; i++) ...[
                          if (i > 0) const SizedBox(width: 4),
                          _StepChip(
                            index: i,
                            active: i == _activeIndex,
                            answered: _isQuestionAnswered(questions[i]),
                            onTap: () => setState(() => _activeIndex = i),
                          ),
                        ],
                      ],
                      const Spacer(),
                      Tooltip(
                        message: l10n.approvalCancelEsc,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: widget.onDismiss,
                            child: Padding(
                              padding: const EdgeInsets.all(3),
                              child: Icon(
                                PolyglotIcons.close,
                                size: 14.5,
                                color: colors.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Body
                  if (widget.prompt.isUrlPrompt)
                    _buildUrlBody(colors)
                  else if (currentQuestion != null)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 270),
                      child: SingleChildScrollView(
                        child: _buildQuestionBody(colors, currentQuestion),
                      ),
                    ),

                  const SizedBox(height: 12),
                  // Footer controls
                  Row(
                    children: [
                      if (isMultiStep && _activeIndex > 0)
                        _FooterButton(
                          label: '← Back',
                          onTap: () => setState(() => _activeIndex--),
                        )
                      else
                        Expanded(
                          child: Text(
                            widget.prompt.isUrlPrompt
                                ? 'Opens in your default browser'
                                : (currentQuestion?.options.isEmpty == true
                                      ? 'Type your answer · Enter to send'
                                      : (currentQuestion?.isMultiSelect == true
                                            ? 'Select one or more options'
                                            : 'Pick an option or type your own answer')),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textMuted,
                              size: 11,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ),
                      if (isMultiStep && _activeIndex > 0) const Spacer(),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: widget.prompt.isUrlPrompt
                            ? 'Cancel opening link'
                            : 'Decline to answer and let the agent continue',
                        child: _FooterButton(
                          label: widget.prompt.isUrlPrompt
                              ? l10n.commonCancel
                              : l10n.commonDecline,
                          onTap: widget.onDecline ?? widget.onDismiss,
                        ),
                      ),
                      const SizedBox(width: 8),
                      _FooterButton(
                        label: widget.prompt.isUrlPrompt
                            ? 'Open in browser →'
                            : (_activeIndex < questions.length - 1
                                  ? 'Next →'
                                  : (isMultiStep
                                        ? 'Send answers →'
                                        : 'Send answer →')),
                        primary: true,
                        enabled:
                            _activeIndex < questions.length - 1 || _hasAnyAnswer,
                        onTap: _handlePrimaryAction,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUrlBody(PolyglotColors colors) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (widget.prompt.message != null &&
          widget.prompt.message!.isNotEmpty) ...[
        Text(
          widget.prompt.message!,
          style: PolyglotTypography.uiLabel(
            colors.textPrimary,
            size: 13,
            weight: FontWeight.w500,
          ).copyWith(height: 1.4),
        ),
        const SizedBox(height: 8),
      ],
      if (widget.prompt.url != null && widget.prompt.url!.isNotEmpty)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            widget.prompt.url!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(colors.textSecondary, size: 11),
          ),
        ),
    ],
  );

  Widget _buildQuestionBody(PolyglotColors colors, UserQuestionItem q) {
    final selected = _selectedByQuestion[q.id] ?? const <String>{};
    final otherActive =
        q.options.isEmpty || (_otherEnabledByQuestion[q.id] ?? false);
    final controller = _controllerFor(q.id);
    final focusNode = _focusNodeFor(q.id);

    final headerText = q.header?.trim();
    final isShortTag =
        headerText != null && headerText.isNotEmpty && headerText.length <= 32;
    final isLongDescription =
        headerText != null && headerText.length > 32;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isShortTag) ...[
          Text(
            headerText.toUpperCase(),
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 10,
              weight: FontWeight.w600,
            ).copyWith(letterSpacing: 0.7),
          ),
          const SizedBox(height: 4),
        ],
        Text(
          q.question,
          style: PolyglotTypography.uiLabel(
            colors.textPrimary,
            size: 13.5,
            weight: FontWeight.w600,
          ).copyWith(height: 1.4),
        ),
        if (isLongDescription) ...[
          const SizedBox(height: 3),
          Text(
            headerText,
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 11.5,
              weight: FontWeight.w400,
            ).copyWith(height: 1.35),
          ),
        ],
        const SizedBox(height: 10),
        for (var i = 0; i < q.options.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          _OptionRow(
            index: i + 1,
            option: q.options[i],
            selected: selected.contains(q.options[i].value),
            multiSelect: q.isMultiSelect,
            onTap: () => _toggleOption(q, q.options[i]),
          ),
        ],
        if (q.allowOther || q.options.isEmpty) ...[
          if (q.options.isNotEmpty) const SizedBox(height: 6),
          _OtherOptionRow(
            index: q.options.isNotEmpty ? q.options.length + 1 : null,
            active: otherActive,
            multiSelect: q.isMultiSelect,
            isSecret: q.isSecret,
            placeholder: q.customPlaceholder,
            controller: controller,
            focusNode: focusNode,
            onToggle: q.options.isNotEmpty ? () => _toggleOther(q) : null,
            onSubmitted: _handlePrimaryAction,
          ),
        ],
      ],
    );
  }
}

final class _StepChip extends StatelessWidget {
  const _StepChip({
    required this.index,
    required this.active,
    required this.answered,
    required this.onTap,
  });

  final int index;
  final bool active;
  final bool answered;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: active
                ? colors.bgAccentSubtle
                : (answered
                      ? colors.statusOkSubtle.withValues(alpha: 0.7)
                      : colors.bgSubtle),
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${index + 1}',
                style: PolyglotTypography.mono(
                  active
                      ? colors.accentPrimary
                      : (answered ? colors.statusOk : colors.textMuted),
                  size: 10.5,
                  weight: active ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
              if (answered && !active) ...[
                const SizedBox(width: 3),
                Icon(PolyglotIcons.check, size: 10, color: colors.statusOk),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _OptionRow extends StatefulWidget {
  const _OptionRow({
    required this.index,
    required this.option,
    required this.selected,
    required this.multiSelect,
    required this.onTap,
  });

  final int index;
  final UserQuestionOption option;
  final bool selected;
  final bool multiSelect;
  final VoidCallback onTap;

  @override
  State<_OptionRow> createState() => _OptionRowState();
}

final class _OptionRowState extends State<_OptionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: widget.selected
                ? colors.bgAccentSubtle.withValues(alpha: isDark ? 0.65 : 0.85)
                : (_hovered
                      ? colors.bgHover.withValues(alpha: 0.78)
                      : colors.bgSubtle.withValues(alpha: 0.78)),
            borderRadius: BorderRadius.circular(9),
            border: widget.selected
                ? Border.all(
                    color: colors.accentPrimary.withValues(alpha: 0.62),
                  )
                : Border.all(color: colors.accentPrimary.withValues(alpha: 0.0)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Selector glyph (radio or checkbox)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Container(
                  width: 15,
                  height: 15,
                  decoration: BoxDecoration(
                    shape: widget.multiSelect
                        ? BoxShape.rectangle
                        : BoxShape.circle,
                    borderRadius: widget.multiSelect
                        ? BorderRadius.circular(4)
                        : null,
                    color: widget.selected
                        ? colors.accentPrimary
                        : Colors.transparent,
                    border: widget.selected
                        ? null
                        : Border.all(
                            color: colors.textMuted.withValues(alpha: 0.65),
                            width: 1.4,
                          ),
                  ),
                  child: widget.selected
                      ? Center(
                          child: widget.multiSelect
                              ? Icon(
                                  PolyglotIcons.check,
                                  size: 11,
                                  color: colors.accentOnPrimary,
                                )
                              : Container(
                                  width: 5,
                                  height: 5,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: colors.accentOnPrimary,
                                  ),
                                ),
                        )
                      : null,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            widget.option.label,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 12.5,
                              weight: widget.selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ).copyWith(height: 1.35),
                          ),
                        ),
                        if (widget.option.isRecommended) ...[
                          const SizedBox(width: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: colors.bgAccentSubtle,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              'Recommended',
                              style: PolyglotTypography.uiLabel(
                                colors.accentPrimary,
                                size: 10,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (widget.option.description != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        widget.option.description!,
                        style: PolyglotTypography.uiLabel(
                          colors.textSecondary,
                          size: 11.5,
                          weight: FontWeight.w400,
                        ).copyWith(height: 1.35),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Text(
                  '${widget.index}',
                  style: PolyglotTypography.mono(
                    colors.textMuted.withValues(alpha: 0.7),
                    size: 10.5,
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

final class _OtherOptionRow extends StatefulWidget {
  const _OtherOptionRow({
    required this.index,
    required this.active,
    required this.multiSelect,
    required this.isSecret,
    this.placeholder,
    required this.controller,
    required this.focusNode,
    required this.onToggle,
    required this.onSubmitted,
  });

  final int? index;
  final bool active;
  final bool multiSelect;
  final bool isSecret;
  final String? placeholder;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback? onToggle;
  final VoidCallback onSubmitted;

  @override
  State<_OtherOptionRow> createState() => _OtherOptionRowState();
}

final class _OtherOptionRowState extends State<_OtherOptionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final showSelector = widget.onToggle != null;
    final focused = widget.focusNode.hasFocus;

    // Standalone free-text question (no multiple-choice options): render ONE
    // clean tonal input box with a subtle focus border (no nested frame).
    if (!showSelector) {
      return AnimatedContainer(
        duration: PolyglotMotion.fast(context),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: colors.bgSubtle.withValues(alpha: isDark ? 0.85 : 0.92),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: focused
                ? colors.accentPrimary.withValues(alpha: 0.65)
                : colors.borderSubtle.withValues(alpha: 0.65),
          ),
        ),
        child: TextField(
          controller: widget.controller,
          focusNode: widget.focusNode,
          obscureText: widget.isSecret,
          minLines: 1,
          maxLines: 3,
          style: PolyglotTypography.uiLabel(
            colors.textPrimary,
            size: 12.5,
            weight: FontWeight.w400,
          ).copyWith(height: 1.4),
          decoration: InputDecoration(
            isDense: true,
            border: InputBorder.none,
            contentPadding: EdgeInsets.zero,
            hintText: widget.placeholder ?? 'Type your answer…',
            hintStyle: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 12.5,
              weight: FontWeight.w400,
            ),
          ),
          onSubmitted: (_) => widget.onSubmitted(),
        ),
      );
    }

    // Inline "Other…" choice beneath multiple-choice options: matches OptionRow
    // geometry cleanly with the borderless TextField inline on the same row.
    return MouseRegion(
      cursor: widget.active ? SystemMouseCursors.text : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (!widget.active) {
            widget.onToggle?.call();
          } else {
            widget.focusNode.requestFocus();
          }
        },
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: widget.active
                ? colors.bgAccentSubtle.withValues(alpha: isDark ? 0.52 : 0.72)
                : (_hovered
                      ? colors.bgHover.withValues(alpha: 0.78)
                      : colors.bgSubtle.withValues(alpha: 0.78)),
            borderRadius: BorderRadius.circular(9),
            border: widget.active
                ? Border.all(
                    color: colors.accentPrimary.withValues(
                      alpha: focused ? 0.75 : 0.55,
                    ),
                  )
                : Border.all(color: colors.accentPrimary.withValues(alpha: 0.0)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onToggle,
                child: Container(
                  width: 15,
                  height: 15,
                  decoration: BoxDecoration(
                    shape: widget.multiSelect
                        ? BoxShape.rectangle
                        : BoxShape.circle,
                    borderRadius: widget.multiSelect
                        ? BorderRadius.circular(4)
                        : null,
                    color: widget.active
                        ? colors.accentPrimary
                        : Colors.transparent,
                    border: widget.active
                        ? null
                        : Border.all(
                            color: colors.textMuted.withValues(alpha: 0.65),
                            width: 1.4,
                          ),
                  ),
                  child: widget.active
                      ? Center(
                          child: widget.multiSelect
                              ? Icon(
                                  PolyglotIcons.check,
                                  size: 11,
                                  color: colors.accentOnPrimary,
                                )
                              : Container(
                                  width: 5,
                                  height: 5,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: colors.accentOnPrimary,
                                  ),
                                ),
                        )
                      : null,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: widget.active
                    ? TextField(
                        controller: widget.controller,
                        focusNode: widget.focusNode,
                        obscureText: widget.isSecret,
                        minLines: 1,
                        maxLines: 3,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12.5,
                          weight: FontWeight.w500,
                        ).copyWith(height: 1.35),
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                          hintText:
                              widget.placeholder ?? 'Type your own answer…',
                          hintStyle: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 12.5,
                            weight: FontWeight.w400,
                          ),
                        ),
                        onSubmitted: (_) => widget.onSubmitted(),
                      )
                    : Text(
                        widget.placeholder != null
                            ? 'Other — ${widget.placeholder}'
                            : 'Other — type your own answer…',
                        style: PolyglotTypography.uiLabel(
                          colors.textSecondary,
                          size: 12.5,
                          weight: FontWeight.w500,
                        ),
                      ),
              ),
              if (widget.index != null) ...[
                const SizedBox(width: 8),
                Text(
                  '${widget.index}',
                  style: PolyglotTypography.mono(
                    colors.textMuted.withValues(alpha: 0.7),
                    size: 10.5,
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

final class _FooterButton extends StatefulWidget {
  const _FooterButton({
    required this.label,
    required this.onTap,
    this.primary = false,
    this.enabled = true,
  });

  final String label;
  final VoidCallback onTap;
  final bool primary;
  final bool enabled;

  @override
  State<_FooterButton> createState() => _FooterButtonState();
}

final class _FooterButtonState extends State<_FooterButton> {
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
        child: AnimatedOpacity(
          duration: PolyglotMotion.fast(context),
          opacity: widget.enabled ? 1.0 : 0.45,
          child: AnimatedContainer(
            duration: PolyglotMotion.fast(context),
            padding: EdgeInsets.symmetric(
              horizontal: widget.primary ? 13 : 10,
              vertical: 6.5,
            ),
            decoration: BoxDecoration(
              color: widget.primary
                  ? colors.accentPrimary
                  : (_hovered ? colors.bgHover : colors.bgSubtle),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              widget.label,
              style: PolyglotTypography.uiLabel(
                widget.primary ? colors.accentOnPrimary : colors.textSecondary,
                size: 11.5,
                weight: widget.primary ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
