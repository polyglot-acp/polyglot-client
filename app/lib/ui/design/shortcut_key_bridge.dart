import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../services/command_registry.dart';

/// Bridges framework-free [ShortcutDescriptor]s in `services/` with Flutter's
/// [LogicalKeyboardKey], [SingleActivator], and live [KeyDownEvent] recording.
abstract final class ShortcutKeyBridge {
  static final Map<String, LogicalKeyboardKey> _keyIdToLogical =
      <String, LogicalKeyboardKey>{
        'a': LogicalKeyboardKey.keyA,
        'b': LogicalKeyboardKey.keyB,
        'c': LogicalKeyboardKey.keyC,
        'd': LogicalKeyboardKey.keyD,
        'e': LogicalKeyboardKey.keyE,
        'f': LogicalKeyboardKey.keyF,
        'g': LogicalKeyboardKey.keyG,
        'h': LogicalKeyboardKey.keyH,
        'i': LogicalKeyboardKey.keyI,
        'j': LogicalKeyboardKey.keyJ,
        'k': LogicalKeyboardKey.keyK,
        'l': LogicalKeyboardKey.keyL,
        'm': LogicalKeyboardKey.keyM,
        'n': LogicalKeyboardKey.keyN,
        'o': LogicalKeyboardKey.keyO,
        'p': LogicalKeyboardKey.keyP,
        'q': LogicalKeyboardKey.keyQ,
        'r': LogicalKeyboardKey.keyR,
        's': LogicalKeyboardKey.keyS,
        't': LogicalKeyboardKey.keyT,
        'u': LogicalKeyboardKey.keyU,
        'v': LogicalKeyboardKey.keyV,
        'w': LogicalKeyboardKey.keyW,
        'x': LogicalKeyboardKey.keyX,
        'y': LogicalKeyboardKey.keyY,
        'z': LogicalKeyboardKey.keyZ,
        '0': LogicalKeyboardKey.digit0,
        '1': LogicalKeyboardKey.digit1,
        '2': LogicalKeyboardKey.digit2,
        '3': LogicalKeyboardKey.digit3,
        '4': LogicalKeyboardKey.digit4,
        '5': LogicalKeyboardKey.digit5,
        '6': LogicalKeyboardKey.digit6,
        '7': LogicalKeyboardKey.digit7,
        '8': LogicalKeyboardKey.digit8,
        '9': LogicalKeyboardKey.digit9,
        ',': LogicalKeyboardKey.comma,
        '.': LogicalKeyboardKey.period,
        '/': LogicalKeyboardKey.slash,
        r'\': LogicalKeyboardKey.backslash,
        ';': LogicalKeyboardKey.semicolon,
        "'": LogicalKeyboardKey.quoteSingle,
        '-': LogicalKeyboardKey.minus,
        '=': LogicalKeyboardKey.equal,
        '[': LogicalKeyboardKey.bracketLeft,
        ']': LogicalKeyboardKey.bracketRight,
        '`': LogicalKeyboardKey.backquote,
        'space': LogicalKeyboardKey.space,
        'enter': LogicalKeyboardKey.enter,
        'escape': LogicalKeyboardKey.escape,
        'tab': LogicalKeyboardKey.tab,
        'backspace': LogicalKeyboardKey.backspace,
        'delete': LogicalKeyboardKey.delete,
        'up': LogicalKeyboardKey.arrowUp,
        'down': LogicalKeyboardKey.arrowDown,
        'left': LogicalKeyboardKey.arrowLeft,
        'right': LogicalKeyboardKey.arrowRight,
        'home': LogicalKeyboardKey.home,
        'end': LogicalKeyboardKey.end,
        'pageup': LogicalKeyboardKey.pageUp,
        'pagedown': LogicalKeyboardKey.pageDown,
        'f1': LogicalKeyboardKey.f1,
        'f2': LogicalKeyboardKey.f2,
        'f3': LogicalKeyboardKey.f3,
        'f4': LogicalKeyboardKey.f4,
        'f5': LogicalKeyboardKey.f5,
        'f6': LogicalKeyboardKey.f6,
        'f7': LogicalKeyboardKey.f7,
        'f8': LogicalKeyboardKey.f8,
        'f9': LogicalKeyboardKey.f9,
        'f10': LogicalKeyboardKey.f10,
        'f11': LogicalKeyboardKey.f11,
        'f12': LogicalKeyboardKey.f12,
      };

  static final Map<LogicalKeyboardKey, String> _logicalToKeyId =
      <LogicalKeyboardKey, String>{
        for (final entry in _keyIdToLogical.entries) entry.value: entry.key,
        LogicalKeyboardKey.numpadEnter: 'enter',
        LogicalKeyboardKey.quote: "'",
      };

  static final Set<LogicalKeyboardKey> _modifierOnlyKeys = <LogicalKeyboardKey>{
    LogicalKeyboardKey.control,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.shift,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.alt,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.meta,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.capsLock,
    LogicalKeyboardKey.numLock,
    LogicalKeyboardKey.scrollLock,
    LogicalKeyboardKey.fn,
  };

  /// Returns `true` if [key] is a standalone modifier key that cannot finalize
  /// a recorded shortcut chord on its own.
  static bool isModifierOnlyKey(LogicalKeyboardKey key) =>
      _modifierOnlyKeys.contains(key);

  /// Resolves a normalized [ShortcutDescriptor.keyId] into a Flutter
  /// [LogicalKeyboardKey], or `null` if unknown.
  static LogicalKeyboardKey? logicalKeyFor(String keyId) =>
      _keyIdToLogical[ShortcutDescriptor.normalizeKeyId(keyId)];

  /// Resolves a Flutter [LogicalKeyboardKey] into a normalized key ID, or
  /// `null` if unsupported or modifier-only.
  static String? keyIdForLogicalKey(LogicalKeyboardKey key) {
    if (isModifierOnlyKey(key)) return null;
    final direct = _logicalToKeyId[key];
    if (direct != null) return direct;
    final label = key.keyLabel.trim().toLowerCase();
    if (label.length == 1 && _keyIdToLogical.containsKey(label)) {
      return label;
    }
    return null;
  }

  /// Converts a [ShortcutDescriptor] into a Flutter [SingleActivator] suitable
  /// for [CallbackShortcuts].
  static SingleActivator? toSingleActivator(
    ShortcutDescriptor descriptor, {
    bool? isMac,
  }) {
    final trigger = logicalKeyFor(descriptor.keyId);
    if (trigger == null) return null;
    final mac = isMac ?? Platform.isMacOS;
    return SingleActivator(
      trigger,
      control: descriptor.effectiveControl(isMac: mac),
      meta: descriptor.effectiveMeta(isMac: mac),
      shift: descriptor.shift,
      alt: descriptor.alt,
    );
  }

  /// Builds a [ShortcutDescriptor] from a live [KeyDownEvent] during shortcut
  /// recording.
  ///
  /// Returns `null` for standalone modifiers or chords lacking a required
  /// command/control/alt modifier (unless the key is a function key `F1`–`F12`).
  static ShortcutDescriptor? descriptorFromKeyEvent(
    KeyEvent event, {
    bool? isMac,
    bool? controlPressed,
    bool? metaPressed,
    bool? shiftPressed,
    bool? altPressed,
    bool requireNonShiftModifier = true,
  }) {
    if (event is! KeyDownEvent) return null;
    final keyId = keyIdForLogicalKey(event.logicalKey);
    if (keyId == null) return null;

    final mac = isMac ?? Platform.isMacOS;
    final ctrl = controlPressed ?? HardwareKeyboard.instance.isControlPressed;
    final meta = metaPressed ?? HardwareKeyboard.instance.isMetaPressed;
    final shift = shiftPressed ?? HardwareKeyboard.instance.isShiftPressed;
    final alt = altPressed ?? HardwareKeyboard.instance.isAltPressed;

    final isFunctionKey = RegExp(r'^f([1-9]|1[0-2])$').hasMatch(keyId);
    if (requireNonShiftModifier && !ctrl && !meta && !alt && !isFunctionKey) {
      return null;
    }

    // Store platform-idiomatic primary shortcuts using `primaryModifier` when
    // only the OS primary modifier is pressed, keeping config portable between
    // Windows (`Ctrl`) and macOS (`⌘`).
    final usesPrimary = (mac && meta && !ctrl) || (!mac && ctrl && !meta);
    return ShortcutDescriptor.fromChord(
      keyId: keyId,
      primaryModifier: usesPrimary,
      control: usesPrimary ? false : ctrl,
      meta: usesPrimary ? false : meta,
      shift: shift,
      alt: alt,
    );
  }
}
