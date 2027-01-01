import 'package:acp/acp.dart';

/// Normalized configuration slots exposed across heterogeneous ACP agents.
///
/// Origin: ADR 0010 / PLG-3 — pure value model shared by `agent_ports.dart`
/// and `agent_adapter.dart` without introducing an import cycle.
enum AgentConfigSlot {
  model,
  thoughtLevel,
  speed,
  mode,
  collaborationMode,
}

/// Cached, schema-driven capability snapshot for one ACP agent provider.
///
/// Origin: ADR 0010 / PLG-3 — standalone domain value model persisted in SQLite
/// (`agent_capabilities_cache`) so Polyglot renders exact models, effort scales,
/// modes, and slash commands immediately on launch at `~0%` idle CPU before
/// spawning any child process.
final class AgentCapabilityProfile {
  const AgentCapabilityProfile({
    required this.agentId,
    this.agentName,
    this.agentVersion,
    this.tierLabel,
    this.capabilities = const AgentCapabilities(),
    this.configOptions = const [],
    this.thoughtLevelByModel = const {},
    this.authMethods = const [],
    this.commands = const [],
    this.updatedAt,
  });

  factory AgentCapabilityProfile.fromJson(Map<String, Object?> json) {
    final capsRaw = json['capabilities'];
    final caps = capsRaw is Map<Object?, Object?>
        ? AgentCapabilities.fromJson(capsRaw.cast<String, Object?>())
        : const AgentCapabilities();

    final cfgRaw = json['configOptions'];
    final cfg = cfgRaw is List<Object?>
        ? cfgRaw
              .whereType<Map<Object?, Object?>>()
              .map((m) => ConfigOption.fromJson(m.cast<String, Object?>()))
              .toList(growable: false)
        : const <ConfigOption>[];

    final thoughtMapRaw = json['thoughtLevelByModel'];
    final thoughtMap = <String, ConfigOption?>{};
    if (thoughtMapRaw is Map<Object?, Object?>) {
      for (final entry in thoughtMapRaw.entries) {
        final key = entry.key;
        if (key is! String || key.isEmpty) continue;
        final val = entry.value;
        if (val == null) {
          thoughtMap[key] = null;
        } else if (val is Map<Object?, Object?>) {
          thoughtMap[key] = ConfigOption.fromJson(val.cast<String, Object?>());
        }
      }
    }

    final authRaw = json['authMethods'];
    final auth = authRaw is List<Object?>
        ? authRaw
              .whereType<Map<Object?, Object?>>()
              .map((m) => AuthMethod.fromJson(m.cast<String, Object?>()))
              .toList(growable: false)
        : const <AuthMethod>[];

    final cmdsRaw = json['commands'];
    final cmds = cmdsRaw is List<Object?>
        ? cmdsRaw
              .whereType<Map<Object?, Object?>>()
              .map((m) => AvailableCommand.fromJson(m.cast<String, Object?>()))
              .toList(growable: false)
        : const <AvailableCommand>[];

    final updatedMs = json['updatedAtMs'];
    return AgentCapabilityProfile(
      agentId: (json['agentId'] as String?) ?? '',
      agentName: json['agentName'] as String?,
      agentVersion: json['agentVersion'] as String?,
      tierLabel: json['tierLabel'] as String?,
      capabilities: caps,
      configOptions: List<ConfigOption>.unmodifiable(cfg),
      thoughtLevelByModel: Map<String, ConfigOption?>.unmodifiable(thoughtMap),
      authMethods: List<AuthMethod>.unmodifiable(auth),
      commands: List<AvailableCommand>.unmodifiable(cmds),
      updatedAt: updatedMs is int
          ? DateTime.fromMillisecondsSinceEpoch(updatedMs)
          : null,
    );
  }

  final String agentId;
  final String? agentName;
  final String? agentVersion;
  final String? tierLabel;
  final AgentCapabilities capabilities;
  final List<ConfigOption> configOptions;

  /// Per-model reasoning/thinking-level schema discovered from live ACP
  /// responses. An explicit `null` value for a model key means that model
  /// advertises no reasoning effort control (e.g. orchestrator models).
  final Map<String, ConfigOption?> thoughtLevelByModel;
  final List<AuthMethod> authMethods;
  final List<AvailableCommand> commands;
  final DateTime? updatedAt;

  /// Resolves a normalized [AgentConfigSlot] against raw ACP [options].
  static ConfigOption? findOptionForSlot(
    List<ConfigOption> options,
    AgentConfigSlot slot,
  ) {
    for (final opt in options) {
      final cat = opt.category?.toLowerCase().trim() ?? '';
      final id = opt.id.toLowerCase().trim();
      final matches = switch (slot) {
        AgentConfigSlot.model => cat == 'model' || id == 'model',
        AgentConfigSlot.thoughtLevel =>
          cat == 'thought_level' ||
              id == 'thought_level' ||
              id == 'reasoning_effort' ||
              id == 'thinking_level',
        AgentConfigSlot.speed =>
          cat == 'speed' ||
              id == 'fast-mode' ||
              id == 'fast_mode' ||
              id == 'speed',
        AgentConfigSlot.mode => cat == 'mode' || id == 'mode',
        AgentConfigSlot.collaborationMode =>
          cat == 'collaboration_mode' ||
              id == 'collaboration_mode' ||
              cat == '_collaboration_mode',
      };
      if (matches) return opt;
    }
    return null;
  }

  ConfigOption? optionForSlot(AgentConfigSlot slot) =>
      findOptionForSlot(configOptions, slot);

  /// Whether [thoughtLevelByModel] has an explicit entry (including `null`) for
  /// [modelId].
  bool hasThoughtLevelMetadataForModel(String? modelId) =>
      modelId != null && thoughtLevelByModel.containsKey(modelId);

  /// Resolves the reasoning/thinking-level [ConfigOption] bound to [modelId].
  ///
  /// Returns the model-specific option (or `null` when that model explicitly
  /// has no reasoning levels) if known, falling back to the provider-level
  /// slot only for unprobed models.
  ConfigOption? thoughtLevelForModel(String? modelId) {
    if (modelId != null && thoughtLevelByModel.containsKey(modelId)) {
      return thoughtLevelByModel[modelId];
    }
    return optionForSlot(AgentConfigSlot.thoughtLevel);
  }

  /// Returns [configOptions] projected for [modelId], updating the `model`
  /// selection and swapping/removing the `thoughtLevel` option to match the
  /// model's bound reasoning scale.
  List<ConfigOption> configOptionsForModel(String? modelId) {
    if (configOptions.isEmpty) return configOptions;
    final modelOpt = optionForSlot(AgentConfigSlot.model);
    final effectiveModelId =
        (modelId != null &&
            modelOpt != null &&
            modelOpt.options.any((c) => c.value == modelId))
        ? modelId
        : (modelId ?? modelOpt?.currentValue);
    final boundThought = thoughtLevelForModel(effectiveModelId);
    final existingThought = optionForSlot(AgentConfigSlot.thoughtLevel);

    final result = <ConfigOption>[];
    var insertedThought = false;
    for (final opt in configOptions) {
      if (modelOpt != null &&
          opt.id == modelOpt.id &&
          effectiveModelId != null) {
        if (opt.options.any((c) => c.value == effectiveModelId)) {
          result.add(opt.copyWith(currentValue: effectiveModelId));
        } else {
          result.add(opt);
        }
      } else if (existingThought != null && opt.id == existingThought.id) {
        if (boundThought != null) {
          result.add(boundThought);
          insertedThought = true;
        }
      } else {
        result.add(opt);
      }
    }
    if (!insertedThought && boundThought != null) {
      final modelIdx = modelOpt == null
          ? -1
          : result.indexWhere((o) => o.id == modelOpt.id);
      if (modelIdx >= 0) {
        result.insert(modelIdx + 1, boundThought);
      } else {
        result.add(boundThought);
      }
    }
    return List<ConfigOption>.unmodifiable(result);
  }

  int get modelCount =>
      optionForSlot(AgentConfigSlot.model)?.options.length ?? 0;

  int get effortLevelCount =>
      optionForSlot(AgentConfigSlot.thoughtLevel)?.options.length ?? 0;

  bool get hasSpeedMode => optionForSlot(AgentConfigSlot.speed) != null;

  bool get hasCollaborationMode =>
      optionForSlot(AgentConfigSlot.collaborationMode) != null;

  AgentCapabilityProfile copyWith({
    String? agentName,
    String? agentVersion,
    String? tierLabel,
    AgentCapabilities? capabilities,
    List<ConfigOption>? configOptions,
    Map<String, ConfigOption?>? thoughtLevelByModel,
    List<AuthMethod>? authMethods,
    List<AvailableCommand>? commands,
    DateTime? updatedAt,
  }) => AgentCapabilityProfile(
    agentId: agentId,
    agentName: agentName ?? this.agentName,
    agentVersion: agentVersion ?? this.agentVersion,
    tierLabel: tierLabel ?? this.tierLabel,
    capabilities: capabilities ?? this.capabilities,
    configOptions: configOptions ?? this.configOptions,
    thoughtLevelByModel: thoughtLevelByModel ?? this.thoughtLevelByModel,
    authMethods: authMethods ?? this.authMethods,
    commands: commands ?? this.commands,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'agentId': agentId,
    'agentName': ?agentName,
    'agentVersion': ?agentVersion,
    'tierLabel': ?tierLabel,
    'capabilities': capabilities.toJson(),
    'configOptions': configOptions
        .map((o) => o.toJson())
        .toList(growable: false),
    if (thoughtLevelByModel.isNotEmpty)
      'thoughtLevelByModel': <String, Object?>{
        for (final entry in thoughtLevelByModel.entries)
          entry.key: entry.value?.toJson(),
      },
    'authMethods': authMethods.map((a) => a.toJson()).toList(growable: false),
    'commands': commands.map((c) => c.toJson()).toList(growable: false),
    if (updatedAt != null) 'updatedAtMs': updatedAt!.millisecondsSinceEpoch,
  };
}
