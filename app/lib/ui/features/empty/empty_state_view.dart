import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_detector.dart';
import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../agents/composer_attachment.dart';
import '../../../infra/hub_protocol.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/composer_history_service.dart';
import '../../../services/shell_assistant_service.dart';
import '../../../services/skills_registry.dart';
import '../../../services/workspace_service.dart';
import '../../../session/transcript_models.dart';
import '../../design/atmosphere_backdrop.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../../shell/remote_nodes_dialog.dart';
import '../composer/composer_bar.dart';
import '../composer/composer_overlays.dart';

/// Calm aerospace Empty State with unified multi-agent Hero Composer and
/// ultra-minimal icon-only bottom agent status strip (hover/click reveals info).
final class EmptyStateView extends StatelessWidget {
  const EmptyStateView({
    super.key,
    required this.composerController,
    required this.composerFocusNode,
    required this.agentRegistry,
    required this.selectedAgentId,
    required this.selectedModelId,
    required this.selectedThoughtLevel,
    required this.selectedModeId,
    required this.workspacePath,
    required this.recentWorkspaces,
    required this.onSelectWorkspace,
    required this.onSelectModel,
    required this.onSwitchProviderModel,
    required this.onSelectThoughtLevel,
    required this.onSelectMode,
    required this.onSubmitPrompt,
    this.onBroadcastPrompt,
    this.defaultBroadcastSingleRound = true,
    this.defaultBranchReturnPolicy = BranchReturnPolicy.direct,
    this.savedBroadcastTargets = const <BroadcastTargetSlot>[],
    this.onSavedBroadcastTargetsChanged,
    this.requireBranchBypassConsent = false,
    this.onDismissBranchBypassConsent,
    required this.onOpenSettings,
    required this.onOpenAgentsSettings,
    required this.onAddCustomAgent,
    this.hubSkills = const [],
    this.onUniversalCommand,
    this.droppedFilesStream,
    this.availableSessions = const <SessionReferenceOption>[],
    this.existingSessionIds,
    this.attachmentInbox,
    this.onRunShellCommand,
    this.shellAssistant,
    this.inputHistory,
    this.remoteNodes = const <HubNodeInfo>[],
    this.selectedRemoteNodeId,
    this.remoteWorkspacePath,
    this.hoistedAtmosphere = false,
    this.onSelectRemoteTarget,
    this.remoteShellAssistant,
    this.remoteShellTargetLabel,
    this.remoteSkills,
    this.remoteCommands,
    this.onUploadRemoteFile,
    this.onAbortRemoteFileTransfer,
  });

  final TextEditingController composerController;
  final FocusNode composerFocusNode;
  final AgentRegistry agentRegistry;
  final String selectedAgentId;
  final String? selectedModelId;
  final String? selectedThoughtLevel;
  final String? selectedModeId;
  final String? workspacePath;
  final List<WorkspaceEntry> recentWorkspaces;
  final ValueChanged<String> onSelectWorkspace;
  final ValueChanged<String> onSelectModel;
  final void Function(String agentId, String? modelId) onSwitchProviderModel;
  final ValueChanged<String> onSelectThoughtLevel;
  final ValueChanged<String> onSelectMode;
  final void Function(String text, List<ComposerAttachment> attachments)
  onSubmitPrompt;
  final void Function(
    String text,
    List<BroadcastTargetSlot> targets, {
    required bool autoLand,
    required BranchReturnPolicy returnPolicy,
    required bool singleRound,
    List<ComposerAttachment> attachments,
  })?
  onBroadcastPrompt;
  final bool defaultBroadcastSingleRound;
  final BranchReturnPolicy defaultBranchReturnPolicy;
  final List<BroadcastTargetSlot> savedBroadcastTargets;
  final ValueChanged<List<BroadcastTargetSlot>>? onSavedBroadcastTargetsChanged;
  final bool requireBranchBypassConsent;
  final VoidCallback? onDismissBranchBypassConsent;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenAgentsSettings;
  final VoidCallback onAddCustomAgent;
  final List<PolyglotSkill> hubSkills;
  final void Function(String actionId, String args)? onUniversalCommand;
  final Stream<List<String>>? droppedFilesStream;
  final List<SessionReferenceOption> availableSessions;
  final Set<String>? existingSessionIds;
  final ComposerAttachmentInbox? attachmentInbox;
  final void Function(String command, {required bool sharedWithAgent})?
  onRunShellCommand;
  final ShellAssistantProvider? shellAssistant;
  final ShellAssistantProvider? remoteShellAssistant;
  final String? remoteShellTargetLabel;
  final List<PolyglotSkill>? remoteSkills;
  final List<AvailableCommand>? remoteCommands;
  final RemoteFileUploader? onUploadRemoteFile;
  final RemoteFileTransferAborter? onAbortRemoteFileTransfer;
  final ComposerHistoryService? inputHistory;
  final List<HubNodeInfo> remoteNodes;
  final String? selectedRemoteNodeId;
  final String? remoteWorkspacePath;
  final bool hoistedAtmosphere;
  final void Function(String? nodeId, {String? workspacePath})?
  onSelectRemoteTarget;

  HubNodeInfo? get _activeRemoteNode {
    final id = selectedRemoteNodeId;
    if (id == null || id.isEmpty) return null;
    for (final node in remoteNodes) {
      if (node.nodeId == id) return node;
    }
    return null;
  }

  static ConfigOption _toAcpConfigOption(HubRemoteConfigOption raw) =>
      ConfigOption(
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

  static HubRemoteAgent? _resolveRemoteAgent(
    HubNodeInfo node,
    String selectedAgentId,
  ) {
    if (node.agents.isEmpty) return null;
    for (final a in node.agents) {
      if (a.id == selectedAgentId && a.installed) return a;
    }
    for (final a in node.agents) {
      if (a.installed) return a;
    }
    return node.agents.first;
  }

  static ConfigOption? _remoteThoughtOptionForModel(
    HubRemoteAgent agent,
    List<ConfigOption> baseOptions,
    String? modelId,
  ) {
    if (modelId != null && agent.modelConfigOptions.containsKey(modelId)) {
      final overrides = agent.modelConfigOptions[modelId]!
          .map(_toAcpConfigOption)
          .toList(growable: false);
      return AgentAdapter.findOptionForSlot(
        overrides,
        AgentConfigSlot.thoughtLevel,
      );
    }
    return AgentAdapter.findOptionForSlot(
      baseOptions,
      AgentConfigSlot.thoughtLevel,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isZh = Localizations.maybeLocaleOf(context)?.languageCode == 'zh';

    return ListenableBuilder(
      listenable: agentRegistry,
      builder: (context, _) {
        final activeRemote = _activeRemoteNode;
        final isRemoteMode = activeRemote != null;
        final remoteAgent = isRemoteMode
            ? _resolveRemoteAgent(activeRemote, selectedAgentId)
            : null;
        final useRemoteCapabilities = isRemoteMode && remoteAgent != null;

        final adapter =
            agentRegistry.adapterById(selectedAgentId) ??
            agentRegistry.defaultAdapter;
        final cached = agentRegistry.capabilitiesFor(adapter.id);
        final detection = agentRegistry.detectionFor(adapter.id);

        final effectiveAgentId = useRemoteCapabilities
            ? remoteAgent.id
            : adapter.id;
        final effectiveAgentName = useRemoteCapabilities
            ? remoteAgent.name
            : adapter.name;
        final effectiveProviderKind = useRemoteCapabilities
            ? AgentProviderKind.fromWire(
                remoteAgent.providerKind.isNotEmpty
                    ? remoteAgent.providerKind
                    : remoteAgent.id,
              )
            : adapter.providerKind;
        final effectiveAgentReady = useRemoteCapabilities
            ? remoteAgent.installed
            : (detection?.isReady ?? true);

        final remoteBaseConfigs = useRemoteCapabilities
            ? remoteAgent.configOptions
                  .map(_toAcpConfigOption)
                  .toList(growable: false)
            : const <ConfigOption>[];

        final rawModelOpt = useRemoteCapabilities
            ? AgentAdapter.findOptionForSlot(
                remoteBaseConfigs,
                AgentConfigSlot.model,
              )
            : cached?.optionForSlot(AgentConfigSlot.model);
        final modelOpt =
            (rawModelOpt != null &&
                selectedModelId != null &&
                rawModelOpt.options.any((o) => o.value == selectedModelId))
            ? rawModelOpt.copyWith(currentValue: selectedModelId)
            : rawModelOpt;
        final effectiveModelId = modelOpt?.currentValue ?? selectedModelId;

        final rawThoughtOpt = useRemoteCapabilities
            ? _remoteThoughtOptionForModel(
                remoteAgent,
                remoteBaseConfigs,
                effectiveModelId,
              )
            : cached?.thoughtLevelForModel(effectiveModelId);
        final resolvedThought = AgentAdapter.resolvePreferredThoughtLevel(
          rawThoughtOpt,
          selectedThoughtLevel,
        );
        final thoughtOpt = (rawThoughtOpt != null && resolvedThought != null)
            ? rawThoughtOpt.copyWith(currentValue: resolvedThought)
            : rawThoughtOpt;

        final isBypassSelected =
            selectedModeId == SessionSnapshot.bypassPermissionsModeId;
        final rawModeOpt = useRemoteCapabilities
            ? AgentAdapter.findOptionForSlot(
                remoteBaseConfigs,
                AgentConfigSlot.mode,
              )
            : cached?.optionForSlot(AgentConfigSlot.mode);
        final resolvedMode = isBypassSelected
            ? SessionSnapshot.bypassPermissionsModeId
            : AgentAdapter.resolvePreferredModeId(rawModeOpt, selectedModeId);
        final modeOpt =
            (rawModeOpt != null &&
                resolvedMode != null &&
                rawModeOpt.options.any((o) => o.value == resolvedMode))
            ? rawModeOpt.copyWith(currentValue: resolvedMode)
            : rawModeOpt;

        final availableModes = modeOpt != null
            ? [
                for (final c in modeOpt.options)
                  ModeInfo(id: c.value, name: c.name, description: c.description),
              ]
            : const <ModeInfo>[];

        final effectiveRemoteCommands =
            (remoteCommands != null && remoteCommands!.isNotEmpty)
            ? remoteCommands!
            : useRemoteCapabilities
            ? [
                for (final c in remoteAgent.availableCommands)
                  AvailableCommand(
                    name: c.name,
                    description: c.description,
                    inputHint: c.inputHint,
                  ),
              ]
            : const <AvailableCommand>[];

        final uplinkAccent = context.isDark
            ? const Color(0xFF38BDF8)
            : const Color(0xFF0284C7);
        final effectiveWorkspacePath = isRemoteMode
            ? remoteWorkspacePath
            : workspacePath;

        final heroContent = LayoutBuilder(
          builder: (context, constraints) {
                      final horizontalPadding = constraints.maxWidth < 520
                          ? 16.0
                          : 36.0;
                      return Center(
                        child: SingleChildScrollView(
                          padding: EdgeInsets.symmetric(
                            horizontal: horizontalPadding,
                            vertical: 32,
                          ),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 740),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text.rich(
                                  TextSpan(
                                    children: [
                                      TextSpan(
                                        text: l10n.heroTitlePrefix,
                                        style: PolyglotTypography.displayHero(
                                          colors.textPrimary,
                                        ),
                                      ),
                                      TextSpan(
                                        text: l10n.heroTitleAccent,
                                        style: PolyglotTypography.displayHero(
                                          isRemoteMode
                                              ? uplinkAccent
                                              : colors.accentPrimary,
                                          style: isZh
                                              ? FontStyle.normal
                                              : FontStyle.italic,
                                        ),
                                      ),
                                      TextSpan(
                                        text: l10n.heroTitleSuffix,
                                        style: PolyglotTypography.displayHero(
                                          colors.textPrimary,
                                        ),
                                      ),
                                    ],
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                                if (remoteNodes.isNotEmpty &&
                                    onSelectRemoteTarget != null) ...[
                                  const SizedBox(height: 18),
                                  _HeroTargetDeviceStrip(
                                    remoteNodes: remoteNodes,
                                    selectedRemoteNodeId: selectedRemoteNodeId,
                                    uplinkAccent: uplinkAccent,
                                    onSelectNode: (nodeId) =>
                                        onSelectRemoteTarget!(nodeId),
                                  ),
                                  const SizedBox(height: 14),
                                ] else
                                  const SizedBox(height: 28),
                                ComposerBar(
                                  controller: composerController,
                                  focusNode: composerFocusNode,
                                  heroMode: true,
                                  agentId: effectiveAgentId,
                                  agentName: effectiveAgentName,
                                  providerKind: effectiveProviderKind,
                                  agentRegistry: agentRegistry,
                                  remoteAgents: isRemoteMode
                                      ? activeRemote.agents
                                      : const <HubRemoteAgent>[],
                                  isAgentReady: effectiveAgentReady,
                                  isBusy: false,
                                  workspacePath: effectiveWorkspacePath,
                                  recentWorkspaces: recentWorkspaces,
                                  onSelectWorkspace: onSelectWorkspace,
                                  remoteNodes: remoteNodes,
                                  selectedRemoteNodeId: selectedRemoteNodeId,
                                  onSelectRemoteTarget: onSelectRemoteTarget,
                                  modelLabel: modelOpt?.currentLabel,
                                  modelConfigOption: modelOpt,
                                  onSelectModel: onSelectModel,
                                  onSwitchProviderModel: onSwitchProviderModel,
                                  onAddCustomAgent: isRemoteMode
                                      ? null
                                      : onAddCustomAgent,
                                  thoughtLevelConfigOption: thoughtOpt,
                                  onSelectThoughtLevel: onSelectThoughtLevel,
                                  modeLabel: isBypassSelected
                                      ? SessionSnapshot
                                            .bypassPermissionsModeLabel
                                      : modeOpt?.currentLabel,
                                  currentModeId: isBypassSelected
                                      ? SessionSnapshot.bypassPermissionsModeId
                                      : modeOpt?.currentValue,
                                  availableModes: availableModes,
                                  onSelectMode: onSelectMode,
                                  availableCommands: isRemoteMode
                                      ? effectiveRemoteCommands
                                      : (cached?.commands ??
                                            const <AvailableCommand>[]),
                                  hubSkills: isRemoteMode
                                      ? (remoteSkills ??
                                            const <PolyglotSkill>[])
                                      : hubSkills,
                                  availableSessions: availableSessions,
                                  existingSessionIds: existingSessionIds,
                                  attachmentInbox: attachmentInbox,
                                  onRunShellCommand: isRemoteMode
                                      ? (remoteShellAssistant != null
                                            ? onRunShellCommand
                                            : null)
                                      : onRunShellCommand,
                                  shellAssistant: isRemoteMode
                                      ? remoteShellAssistant
                                      : shellAssistant,
                                  remoteShellTargetLabel: isRemoteMode
                                      ? remoteShellTargetLabel
                                      : null,
                                  inputHistory: inputHistory,
                                  onUniversalCommand: isRemoteMode
                                      ? null
                                      : onUniversalCommand,
                                  droppedFilesStream: droppedFilesStream,
                                  onUploadRemoteFile: isRemoteMode
                                      ? onUploadRemoteFile
                                      : null,
                                  onAbortRemoteFileTransfer: isRemoteMode
                                      ? onAbortRemoteFileTransfer
                                      : null,
                                  onSubmit: onSubmitPrompt,
                                  onBroadcast: onBroadcastPrompt,
                                  defaultBroadcastSingleRound:
                                      defaultBroadcastSingleRound,
                                  defaultBranchReturnPolicy:
                                      defaultBranchReturnPolicy,
                                  savedBroadcastTargets: savedBroadcastTargets,
                                  onSavedBroadcastTargetsChanged:
                                      onSavedBroadcastTargetsChanged,
                                  requireBranchBypassConsent:
                                      requireBranchBypassConsent,
                                  onDismissBranchBypassConsent:
                                      onDismissBranchBypassConsent,
                                  onStop: () {},
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  );

        return Column(
          children: [
            Expanded(
              child: hoistedAtmosphere
                  ? AmbientObservatoryFade(child: heroContent)
                  : AstrodynamicsBackdropStage(
                      remoteMode: isRemoteMode,
                      enableAmbientIdle: composerController.text.isEmpty,
                      child: heroContent,
                    ),
            ),
            _IconOnlyAgentStatusBar(
              agentRegistry: agentRegistry,
              selectedAgentId: adapter.id,
              onSelectAgent: (id) => onSwitchProviderModel(id, null),
              onManageAgents: onOpenAgentsSettings,
            ),
          ],
        );
      },
    );
  }
}

/// Quiet, zero-bloat target device switcher displayed above the Hero Composer
/// only when at least one remote Relay Node is online.
///
/// Displays at most [kMaxInlineRemoteNodes] remote pills directly (always
/// keeping the currently selected remote node visible) and collapses any
/// overflow into a `+N more` pill opening the searchable [RemoteNodesDialog].
final class _HeroTargetDeviceStrip extends StatelessWidget {
  const _HeroTargetDeviceStrip({
    required this.remoteNodes,
    required this.selectedRemoteNodeId,
    required this.uplinkAccent,
    required this.onSelectNode,
  });

  static const int kMaxInlineRemoteNodes = 3;

  final List<HubNodeInfo> remoteNodes;
  final String? selectedRemoteNodeId;
  final Color uplinkAccent;
  final ValueChanged<String?> onSelectNode;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final sorted = sortRemoteNodesForDisplay(
      remoteNodes,
      selectedNodeId: selectedRemoteNodeId,
    );
    final visibleNodes = sorted
        .take(kMaxInlineRemoteNodes)
        .toList(growable: false);
    final hiddenCount = sorted.length - visibleNodes.length;

    return Tooltip(
      message: l10n.composerTargetDeviceTooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: colors.bgSubtle.withValues(alpha: isDark ? 0.85 : 0.9),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selectedRemoteNodeId != null
                ? uplinkAccent.withValues(alpha: 0.34)
                : colors.borderSubtle.withValues(alpha: 0.65),
          ),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _TargetDevicePill(
                label: l10n.composerLocalDevice,
                icon: Icons.laptop_mac_rounded,
                selected: selectedRemoteNodeId == null,
                accent: colors.textPrimary,
                activeBg: colors.bgElevated,
                onTap: () => onSelectNode(null),
              ),
              for (final node in visibleNodes) ...[
                const SizedBox(width: 2),
                _TargetDevicePill(
                  label: node.name,
                  icon: Icons.satellite_alt_rounded,
                  selected: selectedRemoteNodeId == node.nodeId,
                  accent: uplinkAccent,
                  activeBg: uplinkAccent.withValues(
                    alpha: isDark ? 0.16 : 0.11,
                  ),
                  showLiveDot: node.online,
                  onTap: () => onSelectNode(node.nodeId),
                ),
              ],
              if (hiddenCount > 0) ...[
                const SizedBox(width: 2),
                _TargetDevicePill(
                  key: const ValueKey<String>('hero-more-devices-pill'),
                  label: l10n.composerMoreDevicesPill(hiddenCount),
                  icon: Icons.keyboard_arrow_down_rounded,
                  selected: false,
                  accent: uplinkAccent,
                  activeBg: uplinkAccent.withValues(
                    alpha: isDark ? 0.16 : 0.11,
                  ),
                  onTap: () async {
                    final picked = await RemoteNodesDialog.show(
                      context,
                      remoteNodes: sorted,
                      selectedNodeId: selectedRemoteNodeId,
                      includeLocalDevice: true,
                    );
                    if (picked != null) {
                      onSelectNode(picked.nodeId);
                    }
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _TargetDevicePill extends StatefulWidget {
  const _TargetDevicePill({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.accent,
    required this.activeBg,
    required this.onTap,
    this.showLiveDot = false,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final Color accent;
  final Color activeBg;
  final VoidCallback onTap;
  final bool showLiveDot;

  @override
  State<_TargetDevicePill> createState() => _TargetDevicePillState();
}

final class _TargetDevicePillState extends State<_TargetDevicePill> {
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
          curve: PolyglotMotion.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
          decoration: BoxDecoration(
            color: widget.selected
                ? widget.activeBg
                : (_hovered
                      ? colors.bgHover.withValues(alpha: 0.65)
                      : colors.bgHover.withValues(alpha: 0.0)),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.icon,
                size: 12,
                color: widget.selected ? widget.accent : colors.textMuted,
              ),
              const SizedBox(width: 5.5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    widget.selected ? widget.accent : colors.textSecondary,
                    size: 11.5,
                    weight: widget.selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              if (widget.showLiveDot) ...[
                const SizedBox(width: 5),
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: widget.selected ? widget.accent : colors.statusOk,
                    shape: BoxShape.circle,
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

/// Ultra-minimal icon-only bottom status strip (`01A` spec): displays only
/// quiet status dots + official provider SVGs; hovering shows full version,
/// tier (`Google AI Ultra` / `ChatGPT Plus`), and model count; clicking switches
/// or opens Settings → Agents.
final class _IconOnlyAgentStatusBar extends StatelessWidget {
  const _IconOnlyAgentStatusBar({
    required this.agentRegistry,
    required this.selectedAgentId,
    required this.onSelectAgent,
    required this.onManageAgents,
  });

  final AgentRegistry agentRegistry;
  final String selectedAgentId;
  final ValueChanged<String> onSelectAgent;
  final VoidCallback onManageAgents;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final adapters = agentRegistry.adapters;

    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: colors.bgSubtle.withValues(alpha: isDark ? 0.56 : 0.52),
        border: Border(
          top: BorderSide(
            color: colors.borderSubtle.withValues(alpha: 0.45),
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < adapters.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    _AgentStatusIconChip(
                      key: ValueKey<String>(adapters[i].id),
                      adapter: adapters[i],
                      detection: agentRegistry.detectionFor(adapters[i].id),
                      capabilities: agentRegistry.capabilitiesFor(
                        adapters[i].id,
                      ),
                      tierLabel: agentRegistry.tierLabelFor(adapters[i].id),
                      isProbing: agentRegistry.isProbing(adapters[i].id),
                      isSelected: adapters[i].id == selectedAgentId,
                      onTap: () => onSelectAgent(adapters[i].id),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          _ManageAgentsLink(onTap: onManageAgents),
        ],
      ),
    );
  }
}

final class _AgentStatusIconChip extends StatefulWidget {
  const _AgentStatusIconChip({
    super.key,
    required this.adapter,
    required this.detection,
    required this.capabilities,
    required this.tierLabel,
    required this.isProbing,
    required this.isSelected,
    required this.onTap,
  });

  final AgentAdapter adapter;
  final AgentDetectionResult? detection;
  final AgentCapabilityProfile? capabilities;
  final String? tierLabel;
  final bool isProbing;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  State<_AgentStatusIconChip> createState() => _AgentStatusIconChipState();
}

final class _AgentStatusIconChipState extends State<_AgentStatusIconChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final det = widget.detection;
    final dotColor = widget.isProbing
        ? colors.accentSecondary
        : (det == null
              ? colors.textMuted
              : (!det.installed
                    ? colors.statusDanger
                    : (det.authStatus == AgentAuthStatus.notSignedIn
                          ? colors.accentSecondary
                          : colors.statusOk)));

    final tooltipParts = <String>[widget.adapter.name];
    final ver = det?.version ?? widget.capabilities?.agentVersion;
    if (ver != null && ver.isNotEmpty) tooltipParts.add(ver);
    if (widget.tierLabel != null && widget.tierLabel!.isNotEmpty) {
      tooltipParts.add(widget.tierLabel!);
    } else if (det != null && det.statusDetail != null) {
      tooltipParts.add(det.statusDetail!);
    }
    final modelCount = widget.capabilities?.modelCount ?? 0;
    if (modelCount > 0) tooltipParts.add(context.l10n.modelsCount(modelCount));

    return Tooltip(
      message: tooltipParts.join(' · '),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: PolyglotMotion.fast(context),
            curve: PolyglotMotion.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
            decoration: BoxDecoration(
              color: widget.isSelected
                  ? colors.bgHover
                  : (_hovered
                        ? colors.bgHover.withValues(alpha: 0.6)
                        : colors.bgHover.withValues(alpha: 0.0)),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                StatusDot(
                  color: dotColor,
                  size: 5.5,
                  pulsing: widget.isProbing,
                ),
                const SizedBox(width: 5.5),
                ProviderIcon(
                  kind: widget.adapter.providerKind,
                  size: 13,
                  branded: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _ManageAgentsLink extends StatefulWidget {
  const _ManageAgentsLink({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_ManageAgentsLink> createState() => _ManageAgentsLinkState();
}

final class _ManageAgentsLinkState extends State<_ManageAgentsLink> {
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
          context.l10n.manageAgentsLink,
          style: PolyglotTypography.uiLabel(
            _hovered ? colors.accentPrimary : colors.textMuted,
            size: 11.5,
            weight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
