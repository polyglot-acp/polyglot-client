import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../services/command_registry.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';

/// Floating `⌘K` / `Ctrl+K` command palette backed by [CommandRegistry], with
/// calibrated entrance/exit motion, keyboard scroll tracking, and focus return.
final class CommandPaletteOverlay extends StatefulWidget {
  const CommandPaletteOverlay({
    super.key,
    required this.isOpen,
    required this.registry,
    required this.onDismiss,
  });

  final bool isOpen;
  final CommandRegistry registry;
  final void Function({required bool restoreFocus}) onDismiss;

  @override
  State<CommandPaletteOverlay> createState() => _CommandPaletteOverlayState();
}

final class _CommandPaletteOverlayState extends State<CommandPaletteOverlay>
    with SingleTickerProviderStateMixin {
  static const double _rowHeight = 36.0;

  late final AnimationController _animController;
  final TextEditingController _queryController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final ScrollController _listController = ScrollController();

  int _selectedIndex = 0;
  bool _ignoreHoverUntilMove = false;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 145),
      reverseDuration: const Duration(milliseconds: 110),
    );
    _animController.addStatusListener((_) {
      if (mounted) setState(() {});
    });
    if (widget.isOpen) {
      _animController.value = 1.0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.isOpen) _focusNode.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(covariant CommandPaletteOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isOpen && !oldWidget.isOpen) {
      _queryController.clear();
      _selectedIndex = 0;
      _ignoreHoverUntilMove = false;
      if (_listController.hasClients) {
        _listController.jumpTo(0);
      }
      if (MediaQuery.disableAnimationsOf(context)) {
        _animController.value = 1.0;
      } else {
        unawaited(_animController.forward(from: 0));
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.isOpen) _focusNode.requestFocus();
      });
    } else if (!widget.isOpen && oldWidget.isOpen) {
      _focusNode.unfocus();
      if (MediaQuery.disableAnimationsOf(context)) {
        _animController.value = 0.0;
      } else {
        unawaited(_animController.reverse());
      }
    }
  }

  @override
  void dispose() {
    _animController.dispose();
    _queryController.dispose();
    _focusNode.dispose();
    _listController.dispose();
    super.dispose();
  }

  void _ensureRowVisible(int index) {
    if (!_listController.hasClients) return;
    const listPadding = 8.0;
    final pos = _listController.position;
    final rowTop = listPadding + index * _rowHeight;
    final rowBottom = rowTop + _rowHeight;
    if (index == 0) {
      _listController.jumpTo(0.0);
    } else if (rowTop < pos.pixels + listPadding) {
      _listController.jumpTo((rowTop - listPadding).clamp(0.0, pos.maxScrollExtent));
    } else if (rowBottom > pos.pixels + pos.viewportDimension - listPadding) {
      final target = (rowBottom + listPadding - pos.viewportDimension).clamp(
        0.0,
        pos.maxScrollExtent,
      );
      _listController.jumpTo(target);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final isKeyDown = event is KeyDownEvent;
    final isKeyRepeat = event is KeyRepeatEvent;
    if (!widget.isOpen || (!isKeyDown && !isKeyRepeat)) {
      return KeyEventResult.ignored;
    }
    final items = widget.registry.search(_queryController.text);

    if (isKeyDown && event.logicalKey == LogicalKeyboardKey.escape) {
      widget.onDismiss(restoreFocus: true);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown && items.isNotEmpty) {
      final next = (_selectedIndex + 1) % items.length;
      setState(() {
        _selectedIndex = next;
        _ignoreHoverUntilMove = true;
      });
      _ensureRowVisible(next);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp && items.isNotEmpty) {
      final next = (_selectedIndex - 1 + items.length) % items.length;
      setState(() {
        _selectedIndex = next;
        _ignoreHoverUntilMove = true;
      });
      _ensureRowVisible(next);
      return KeyEventResult.handled;
    }
    if (isKeyDown &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        items.isNotEmpty) {
      final target = items[_selectedIndex.clamp(0, items.length - 1)];
      _runCommand(target);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _runCommand(AppCommand command) {
    widget.onDismiss(restoreFocus: !command.opensModal);
    unawaited(Future<void>.sync(command.execute));
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isOpen && _animController.isDismissed) {
      return const SizedBox.shrink();
    }

    final colors = context.colors;
    final curved = CurvedAnimation(
      parent: _animController,
      curve: PolyglotMotion.easeOut,
      reverseCurve: Curves.easeInCubic,
    );

    return ExcludeFocus(
      excluding: !widget.isOpen,
      child: IgnorePointer(
        ignoring: !widget.isOpen,
        child: Focus(
          onKeyEvent: _handleKeyEvent,
          child: AnimatedBuilder(
            animation: curved,
            builder: (context, child) {
              final t = curved.value;
              return Material(
                color: Colors.black.withValues(
                  alpha: (context.isDark ? 0.45 : 0.18) * t,
                ),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => widget.onDismiss(restoreFocus: true),
                  child: Align(
                    alignment: const Alignment(0, -0.45),
                    child: Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, -8 * (1 - t)),
                        child: Transform.scale(
                          scale: 0.97 + (0.03 * t),
                          child: child,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
            child: GestureDetector(
              onTap: () {}, // Prevent tap-through dismissal inside dialog
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 500,
                  maxHeight: 420,
                ),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 24),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: colors.borderStrong),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.36),
                        offset: const Offset(0, 18),
                        blurRadius: 42,
                        spreadRadius: -4,
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              PolyglotIcons.search,
                              size: 16,
                              color: colors.accentPrimary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _queryController,
                                focusNode: _focusNode,
                                onChanged: (_) {
                                  setState(() => _selectedIndex = 0);
                                  if (_listController.hasClients &&
                                      _listController.offset > 0) {
                                    _listController.jumpTo(0.0);
                                  }
                                },
                                style: PolyglotTypography.body(
                                  colors.textPrimary,
                                  size: 13.5,
                                ),
                                decoration: InputDecoration(
                                  isDense: true,
                                  border: InputBorder.none,
                                  contentPadding: EdgeInsets.zero,
                                  hintText:
                                      'Type a command, action, or workspace…',
                                  hintStyle: PolyglotTypography.body(
                                    colors.textMuted,
                                    size: 13.5,
                                  ),
                                ),
                              ),
                            ),
                            const KbdBadge(label: 'Esc'),
                          ],
                        ),
                      ),
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: colors.borderSubtle,
                      ),
                      Flexible(
                        child: ListenableBuilder(
                          listenable: widget.registry,
                          builder: (context, _) {
                            final results = widget.registry.search(
                              _queryController.text,
                            );
                            if (results.isEmpty) {
                              return Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  'No matching commands.',
                                  style: PolyglotTypography.uiLabel(
                                    colors.textMuted,
                                    size: 12.5,
                                    weight: FontWeight.w400,
                                  ),
                                ),
                              );
                            }
                            final clamped = _selectedIndex.clamp(
                              0,
                              results.length - 1,
                            );
                            return ListView.builder(
                              controller: _listController,
                              shrinkWrap: true,
                              itemExtent: _rowHeight,
                              padding: const EdgeInsets.all(8),
                              itemCount: results.length,
                              itemBuilder: (context, index) {
                                final cmd = results[index];
                                final selected = index == clamped;
                                return MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  onHover: (_) {
                                    if (_ignoreHoverUntilMove) {
                                      _ignoreHoverUntilMove = false;
                                    }
                                    if (_selectedIndex != index) {
                                      setState(() => _selectedIndex = index);
                                    }
                                  },
                                  onEnter: (_) {
                                    if (!_ignoreHoverUntilMove &&
                                        _selectedIndex != index) {
                                      setState(() => _selectedIndex = index);
                                    }
                                  },
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => _runCommand(cmd),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                      alignment: Alignment.centerLeft,
                                      decoration: BoxDecoration(
                                        color: selected
                                            ? colors.bgAccentSubtle
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(7),
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.baseline,
                                              textBaseline:
                                                  TextBaseline.alphabetic,
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    cmd.title,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style:
                                                        PolyglotTypography.uiLabel(
                                                          selected
                                                              ? colors
                                                                    .textPrimary
                                                              : colors
                                                                    .textSecondary,
                                                          size: 13,
                                                          weight: selected
                                                              ? FontWeight.w500
                                                              : FontWeight.w400,
                                                        ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Text(
                                                  cmd.category,
                                                  style:
                                                      PolyglotTypography.uiLabel(
                                                        colors.textMuted,
                                                        size: 11,
                                                        weight: FontWeight.w400,
                                                      ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          if (cmd.shortcut != null)
                                            KbdBadge(
                                              label:
                                                  cmd.shortcut!.platformLabel,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
