import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Shared pointer telemetry passed to pluggable empty-state backdrop plugins.
final class AtmospherePointerState {
  const AtmospherePointerState({
    this.active = false,
    this.localPosition = Offset.zero,
    this.normalized = Offset.zero,
  });

  static const AtmospherePointerState idle = AtmospherePointerState();

  final bool active;
  final Offset localPosition;
  final Offset normalized;
}

/// Declarative choice item for a plugin-level atmosphere option.
final class AtmospherePluginOptionChoice {
  const AtmospherePluginOptionChoice({
    required this.value,
    required this.labelZh,
    required this.labelEn,
  });

  final String value;
  final String labelZh;
  final String labelEn;
}

/// Declarative configurable option exposed by an [AtmosphereBackdropPlugin].
final class AtmospherePluginOption {
  const AtmospherePluginOption({
    required this.key,
    required this.labelZh,
    required this.labelEn,
    required this.defaultValue,
    required this.choices,
  });

  final String key;
  final String labelZh;
  final String labelEn;
  final String defaultValue;
  final List<AtmospherePluginOptionChoice> choices;
}

/// Render context handed to each registered [AtmosphereBackdropPlugin].
final class AtmosphereRenderContext {
  const AtmosphereRenderContext({
    this.active = true,
    required this.remoteMode,
    required this.reducedMotion,
    required this.pointer,
    this.ambientReveal = false,
    this.options = const <String, String>{},
  });

  final bool active;
  final bool remoteMode;
  final bool reducedMotion;
  final ValueListenable<AtmospherePointerState>? pointer;
  final bool ambientReveal;
  final Map<String, String> options;
}

/// Pluggable empty-state atmosphere backdrop contract mirrored 1:1 with
/// `polyglot-web/src/core/ui/atmosphere/types.ts`.
abstract class AtmosphereBackdropPlugin {
  const AtmosphereBackdropPlugin();

  String get id;
  String get labelZh;
  String get labelEn;
  String get descriptionZh;
  String get descriptionEn;
  List<AtmospherePluginOption> get options => const <AtmospherePluginOption>[];

  Widget build(BuildContext context, AtmosphereRenderContext renderContext);
}

/// Pluggable registry for empty-state atmosphere backdrops.
final class AtmosphereBackdropRegistry {
  AtmosphereBackdropRegistry._();

  static const String defaultPluginId = 'kepler-orbital';

  /// Global registry instance pre-seeded on first access by `atmosphere_backdrop.dart`.
  static final AtmosphereBackdropRegistry instance =
      AtmosphereBackdropRegistry._();

  final Map<String, AtmosphereBackdropPlugin> _plugins =
      <String, AtmosphereBackdropPlugin>{};

  void register(AtmosphereBackdropPlugin plugin) {
    _plugins[plugin.id] = plugin;
  }

  bool unregister(String id) => _plugins.remove(id) != null;

  AtmosphereBackdropPlugin? get(String id) => _plugins[id];

  List<AtmosphereBackdropPlugin> list() =>
      List<AtmosphereBackdropPlugin>.unmodifiable(_plugins.values);

  AtmosphereBackdropPlugin resolve(String? id) {
    if (id != null && _plugins.containsKey(id)) {
      return _plugins[id]!;
    }
    return _plugins[defaultPluginId] ??
        (_plugins.isNotEmpty ? _plugins.values.first : _FallbackNonePlugin());
  }

  /// Creates an isolated registry for unit tests.
  factory AtmosphereBackdropRegistry.createForTest() =>
      AtmosphereBackdropRegistry._();
}

final class _FallbackNonePlugin extends AtmosphereBackdropPlugin {
  @override
  String get id => 'none';
  @override
  String get labelZh => '纯净背景';
  @override
  String get labelEn => 'Clean Canvas';
  @override
  String get descriptionZh => '关闭背景视觉层';
  @override
  String get descriptionEn => 'Disable backdrop layer';

  @override
  Widget build(BuildContext context, AtmosphereRenderContext renderContext) =>
      const SizedBox.shrink();
}
