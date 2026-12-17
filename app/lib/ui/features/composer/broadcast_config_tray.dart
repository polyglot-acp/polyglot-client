import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../infra/hub_protocol.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../design/aerospace_icons.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../settings/settings_primitives.dart';

/// Lightweight context anchor set at the top of the main Composer when forking
/// from any mainline turn or Turn Graph node (ADR 0007 v2 `#10`).
@immutable
final class ComposerForkAnchor {
  const ComposerForkAnchor({
    required this.entryId,
    required this.turnNumber,
    required this.preview,
  });

  final String entryId;
  final int turnNumber;
  final String preview;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComposerForkAnchor &&
          entryId == other.entryId &&
          turnNumber == other.turnNumber &&
          preview == other.preview;

  @override
  int get hashCode => Object.hash(entryId, turnNumber, preview);
}

/// Concrete model option advertised by an available broadcast/fork provider.
@immutable
final class BroadcastModelOption {
  const BroadcastModelOption({
    required this.id,
    required this.name,
    this.description,
  });

  final String id;
  final String name;
  final String? description;
}

/// Installed & ready provider candidate with its available models and per-model
/// reasoning effort scales (ADR 0007 v2 `#5a`, `#5b`).
@immutable
final class BroadcastProviderCandidate {
  const BroadcastProviderCandidate({
    required this.agentId,
    required this.name,
    required this.providerKind,
    this.models = const <BroadcastModelOption>[],
    this.defaultThoughtOption,
    this.thoughtByModel = const <String, ConfigOption?>{},
  });

  final String agentId;
  final String name;
  final AgentProviderKind providerKind;
  final List<BroadcastModelOption> models;
  final ConfigOption? defaultThoughtOption;
  final Map<String, ConfigOption?> thoughtByModel;

  /// Resolves the reasoning effort [ConfigOption] for [modelId], respecting
  /// explicit `null` overrides for models that expose no effort levels.
  ConfigOption? thoughtOptionForModel(String? modelId) {
    final cleanId = modelId?.trim();
    if (cleanId != null &&
        cleanId.isNotEmpty &&
        thoughtByModel.containsKey(cleanId)) {
      return thoughtByModel[cleanId];
    }
    return defaultThoughtOption;
  }

  String resolveModelLabel(String? modelId, String? fallbackModelName) {
    final cleanId = modelId?.trim();
    if (cleanId != null && cleanId.isNotEmpty) {
      for (final m in models) {
        if (m.id == cleanId && m.name.trim().isNotEmpty) {
          return m.name.trim();
        }
      }
    }
    final cleanFallback = fallbackModelName?.trim();
    if (cleanFallback != null && cleanFallback.isNotEmpty) {
      return cleanFallback;
    }
    if (cleanId != null && cleanId.isNotEmpty) return cleanId;
    return name;
  }

  String? resolveEffortLabel(String? modelId, String? thoughtLevel) {
    final cleanLevel = thoughtLevel?.trim();
    if (cleanLevel == null || cleanLevel.isEmpty) return null;
    final opt = thoughtOptionForModel(modelId);
    if (opt != null) {
      for (final c in opt.options) {
        if (c.value == cleanLevel && c.name.trim().isNotEmpty) {
          return c.name.trim();
        }
      }
    }
    return cleanLevel;
  }
}

ConfigOption _hubOptionToAcp(HubRemoteConfigOption raw) => ConfigOption(
  id: raw.id,
  name: raw.name,
  type: 'select',
  currentValue: raw.currentValue,
  category: raw.category,
  description: raw.description,
  options: [
    for (final c in raw.options)
      ConfigOptionChoice(
        value: c.value,
        name: c.name,
        description: c.description,
        group: c.group,
      ),
  ],
);

/// Verifies whether live session [liveModelIds] belong to [agentId] rather than
/// stale cached options left over from a prior provider (ADR 0007 v2 `#7`).
bool liveModelChoicesBelongToProvider({
  required String agentId,
  required Iterable<String> liveModelIds,
  AgentRegistry? agentRegistry,
  List<HubRemoteAgent> remoteAgents = const <HubRemoteAgent>[],
}) {
  final ids = liveModelIds
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet();
  if (ids.isEmpty) return false;

  final activeCachedIds = <String>{};
  final otherCachedIds = <String>{};

  if (remoteAgents.isNotEmpty) {
    HubRemoteAgent? activeRemote;
    for (final agent in remoteAgents) {
      final modelIds = <String>{};
      for (final opt in agent.configOptions) {
        final cat = opt.category?.toLowerCase().trim() ?? '';
        final oid = opt.id.toLowerCase().trim();
        if (cat == 'model' || oid == 'model') {
          for (final c in opt.options) {
            if (c.value.trim().isNotEmpty) modelIds.add(c.value.trim());
          }
          break;
        }
      }
      if (agent.id == agentId) {
        activeRemote = agent;
        activeCachedIds.addAll(modelIds);
      } else {
        otherCachedIds.addAll(modelIds);
      }
    }
    if (activeRemote != null && !activeRemote.installed) {
      return false;
    }
  } else if (agentRegistry != null) {
    final det = agentRegistry.detectionFor(agentId);
    if (det != null && !det.installed) {
      return false;
    }
    for (final adapter in agentRegistry.adapters) {
      final cap = agentRegistry.capabilitiesFor(adapter.id);
      if (cap == null || cap.agentId != adapter.id) continue;
      final opt = cap.optionForSlot(AgentConfigSlot.model);
      final modelIds = opt == null
          ? const <String>[]
          : opt.options.map((c) => c.value.trim()).where((s) => s.isNotEmpty);
      if (adapter.id == agentId) {
        activeCachedIds.addAll(modelIds);
      } else {
        otherCachedIds.addAll(modelIds);
      }
    }
  }

  // If any live model ID matches the active provider's known models, accept.
  if (ids.any(activeCachedIds.contains)) {
    return true;
  }

  // Otherwise reject if live models belong exclusively to ANOTHER provider
  // (e.g. Antigravity's Gemini/Claude models leaking onto Grok).
  final exclusivelyForeign = ids.any(otherCachedIds.contains);
  if (exclusivelyForeign) {
    return false;
  }
  return true;
}

/// Resolves strictly installed/available providers along with their concrete
/// model and reasoning effort metadata (ADR 0007 v2 `#5a`, `#5b`, `#7`).
List<BroadcastProviderCandidate> resolveAvailableBroadcastProviders({
  AgentRegistry? agentRegistry,
  List<HubRemoteAgent> remoteAgents = const <HubRemoteAgent>[],
  String? activeAgentId,
  ConfigOption? activeModelConfigOption,
  SessionModels? activeLegacyModels,
  ConfigOption? activeThoughtLevelConfigOption,
}) {
  final liveModelOptions = <BroadcastModelOption>[];
  if (activeModelConfigOption != null &&
      activeModelConfigOption.options.isNotEmpty) {
    for (final c in activeModelConfigOption.options) {
      liveModelOptions.add(
        BroadcastModelOption(
          id: c.value,
          name: c.name,
          description: c.description,
        ),
      );
    }
  } else if (activeLegacyModels != null &&
      activeLegacyModels.availableModels.isNotEmpty) {
    for (final m in activeLegacyModels.availableModels) {
      liveModelOptions.add(
        BroadcastModelOption(
          id: m.modelId,
          name: m.name,
          description: m.description,
        ),
      );
    }
  }

  final liveValidForActive =
      activeAgentId != null &&
      liveModelOptions.isNotEmpty &&
      liveModelChoicesBelongToProvider(
        agentId: activeAgentId,
        liveModelIds: liveModelOptions.map((m) => m.id),
        agentRegistry: agentRegistry,
        remoteAgents: remoteAgents,
      );

  if (remoteAgents.isNotEmpty) {
    final result = <BroadcastProviderCandidate>[];
    for (final agent in remoteAgents) {
      // Strictly exclude uninstalled/unavailable remote providers (#5b).
      if (!agent.installed) continue;
      final isActive = agent.id == activeAgentId;
      final baseConfigs = agent.configOptions
          .map(_hubOptionToAcp)
          .toList(growable: false);
      final cachedModelOpt = AgentAdapter.findOptionForSlot(
        baseConfigs,
        AgentConfigSlot.model,
      );
      final models = (isActive && liveValidForActive)
          ? liveModelOptions
          : <BroadcastModelOption>[
              if (cachedModelOpt != null)
                for (final c in cachedModelOpt.options)
                  BroadcastModelOption(
                    id: c.value,
                    name: c.name,
                    description: c.description,
                  ),
            ];
      final defaultThought = AgentAdapter.findOptionForSlot(
        baseConfigs,
        AgentConfigSlot.thoughtLevel,
      );
      final thoughtByModel = <String, ConfigOption?>{};
      for (final entry in agent.modelConfigOptions.entries) {
        final opts = entry.value.map(_hubOptionToAcp).toList(growable: false);
        thoughtByModel[entry.key] = AgentAdapter.findOptionForSlot(
          opts,
          AgentConfigSlot.thoughtLevel,
        );
      }
      if (isActive &&
          liveValidForActive &&
          activeThoughtLevelConfigOption != null) {
        final curModelId =
            activeModelConfigOption?.currentValue ??
            activeLegacyModels?.currentModelId;
        if (curModelId != null && curModelId.isNotEmpty) {
          thoughtByModel[curModelId] = activeThoughtLevelConfigOption;
        }
      }
      result.add(
        BroadcastProviderCandidate(
          agentId: agent.id,
          name: agent.name,
          providerKind: AgentProviderKind.fromWire(
            agent.providerKind.isNotEmpty ? agent.providerKind : agent.id,
          ),
          models: List<BroadcastModelOption>.unmodifiable(models),
          defaultThoughtOption:
              defaultThought ??
              (isActive && liveValidForActive
                  ? activeThoughtLevelConfigOption
                  : null),
          thoughtByModel: Map<String, ConfigOption?>.unmodifiable(
            thoughtByModel,
          ),
        ),
      );
    }
    return List<BroadcastProviderCandidate>.unmodifiable(result);
  }

  if (agentRegistry == null) {
    return const <BroadcastProviderCandidate>[];
  }

  final result = <BroadcastProviderCandidate>[];
  for (final adapter in agentRegistry.adapters) {
    final det = agentRegistry.detectionFor(adapter.id);
    // Strictly exclude uninstalled / unauthenticated providers (#5b).
    if (det != null && !det.isReady) continue;

    final isActive = adapter.id == activeAgentId;
    final rawCap = agentRegistry.capabilitiesFor(adapter.id);
    final cap = (rawCap != null && rawCap.agentId == adapter.id)
        ? rawCap
        : null;
    final cachedModelOpt = cap?.optionForSlot(AgentConfigSlot.model);
    final models = (isActive && liveValidForActive)
        ? liveModelOptions
        : <BroadcastModelOption>[
            if (cachedModelOpt != null)
              for (final c in cachedModelOpt.options)
                BroadcastModelOption(
                  id: c.value,
                  name: c.name,
                  description: c.description,
                ),
          ];
    final thoughtByModel = <String, ConfigOption?>{
      if (cap != null) ...cap.thoughtLevelByModel,
    };
    if (isActive &&
        liveValidForActive &&
        activeThoughtLevelConfigOption != null) {
      final curModelId =
          activeModelConfigOption?.currentValue ??
          activeLegacyModels?.currentModelId;
      if (curModelId != null && curModelId.isNotEmpty) {
        thoughtByModel[curModelId] = activeThoughtLevelConfigOption;
      }
    }
    result.add(
      BroadcastProviderCandidate(
        agentId: adapter.id,
        name: adapter.name,
        providerKind: adapter.providerKind,
        models: List<BroadcastModelOption>.unmodifiable(models),
        defaultThoughtOption:
            cap?.optionForSlot(AgentConfigSlot.thoughtLevel) ??
            (isActive && liveValidForActive
                ? activeThoughtLevelConfigOption
                : null),
        thoughtByModel: Map<String, ConfigOption?>.unmodifiable(thoughtByModel),
      ),
    );
  }
  return List<BroadcastProviderCandidate>.unmodifiable(result);
}

/// Restores persisted [savedSlots] filtered strictly to currently available
/// [providers], or seeds sensible default slots when none survive.
List<BroadcastTargetSlot> resolveInitialBroadcastSlots({
  required List<BroadcastProviderCandidate> providers,
  required List<BroadcastTargetSlot> savedSlots,
  String? activeAgentId,
  String? activeModelId,
  String? activeThoughtLevel,
  int defaultCount = 2,
}) {
  if (providers.isEmpty) return const <BroadcastTargetSlot>[];
  final byAgent = <String, BroadcastProviderCandidate>{
    for (final p in providers) p.agentId: p,
  };

  final restored = <BroadcastTargetSlot>[];
  for (final slot in savedSlots) {
    final provider = byAgent[slot.agentId];
    if (provider == null) continue;
    final resolvedModelName = slot.modelId != null
        ? provider.resolveModelLabel(slot.modelId, slot.modelName)
        : slot.modelName;
    restored.add(
      BroadcastTargetSlot(
        agentId: provider.agentId,
        modelId: slot.modelId,
        modelName: resolvedModelName,
        thoughtLevel: slot.thoughtLevel,
      ),
    );
    if (restored.length >= kMaxBroadcastTargets) break;
  }
  if (restored.isNotEmpty) {
    return List<BroadcastTargetSlot>.unmodifiable(restored);
  }

  BroadcastTargetSlot buildDefaultSlot(
    BroadcastProviderCandidate provider, {
    BroadcastModelOption? explicitModel,
    String? explicitThought,
  }) {
    final model =
        explicitModel ??
        (provider.models.isNotEmpty ? provider.models.first : null);
    final thoughtOpt = provider.thoughtOptionForModel(model?.id);
    final thought =
        (explicitThought != null &&
            explicitThought.trim().isNotEmpty &&
            (thoughtOpt == null ||
                thoughtOpt.options.any((o) => o.value == explicitThought)))
        ? explicitThought.trim()
        : (thoughtOpt != null && thoughtOpt.currentValue.isNotEmpty
              ? thoughtOpt.currentValue
              : null);
    return BroadcastTargetSlot(
      agentId: provider.agentId,
      modelId: model?.id,
      modelName: model?.name,
      thoughtLevel: thought,
    );
  }

  final seeded = <BroadcastTargetSlot>[];
  final activeProvider = activeAgentId != null ? byAgent[activeAgentId] : null;
  if (activeProvider != null) {
    BroadcastModelOption? matchedModel;
    if (activeModelId != null && activeModelId.isNotEmpty) {
      for (final m in activeProvider.models) {
        if (m.id == activeModelId) {
          matchedModel = m;
          break;
        }
      }
    }
    seeded.add(
      buildDefaultSlot(
        activeProvider,
        explicitModel: matchedModel,
        explicitThought: activeThoughtLevel,
      ),
    );
  }

  for (final provider in providers) {
    if (seeded.length >= defaultCount) break;
    if (seeded.any((s) => s.agentId == provider.agentId)) continue;
    seeded.add(buildDefaultSlot(provider));
  }

  // If only 1 provider is installed and it exposes 2+ models, seed a second
  // model slot on that same provider so multi-model comparison works right away.
  if (seeded.length < defaultCount && providers.length == 1) {
    final sole = providers.first;
    final usedModelId = seeded.isNotEmpty ? seeded.first.modelId : null;
    for (final m in sole.models) {
      if (seeded.length >= defaultCount) break;
      if (m.id == usedModelId) continue;
      seeded.add(buildDefaultSlot(sole, explicitModel: m));
    }
  }

  if (seeded.isEmpty) {
    seeded.add(buildDefaultSlot(providers.first));
  }
  return List<BroadcastTargetSlot>.unmodifiable(seeded);
}

/// Docked Aerospace broadcast & inline fork configuration tray (`bgSubtle`,
/// `radius: 10`, hairline accent border, Model + Reasoning Effort slot picker
/// scaling 1..10 slots, Kapton-gold `>4` concurrency warning, and clean 2-mode
/// `Direct (1-round)` / `Side branches` toggle — ADR 0007 v2 `#3`, `#5a`, `#5b`,
/// `#9`, `#10`).
final class BroadcastConfigTray extends StatelessWidget {
  const BroadcastConfigTray({
    super.key,
    required this.providers,
    required this.slots,
    required this.returnPolicy,
    required this.singleRound,
    required this.onSlotsChanged,
    required this.onReturnPolicyChanged,
    this.onToggleSingleRound,
    required this.onClose,
    this.forkAnchor,
    this.onCreateIdleBranch,
    this.compact = false,
    this.preferPopoverAbove = true,
  });

  final List<BroadcastProviderCandidate> providers;
  final List<BroadcastTargetSlot> slots;
  final BranchReturnPolicy returnPolicy;
  final bool singleRound;
  final ValueChanged<List<BroadcastTargetSlot>> onSlotsChanged;
  final ValueChanged<BranchReturnPolicy> onReturnPolicyChanged;
  final VoidCallback? onToggleSingleRound;
  final VoidCallback onClose;
  final ComposerForkAnchor? forkAnchor;
  final VoidCallback? onCreateIdleBranch;
  final bool compact;
  final bool preferPopoverAbove;

  BroadcastProviderCandidate? _providerById(String agentId) {
    for (final p in providers) {
      if (p.agentId == agentId) return p;
    }
    return null;
  }

  Future<void> _openSlotPopover(
    BuildContext context, {
    required RenderBox triggerBox,
    int? editIndex,
  }) async {
    if (providers.isEmpty) return;
    final existing = (editIndex != null && editIndex < slots.length)
        ? slots[editIndex]
        : null;
    final picked = await _showBroadcastSlotPopover(
      context: context,
      triggerBox: triggerBox,
      providers: providers,
      existingSlot: existing,
      canRemove: editIndex != null && slots.length > 1,
      preferAbove: preferPopoverAbove,
    );
    if (picked == null) return;
    if (picked.remove) {
      if (editIndex != null && slots.length > 1) {
        final next = List<BroadcastTargetSlot>.of(slots)..removeAt(editIndex);
        onSlotsChanged(List<BroadcastTargetSlot>.unmodifiable(next));
      }
      return;
    }
    final slot = picked.slot;
    if (slot == null) return;
    final next = List<BroadcastTargetSlot>.of(slots);
    if (editIndex != null && editIndex < next.length) {
      next[editIndex] = slot;
    } else if (next.length < kMaxBroadcastTargets) {
      next.add(slot);
    }
    onSlotsChanged(List<BroadcastTargetSlot>.unmodifiable(next));
  }

  void _removeSlot(int index) {
    if (slots.length <= 1 || index < 0 || index >= slots.length) return;
    final next = List<BroadcastTargetSlot>.of(slots)..removeAt(index);
    onSlotsChanged(List<BroadcastTargetSlot>.unmodifiable(next));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final uiMode = returnPolicy.normalizedUiMode;
    final isFork = forkAnchor != null;
    final showHighConcurrencyWarning = slots.length > 4;

    return Padding(
      padding: EdgeInsets.only(bottom: compact ? 0 : 7),
      child: Container(
        key: const ValueKey<String>('composer-broadcast-strip'),
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: colors.accentPrimary.withValues(alpha: 0.36),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Optional Inline Fork Context Strip (#10)
            if (isFork) ...[
              Padding(
                key: const ValueKey<String>('composer-fork-strip'),
                padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                child: Row(
                  children: [
                    ForkBranchGlyph(color: colors.accentPrimary, size: 12.5),
                    const SizedBox(width: 6),
                    Text(
                      l10n.composerForkFromTurn(forkAnchor!.turnNumber),
                      style: PolyglotTypography.monoBadge(
                        colors.accentPrimary,
                        size: 10,
                        weight: FontWeight.w600,
                      ),
                    ),
                    if (forkAnchor!.preview.trim().isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '· ${forkAnchor!.preview.trim()}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11.5,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ),
                    ] else
                      const Spacer(),
                    if (onCreateIdleBranch != null && slots.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      SettingsButton(
                        key: const ValueKey<String>('composer-fork-create-idle'),
                        label: l10n.composerForkCreateIdle,
                        variant: SettingsButtonVariant.quiet,
                        compact: true,
                        onTap: onCreateIdleBranch,
                      ),
                    ],
                    const SizedBox(width: 2),
                    PolyglotIconButton(
                      key: const ValueKey<String>('composer-fork-close'),
                      icon: PolyglotIcons.close,
                      size: 13.5,
                      padding: const EdgeInsets.all(4),
                      tooltip: l10n.composerForkExitTooltip,
                      onPressed: onClose,
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.42),
              ),
            ],

            // Row 1: Model + Reasoning Effort Slots (1..10) + Add slot
            Padding(
              padding: EdgeInsets.fromLTRB(
                10,
                compact ? 7 : 7,
                isFork ? 10 : 6,
                7,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!isFork) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ForkBranchGlyph(
                            color: colors.accentPrimary,
                            size: 12.5,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            l10n.composerBroadcastTitle,
                            style: PolyglotTypography.monoBadge(
                              colors.accentPrimary,
                              size: 10,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: providers.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              l10n.broadcastNoAvailableProviders,
                              key: const ValueKey<String>(
                                'broadcast-no-providers',
                              ),
                              style: PolyglotTypography.uiLabel(
                                colors.textMuted,
                                size: 11.5,
                              ),
                            ),
                          )
                        : Wrap(
                            spacing: 5,
                            runSpacing: 5,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              for (var i = 0; i < slots.length; i++)
                                _BroadcastSlotChip(
                                  key: ValueKey<String>('broadcast-slot-$i'),
                                  index: i,
                                  slot: slots[i],
                                  provider: _providerById(slots[i].agentId),
                                  canRemove: slots.length > 1,
                                  onTapWithBox: (box) => _openSlotPopover(
                                    context,
                                    triggerBox: box,
                                    editIndex: i,
                                  ),
                                  onRemove: () => _removeSlot(i),
                                ),
                              if (slots.length < kMaxBroadcastTargets)
                                _AddSlotButton(
                                  key: const ValueKey<String>(
                                    'broadcast-add-slot',
                                  ),
                                  label: l10n.broadcastAddSlot,
                                  onTapWithBox: (box) => _openSlotPopover(
                                    context,
                                    triggerBox: box,
                                  ),
                                ),
                            ],
                          ),
                  ),
                  if (!isFork) ...[
                    const SizedBox(width: 4),
                    PolyglotIconButton(
                      key: const ValueKey<String>('composer-broadcast-close'),
                      icon: PolyglotIcons.close,
                      size: 13.5,
                      padding: const EdgeInsets.all(4),
                      tooltip: l10n.composerBroadcastExitTooltip,
                      onPressed: onClose,
                    ),
                  ],
                ],
              ),
            ),

            // Quiet Kapton-gold resource warning when > 4 slots selected (#3)
            if (showHighConcurrencyWarning) ...[
              Container(
                key: const ValueKey<String>(
                  'broadcast-high-concurrency-warning',
                ),
                padding: const EdgeInsets.fromLTRB(10, 5, 10, 5),
                decoration: BoxDecoration(
                  color: colors.accentSecondary.withValues(
                    alpha: isDark ? 0.11 : 0.09,
                  ),
                  border: Border(
                    top: BorderSide(
                      color: colors.accentSecondary.withValues(alpha: 0.25),
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.bolt_rounded,
                      size: 13,
                      color: colors.accentSecondary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        l10n.broadcastHighConcurrencyWarning(slots.length),
                        style: PolyglotTypography.uiLabel(
                          colors.accentSecondary,
                          size: 11,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.42),
            ),

            // Row 2: 2-mode toggle (`Direct (1-round)` vs `Side branches`) + optional 1-round pill
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 7),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  SettingsSegmentedControl<BranchReturnPolicy>(
                    key: const ValueKey<String>(
                      'composer-broadcast-return-policy',
                    ),
                    value: uiMode,
                    onElevatedSurface: false,
                    items: [
                      (BranchReturnPolicy.direct, l10n.branchModeDirect),
                      (BranchReturnPolicy.manual, l10n.branchModeSideBranches),
                    ],
                    onChanged: onReturnPolicyChanged,
                  ),
                  if (!isFork && onToggleSingleRound != null)
                    SettingsFilterChip(
                      key: const ValueKey<String>(
                        'composer-broadcast-one-round',
                      ),
                      label: singleRound
                          ? l10n.composerBroadcastOneRound
                          : l10n.composerBroadcastSticky,
                      selected: singleRound,
                      tooltip: singleRound
                          ? l10n.composerBroadcastOneRoundTooltip
                          : l10n.composerBroadcastStickyTooltip,
                      leading: Icon(
                        singleRound
                            ? Icons.looks_one_outlined
                            : Icons.all_inclusive_rounded,
                        size: 12.5,
                        color: singleRound
                            ? colors.accentPrimary
                            : colors.textMuted,
                      ),
                      onTap: onToggleSingleRound,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _BroadcastSlotChip extends StatefulWidget {
  const _BroadcastSlotChip({
    super.key,
    required this.index,
    required this.slot,
    required this.provider,
    required this.canRemove,
    required this.onTapWithBox,
    required this.onRemove,
  });

  final int index;
  final BroadcastTargetSlot slot;
  final BroadcastProviderCandidate? provider;
  final bool canRemove;
  final ValueChanged<RenderBox> onTapWithBox;
  final VoidCallback onRemove;

  @override
  State<_BroadcastSlotChip> createState() => _BroadcastSlotChipState();
}

final class _BroadcastSlotChipState extends State<_BroadcastSlotChip> {
  final GlobalKey _chipKey = GlobalKey();
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final provider = widget.provider;
    final modelLabel =
        provider?.resolveModelLabel(widget.slot.modelId, widget.slot.modelName) ??
        (widget.slot.modelName?.trim().isNotEmpty == true
            ? widget.slot.modelName!.trim()
            : widget.slot.agentId);
    final effortLabel = provider?.resolveEffortLabel(
      widget.slot.modelId,
      widget.slot.thoughtLevel,
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: _chipKey,
        behavior: HitTestBehavior.opaque,
        onTap: () {
          final box =
              _chipKey.currentContext?.findRenderObject() as RenderBox?;
          if (box != null) widget.onTapWithBox(box);
        },
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          curve: PolyglotMotion.easeOut,
          height: 26,
          padding: EdgeInsets.only(
            left: 7,
            right: widget.canRemove ? 4 : 7,
          ),
          decoration: BoxDecoration(
            color: _hovered ? colors.bgHover : colors.bgElevated,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: _hovered
                  ? colors.accentPrimary.withValues(alpha: 0.55)
                  : colors.borderSubtle.withValues(alpha: 0.78),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ProviderIcon.forAgentId(
                widget.slot.agentId,
                size: 12,
                branded: true,
              ),
              const SizedBox(width: 5.5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 165),
                child: Text(
                  modelLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              if (effortLabel != null && effortLabel.isNotEmpty) ...[
                const SizedBox(width: 5),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4.5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgAccentSubtle,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    effortLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      colors.accentPrimary,
                      size: 9.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              if (widget.canRemove) ...[
                const SizedBox(width: 3),
                Tooltip(
                  message: l10n.broadcastSlotRemoveTooltip,
                  child: GestureDetector(
                    key: ValueKey<String>(
                      'broadcast-slot-remove-${widget.index}',
                    ),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onRemove,
                    child: Padding(
                      padding: const EdgeInsets.all(2.5),
                      child: Icon(
                        PolyglotIcons.close,
                        size: 11,
                        color: colors.textMuted,
                      ),
                    ),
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

final class _AddSlotButton extends StatefulWidget {
  const _AddSlotButton({
    super.key,
    required this.label,
    required this.onTapWithBox,
  });

  final String label;
  final ValueChanged<RenderBox> onTapWithBox;

  @override
  State<_AddSlotButton> createState() => _AddSlotButtonState();
}

final class _AddSlotButtonState extends State<_AddSlotButton> {
  final GlobalKey _btnKey = GlobalKey();
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: _btnKey,
        behavior: HitTestBehavior.opaque,
        onTap: () {
          final box = _btnKey.currentContext?.findRenderObject() as RenderBox?;
          if (box != null) widget.onTapWithBox(box);
        },
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: _hovered
                ? colors.bgAccentSubtle.withValues(alpha: 0.72)
                : colors.bgAccentSubtle.withValues(alpha: 0.0),
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: _hovered
                  ? colors.accentPrimary.withValues(alpha: 0.55)
                  : colors.borderStrong.withValues(alpha: 0.65),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.add_rounded,
                size: 13,
                color: _hovered ? colors.accentPrimary : colors.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                widget.label,
                style: PolyglotTypography.uiLabel(
                  _hovered ? colors.accentPrimary : colors.textSecondary,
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

typedef _SlotPopoverResult = ({BroadcastTargetSlot? slot, bool remove});

Future<_SlotPopoverResult?> _showBroadcastSlotPopover({
  required BuildContext context,
  required RenderBox triggerBox,
  required List<BroadcastProviderCandidate> providers,
  BroadcastTargetSlot? existingSlot,
  bool canRemove = false,
  bool preferAbove = true,
}) {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final topLeft = triggerBox.localToGlobal(Offset.zero, ancestor: overlay);
  final triggerRect = topLeft & triggerBox.size;
  final screenSize = overlay.size;
  const edgeMargin = 12.0;
  const gap = 8.0;
  const maxWidth = 336.0;
  const minWidth = 264.0;

  final openAbove =
      preferAbove && (triggerRect.top - gap - edgeMargin >= 180.0);
  final left = triggerRect.left.clamp(
    edgeMargin,
    (screenSize.width - maxWidth - edgeMargin).clamp(
      edgeMargin,
      double.infinity,
    ),
  );
  final availableHeight = openAbove
      ? (triggerRect.top - gap - edgeMargin).clamp(150.0, 420.0)
      : (screenSize.height - triggerRect.bottom - gap - edgeMargin).clamp(
          150.0,
          420.0,
        );

  final duration = PolyglotMotion.fast(context);
  return showGeneralDialog<_SlotPopoverResult>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss slot picker',
    barrierColor: Colors.transparent,
    transitionDuration: duration,
    pageBuilder: (dialogContext, _, _) {
      final colors = dialogContext.colors;
      final l10n = dialogContext.l10n;
      final isDark = dialogContext.isDark;

      final existingProvider = existingSlot == null
          ? null
          : providers
                .where((p) => p.agentId == existingSlot.agentId)
                .firstOrNull;
      final existingThoughtOpt = existingProvider?.thoughtOptionForModel(
        existingSlot?.modelId,
      );

      final rows = <Widget>[];

      // When editing an existing slot whose model exposes reasoning effort
      // levels, surface compact effort pills right at the top for 1-click changes.
      if (existingSlot != null &&
          existingThoughtOpt != null &&
          existingThoughtOpt.options.isNotEmpty) {
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  existingThoughtOpt.name.toUpperCase(),
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 9.5,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: [
                    SettingsFilterChip(
                      key: const ValueKey<String>(
                        'broadcast-popover-effort-default',
                      ),
                      label: l10n.broadcastSlotDefaultEffort,
                      selected: existingSlot.thoughtLevel == null,
                      onTap: () => Navigator.of(dialogContext).pop(
                        (
                          slot: existingSlot.copyWith(clearThoughtLevel: true),
                          remove: false,
                        ),
                      ),
                    ),
                    for (final choice in existingThoughtOpt.options)
                      SettingsFilterChip(
                        key: ValueKey<String>(
                          'broadcast-popover-effort-${choice.value}',
                        ),
                        label: choice.name,
                        selected: existingSlot.thoughtLevel == choice.value,
                        leading: LunarPhaseIcon(
                          phase: lunarPhaseForOption(
                            existingThoughtOpt.options,
                            choice.value,
                          ),
                          size: 12,
                          glowActive: existingSlot.thoughtLevel == choice.value,
                        ),
                        onTap: () => Navigator.of(dialogContext).pop(
                          (
                            slot: existingSlot.copyWith(
                              thoughtLevel: choice.value,
                            ),
                            remove: false,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
        rows.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
            child: Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.45),
            ),
          ),
        );
      }

      for (var i = 0; i < providers.length; i++) {
        final provider = providers[i];
        if (i > 0) {
          rows.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.4),
              ),
            ),
          );
        }

        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Row(
              children: [
                ProviderIcon(
                  kind: provider.providerKind,
                  size: 12,
                  branded: true,
                ),
                const SizedBox(width: 6),
                Text(
                  provider.name.toUpperCase(),
                  style: PolyglotTypography.mono(
                    colors.textMuted,
                    size: 10,
                    weight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        );

        final modelList = provider.models;
        if (modelList.isEmpty) {
          final isCurrent =
              existingSlot != null &&
              existingSlot.agentId == provider.agentId &&
              existingSlot.modelId == null;
          rows.add(
            _SlotMenuRow(
              key: ValueKey<String>(
                'broadcast-popover-model-${provider.agentId}-default',
              ),
              title: provider.name,
              subtitle: l10n.broadcastSlotDefaultModel,
              selected: isCurrent,
              onTap: () {
                final thoughtOpt = provider.thoughtOptionForModel(null);
                final defaultThought =
                    thoughtOpt != null && thoughtOpt.currentValue.isNotEmpty
                    ? thoughtOpt.currentValue
                    : null;
                Navigator.of(dialogContext).pop((
                  slot: BroadcastTargetSlot(
                    agentId: provider.agentId,
                    thoughtLevel: defaultThought,
                  ),
                  remove: false,
                ));
              },
            ),
          );
        } else {
          for (final model in modelList) {
            final isCurrent =
                existingSlot != null &&
                existingSlot.agentId == provider.agentId &&
                existingSlot.modelId == model.id;
            rows.add(
              _SlotMenuRow(
                key: ValueKey<String>(
                  'broadcast-popover-model-${provider.agentId}-${model.id}',
                ),
                title: model.name,
                subtitle: model.description,
                selected: isCurrent,
                onTap: () {
                  final thoughtOpt = provider.thoughtOptionForModel(model.id);
                  String? nextThought;
                  if (existingSlot != null &&
                      existingSlot.thoughtLevel != null &&
                      thoughtOpt != null &&
                      thoughtOpt.options.any(
                        (o) => o.value == existingSlot.thoughtLevel,
                      )) {
                    nextThought = existingSlot.thoughtLevel;
                  } else if (thoughtOpt != null &&
                      thoughtOpt.currentValue.isNotEmpty) {
                    nextThought = thoughtOpt.currentValue;
                  }
                  Navigator.of(dialogContext).pop((
                    slot: BroadcastTargetSlot(
                      agentId: provider.agentId,
                      modelId: model.id,
                      modelName: model.name,
                      thoughtLevel: nextThought,
                    ),
                    remove: false,
                  ));
                },
              ),
            );
          }
        }
      }

      if (canRemove) {
        rows.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
            child: Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.4),
            ),
          ),
        );
        rows.add(
          _SlotMenuRow(
            key: const ValueKey<String>('broadcast-popover-remove'),
            title: l10n.broadcastSlotRemoveTooltip,
            danger: true,
            onTap: () => Navigator.of(dialogContext).pop(
              const (slot: null, remove: true),
            ),
          ),
        );
      }

      return Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => Navigator.of(dialogContext).pop(),
            ),
          ),
          Positioned(
            left: left,
            top: openAbove ? null : triggerRect.bottom + gap,
            bottom: openAbove
                ? (screenSize.height - triggerRect.top + gap)
                : null,
            child: Material(
              color: Colors.transparent,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: minWidth,
                  maxWidth: maxWidth,
                  maxHeight: availableHeight,
                ),
                child: Container(
                  key: const ValueKey<String>('broadcast-slot-popover'),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: colors.borderStrong.withValues(alpha: 0.72),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.50 : 0.14,
                        ),
                        blurRadius: 28,
                        offset: const Offset(0, 10),
                        spreadRadius: -4,
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: rows,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (_, animation, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: PolyglotMotion.easeOut),
      child: child,
    ),
  );
}

final class _SlotMenuRow extends StatefulWidget {
  const _SlotMenuRow({
    super.key,
    required this.title,
    this.subtitle,
    this.selected = false,
    this.danger = false,
    required this.onTap,
  });

  final String title;
  final String? subtitle;
  final bool selected;
  final bool danger;
  final VoidCallback onTap;

  @override
  State<_SlotMenuRow> createState() => _SlotMenuRowState();
}

final class _SlotMenuRowState extends State<_SlotMenuRow> {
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
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6.5),
          decoration: BoxDecoration(
            color: _hovered
                ? colors.bgHover
                : (widget.selected
                      ? colors.bgAccentSubtle.withValues(alpha: 0.55)
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        widget.danger
                            ? colors.statusDanger
                            : colors.textPrimary,
                        size: 12.5,
                        weight: widget.selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                    if (widget.subtitle != null &&
                        widget.subtitle!.trim().isNotEmpty)
                      Text(
                        widget.subtitle!.trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 10,
                          weight: FontWeight.w400,
                        ),
                      ),
                  ],
                ),
              ),
              if (widget.selected)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Icon(
                    PolyglotIcons.check,
                    size: 13.5,
                    color: colors.accentPrimary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
