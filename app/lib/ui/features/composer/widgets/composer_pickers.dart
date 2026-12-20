import 'package:acp/acp.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../../agents/agent_adapter.dart';
import '../../../../agents/agent_profile.dart';
import '../../../../agents/agent_registry.dart';
import '../../../../agents/composer_attachment.dart';
import '../../../../infra/hub_protocol.dart';
import '../../../../l10n/l10n.dart';
import '../../../../services/workspace_service.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/aerospace_icons.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/provider_icon.dart';
import '../broadcast_config_tray.dart';
import 'composer_menu_primitives.dart';
import 'composer_workspace_menu.dart';

/// Normalized model choice tuple shared by the composer toolbar and model menu.
typedef ComposerModelChoice = (
  String id,
  String name,
  String? description,
  bool current,
);

/// Resolves all advertised model choices from [modelConfigOption] or
/// [legacyModels] without provider ownership filtering.
List<ComposerModelChoice> resolveAvailableComposerModelChoices({
  required ConfigOption? modelConfigOption,
  required SessionModels? legacyModels,
}) {
  if (modelConfigOption != null && modelConfigOption.options.isNotEmpty) {
    return [
      for (final choice in modelConfigOption.options)
        (
          choice.value,
          choice.name,
          choice.description,
          choice.value == modelConfigOption.currentValue,
        ),
    ];
  }
  if (legacyModels != null && legacyModels.availableModels.isNotEmpty) {
    return [
      for (final model in legacyModels.availableModels)
        (
          model.modelId,
          model.name,
          model.description,
          model.modelId == legacyModels.currentModelId,
        ),
    ];
  }
  return const <ComposerModelChoice>[];
}

/// Resolves active provider model choices after verifying they belong to
/// [agentId] (preventing stale models from another provider leaking during
/// transitions).
List<ComposerModelChoice> resolveVerifiedActiveComposerModelChoices({
  required String agentId,
  required ConfigOption? modelConfigOption,
  required SessionModels? legacyModels,
  required AgentRegistry? agentRegistry,
  required List<HubRemoteAgent> remoteAgents,
}) {
  final choices = resolveAvailableComposerModelChoices(
    modelConfigOption: modelConfigOption,
    legacyModels: legacyModels,
  );
  if (choices.isEmpty) return const <ComposerModelChoice>[];
  final owned = liveModelChoicesBelongToProvider(
    agentId: agentId,
    liveModelIds: choices.map((c) => c.$1),
    agentRegistry: agentRegistry,
    remoteAgents: remoteAgents,
  );
  return owned ? choices : const <ComposerModelChoice>[];
}

/// Opens the `+` attach context menu (Image, `@` mention, File, Folder).
Future<void> showComposerAttachMenu({
  required BuildContext context,
  required GlobalKey triggerKey,
  required bool heroMode,
  required String? workspacePath,
  required String Function() nextAttachmentId,
  required void Function(
    List<ComposerAttachment> incoming, {
    bool uploadIfRemote,
  })
  onAddAttachments,
  required void Function(ComposerAttachment folder) onAddFolder,
  required VoidCallback onInsertMentionTrigger,
}) async {
  final renderBox = triggerKey.currentContext?.findRenderObject() as RenderBox?;
  if (renderBox == null) return;
  final colors = context.colors;
  final l10n = context.l10n;

  final action = await showComposerAnchoredMenu<String>(
    context: context,
    triggerBox: renderBox,
    preferAbove: !heroMode,
    minWidth: 224,
    maxWidth: 260,
    children: [
      ComposerMenuSectionHeader(label: l10n.composerAddContextHeading),
      ComposerAnchoredMenuItem(
        onTap: () => Navigator.of(context).pop('image'),
        child: Row(
          children: [
            Icon(Icons.image_outlined, size: 15, color: colors.textSecondary),
            const SizedBox(width: 9),
            Text(
              l10n.composerAttachImage,
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 12.5,
              ),
            ),
          ],
        ),
      ),
      if (workspacePath != null && workspacePath.isNotEmpty)
        ComposerAnchoredMenuItem(
          onTap: () => Navigator.of(context).pop('mention'),
          child: Row(
            children: [
              Icon(
                Icons.alternate_email_rounded,
                size: 15,
                color: colors.textSecondary,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  l10n.composerRefFileOrFolder,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12.5,
                  ),
                ),
              ),
              Text(
                '@',
                style: PolyglotTypography.mono(colors.textMuted, size: 11),
              ),
            ],
          ),
        ),
      ComposerAnchoredMenuItem(
        onTap: () => Navigator.of(context).pop('file'),
        child: Row(
          children: [
            Icon(PolyglotIcons.changes, size: 15, color: colors.textSecondary),
            const SizedBox(width: 9),
            Text(
              l10n.composerAttachFile,
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 12.5,
              ),
            ),
          ],
        ),
      ),
      ComposerAnchoredMenuItem(
        onTap: () => Navigator.of(context).pop('folder'),
        child: Row(
          children: [
            Icon(PolyglotIcons.folder, size: 15, color: colors.textSecondary),
            const SizedBox(width: 9),
            Text(
              l10n.composerAttachFolder,
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 12.5,
              ),
            ),
          ],
        ),
      ),
    ],
  );

  if (action == null || !context.mounted) return;
  switch (action) {
    case 'image':
      final files = await openFiles(
        acceptedTypeGroups: [
          XTypeGroup(
            label: l10n.composerImagesPickerLabel,
            extensions: const ['png', 'jpg', 'jpeg', 'webp', 'gif'],
          ),
        ],
        confirmButtonText: l10n.composerAttachImageConfirm,
      );
      for (final xf in files) {
        final bytes = await xf.readAsBytes();
        final ext = p.extension(xf.name).toLowerCase();
        final mime = switch (ext) {
          '.jpg' || '.jpeg' => 'image/jpeg',
          '.webp' => 'image/webp',
          '.gif' => 'image/gif',
          _ => 'image/png',
        };
        if (!context.mounted) return;
        onAddAttachments(<ComposerAttachment>[
          ComposerAttachment.image(
            id: nextAttachmentId(),
            displayName: xf.name,
            mimeType: mime,
            bytes: bytes,
            path: xf.path,
          ),
        ], uploadIfRemote: true);
      }
    case 'mention':
      onInsertMentionTrigger();
    case 'file':
      final initialDir = (workspacePath != null && workspacePath.isNotEmpty)
          ? workspacePath
          : null;
      final files = await openFiles(
        initialDirectory: initialDir,
        confirmButtonText: l10n.composerAttachFileConfirm,
      );
      for (final xf in files) {
        final len = await xf.length();
        if (!context.mounted) return;
        onAddAttachments(<ComposerAttachment>[
          ComposerAttachment.file(
            id: nextAttachmentId(),
            absolutePath: xf.path,
            byteSize: len,
          ),
        ], uploadIfRemote: true);
      }
    case 'folder':
      final initialDir = (workspacePath != null && workspacePath.isNotEmpty)
          ? workspacePath
          : null;
      final dir = await getDirectoryPath(
        initialDirectory: initialDir,
        confirmButtonText: l10n.composerAttachFolderConfirm,
      );
      if (dir != null && dir.trim().isNotEmpty && context.mounted) {
        onAddFolder(
          ComposerAttachment.folder(id: nextAttachmentId(), absolutePath: dir),
        );
      }
  }
}

/// Opens the searchable, device-aware workspace and remote target picker.
Future<void> showComposerWorkspaceMenu({
  required BuildContext context,
  required GlobalKey triggerKey,
  required bool heroMode,
  required List<HubNodeInfo> remoteNodes,
  required String? selectedRemoteNodeId,
  required String? workspacePath,
  required List<WorkspaceEntry> recentWorkspaces,
  required ValueChanged<String>? onSelectWorkspace,
  required void Function(String? nodeId, {String? workspacePath})?
  onSelectRemoteTarget,
}) async {
  if (onSelectWorkspace == null && onSelectRemoteTarget == null) return;
  final renderBox = triggerKey.currentContext?.findRenderObject() as RenderBox?;
  if (renderBox == null) return;

  final l10n = context.l10n;
  final selected =
      await showComposerAnchoredMenu<
        ({String? nodeId, String path, bool browse})
      >(
        context: context,
        triggerBox: renderBox,
        preferAbove: !heroMode,
        minWidth: 312,
        maxWidth: 380,
        children: [
          ComposerSearchableWorkspaceMenuBody(
            remoteNodes: remoteNodes,
            initialNodeId: selectedRemoteNodeId,
            currentWorkspacePath: workspacePath,
            recentWorkspaces: recentWorkspaces,
            canSwitchDevice: onSelectRemoteTarget != null,
            onSelect: (result) => Navigator.of(context).pop(result),
          ),
        ],
      );

  if (selected == null || !context.mounted) return;
  if (selected.browse) {
    final initialDir =
        (selectedRemoteNodeId == null &&
            workspacePath != null &&
            workspacePath.isNotEmpty)
        ? workspacePath
        : null;
    final chosen = await getDirectoryPath(
      initialDirectory: initialDir,
      confirmButtonText: l10n.commonSelectWorkspace,
    );
    if (chosen != null && chosen.trim().isNotEmpty) {
      if (onSelectRemoteTarget != null && selectedRemoteNodeId != null) {
        onSelectRemoteTarget(null, workspacePath: chosen);
      } else {
        onSelectWorkspace?.call(chosen);
      }
    }
    return;
  }
  if (onSelectRemoteTarget != null) {
    onSelectRemoteTarget(selected.nodeId, workspacePath: selected.path);
  } else if (selected.nodeId == null) {
    onSelectWorkspace?.call(selected.path);
  }
}

/// Opens the unified Provider + Model picker grouped by provider
/// (`Antigravity`, `Codex`, Custom ACP, or remote node agents).
Future<void> showComposerModelMenu({
  required BuildContext context,
  required GlobalKey triggerKey,
  required bool heroMode,
  required bool isBusy,
  required String agentId,
  required String agentName,
  required AgentRegistry? agentRegistry,
  required List<HubRemoteAgent> remoteAgents,
  required ConfigOption? modelConfigOption,
  required SessionModels? legacyModels,
  required ValueChanged<String>? onSelectModel,
  required void Function(String agentId, String? modelId)?
  onSwitchProviderModel,
  required VoidCallback? onAddCustomAgent,
}) async {
  final renderBox = triggerKey.currentContext?.findRenderObject() as RenderBox?;
  if (renderBox == null) return;
  final colors = context.colors;
  final l10n = context.l10n;

  List<ComposerModelChoice> verifiedActiveModels() =>
      resolveVerifiedActiveComposerModelChoices(
        agentId: agentId,
        modelConfigOption: modelConfigOption,
        legacyModels: legacyModels,
        agentRegistry: agentRegistry,
        remoteAgents: remoteAgents,
      );

  final rows = <Widget>[];

  if (remoteAgents.isNotEmpty && onSwitchProviderModel != null) {
    final agents = isBusy
        ? remoteAgents.where((a) => a.id == agentId).toList(growable: false)
        : remoteAgents;
    for (var i = 0; i < agents.length; i++) {
      final agent = agents[i];
      final isActiveProvider = agent.id == agentId;
      final kind = AgentProviderKind.fromWire(
        agent.providerKind.isNotEmpty ? agent.providerKind : agent.id,
      );
      final available = agent.installed || isActiveProvider;

      final List<ComposerModelChoice> models;
      final verifiedLiveModels = (isActiveProvider && agent.installed)
          ? verifiedActiveModels()
          : const <ComposerModelChoice>[];
      if (verifiedLiveModels.isNotEmpty) {
        models = verifiedLiveModels;
      } else {
        HubRemoteConfigOption? modelOpt;
        for (final opt in agent.configOptions) {
          final cat = opt.category?.toLowerCase().trim() ?? '';
          final oid = opt.id.toLowerCase().trim();
          if (cat == 'model' || oid == 'model') {
            modelOpt = opt;
            break;
          }
        }
        models = modelOpt != null && modelOpt.options.isNotEmpty
            ? [
                for (final c in modelOpt.options)
                  (c.value, c.name, c.description, false),
              ]
            : [
                (
                  '',
                  agent.name,
                  available
                      ? (agent.version ?? l10n.composerDefaultModelDesc)
                      : 'Not installed on remote node',
                  isActiveProvider,
                ),
              ];
      }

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
              ProviderIcon(kind: kind, size: 12, branded: available),
              const SizedBox(width: 6),
              Text(
                agent.name.toUpperCase(),
                style: PolyglotTypography.mono(
                  colors.textMuted,
                  size: 10,
                  weight: FontWeight.w500,
                ),
              ),
              if (!available) ...[
                const Spacer(),
                Text(
                  'UNAVAILABLE',
                  style: PolyglotTypography.mono(
                    colors.textMuted.withValues(alpha: 0.7),
                    size: 9.5,
                  ),
                ),
              ] else if (isBusy) ...[
                const Spacer(),
                Text(
                  l10n.composerNextPromptTag,
                  style: PolyglotTypography.mono(
                    colors.accentPrimary.withValues(alpha: 0.9),
                    size: 9.5,
                  ),
                ),
              ] else if (agent.tierLabel != null &&
                  agent.tierLabel!.isNotEmpty) ...[
                const Spacer(),
                Text(
                  agent.tierLabel!,
                  style: PolyglotTypography.mono(
                    colors.statusOk.withValues(alpha: 0.85),
                    size: 9.5,
                  ),
                ),
              ] else if (agent.version != null &&
                  agent.version!.isNotEmpty) ...[
                const Spacer(),
                Text(
                  agent.version!,
                  style: PolyglotTypography.mono(colors.textMuted, size: 9.5),
                ),
              ],
            ],
          ),
        ),
      );

      for (final (id, name, desc, isCurrent) in models) {
        rows.add(
          Opacity(
            opacity: available ? 1.0 : 0.45,
            child: ComposerAnchoredMenuItem(
              selected: isActiveProvider && isCurrent,
              onTap: available
                  ? () => Navigator.of(context).pop<(String, String?)>((
                      agent.id,
                      id.isEmpty ? null : id,
                    ))
                  : null,
              child: _ModelMenuRowContent(
                name: name,
                description: desc,
                selected: isActiveProvider && isCurrent,
              ),
            ),
          ),
        );
      }
    }
  } else if (agentRegistry != null && onSwitchProviderModel != null) {
    // While a turn is running, keep switching within the active provider so
    // the new model takes effect cleanly on the next prompt without tearing
    // down the active child process.
    final adapters = isBusy
        ? agentRegistry.adapters
              .where((a) => a.id == agentId)
              .toList(growable: false)
        : agentRegistry.adapters;
    for (var i = 0; i < adapters.length; i++) {
      final adapter = adapters[i];
      final isActiveProvider = adapter.id == agentId;
      final rawCached = agentRegistry.capabilitiesFor(adapter.id);
      final cached = (rawCached != null && rawCached.agentId == adapter.id)
          ? rawCached
          : null;
      final detection = agentRegistry.detectionFor(adapter.id);
      final isInstalled = detection?.installed ?? true;
      final tier = agentRegistry.tierLabelFor(adapter.id);

      final List<ComposerModelChoice> models;
      final verifiedLiveModels = (isActiveProvider && isInstalled)
          ? verifiedActiveModels()
          : const <ComposerModelChoice>[];
      if (verifiedLiveModels.isNotEmpty) {
        models = verifiedLiveModels;
      } else {
        final opt = cached?.optionForSlot(AgentConfigSlot.model);
        models = opt != null && opt.options.isNotEmpty
            ? [
                for (final c in opt.options)
                  (c.value, c.name, c.description, false),
              ]
            : [
                (
                  adapter.id,
                  adapter.name,
                  l10n.composerDefaultModelDesc,
                  isActiveProvider,
                ),
              ];
      }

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
                kind: adapter.providerKind,
                size: 12,
                branded: true,
              ),
              const SizedBox(width: 6),
              Text(
                adapter.name.toUpperCase(),
                style: PolyglotTypography.mono(
                  colors.textMuted,
                  size: 10,
                  weight: FontWeight.w500,
                ),
              ),
              if (isBusy) ...[
                const Spacer(),
                Text(
                  l10n.composerNextPromptTag,
                  style: PolyglotTypography.mono(
                    colors.accentPrimary.withValues(alpha: 0.9),
                    size: 9.5,
                  ),
                ),
              ] else if (tier != null && tier.isNotEmpty) ...[
                const Spacer(),
                Text(
                  tier,
                  style: PolyglotTypography.mono(
                    colors.statusOk.withValues(alpha: 0.85),
                    size: 9.5,
                  ),
                ),
              ],
            ],
          ),
        ),
      );

      for (final (id, name, desc, isCurrent) in models) {
        rows.add(
          ComposerAnchoredMenuItem(
            selected: isActiveProvider && isCurrent,
            onTap: () =>
                Navigator.of(context).pop<(String, String?)>((adapter.id, id)),
            child: _ModelMenuRowContent(
              name: name,
              description: desc,
              selected: isActiveProvider && isCurrent,
            ),
          ),
        );
      }
    }

    if (!isBusy && onAddCustomAgent != null) {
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
        ComposerAnchoredMenuItem(
          onTap: () =>
              Navigator.of(context).pop<(String, String?)>(('__add__', null)),
          child: Row(
            children: [
              Icon(
                PolyglotIcons.newSession,
                size: 14,
                color: colors.accentPrimary,
              ),
              const SizedBox(width: 8),
              Text(
                l10n.cmdAddCustomAgent,
                style: PolyglotTypography.uiLabel(
                  colors.accentPrimary,
                  size: 12,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      );
    }
  }

  if (rows.isNotEmpty) {
    final picked = await showComposerAnchoredMenu<(String, String?)>(
      context: context,
      triggerBox: renderBox,
      preferAbove: !heroMode,
      minWidth: 276,
      maxWidth: 340,
      children: rows,
    );
    if (picked == null || !context.mounted) return;
    final (pickedAgentId, pickedModelId) = picked;
    if (pickedAgentId == '__add__') {
      onAddCustomAgent?.call();
      return;
    }
    if (pickedAgentId == agentId &&
        pickedModelId != null &&
        onSelectModel != null) {
      onSelectModel.call(pickedModelId);
    } else {
      onSwitchProviderModel?.call(pickedAgentId, pickedModelId);
    }
    return;
  }

  // Fallback single-provider model menu when registry isn't passed (e.g., isolated tests).
  final options = verifiedActiveModels();
  if (onSelectModel == null || options.isEmpty) return;

  final selected = await showComposerAnchoredMenu<String>(
    context: context,
    triggerBox: renderBox,
    preferAbove: !heroMode,
    minWidth: 260,
    maxWidth: 330,
    children: [
      ComposerMenuSectionHeader(
        label: l10n.composerModelMenuHeading(agentName.toUpperCase()),
        trailing: l10n.composerModelsAvailable(options.length),
      ),
      for (final (id, name, desc, isCurrent) in options)
        ComposerAnchoredMenuItem(
          selected: isCurrent,
          onTap: () => Navigator.of(context).pop<String>(id),
          child: _ModelMenuRowContent(
            name: name,
            description: desc,
            selected: isCurrent,
          ),
        ),
    ],
  );

  if (selected != null) {
    onSelectModel(selected);
  }
}

/// Opens the dynamic N-level Reasoning Effort popover with programmatic silver
/// moon phases + tucked-in Codex `Fast mode` toggle.
Future<void> showComposerThoughtLevelMenu({
  required BuildContext context,
  required GlobalKey triggerKey,
  required bool heroMode,
  required bool isBusy,
  required String agentName,
  required ConfigOption? thoughtLevelConfigOption,
  required ValueChanged<String>? onSelectThoughtLevel,
  required ConfigOption? speedConfigOption,
  required bool isFastModeEnabled,
  required ValueChanged<bool>? onToggleFastMode,
}) async {
  final opt = thoughtLevelConfigOption;
  final onSelect = onSelectThoughtLevel;
  if (opt == null || opt.options.isEmpty || onSelect == null) return;

  final renderBox = triggerKey.currentContext?.findRenderObject() as RenderBox?;
  if (renderBox == null) return;
  final colors = context.colors;
  final l10n = context.l10n;
  final hasSpeed = speedConfigOption != null && onToggleFastMode != null;

  final selected = await showComposerAnchoredMenu<String>(
    context: context,
    triggerBox: renderBox,
    preferAbove: !heroMode,
    minWidth: 248,
    maxWidth: 296,
    children: [
      ComposerMenuSectionHeader(
        label: l10n.composerEffortMenuHeading(agentName.toUpperCase()),
        trailing: isBusy
            ? l10n.composerNextPromptTag
            : l10n.composerEffortLevelsCount(opt.options.length),
      ),
      for (final choice in opt.options)
        ComposerAnchoredMenuItem(
          selected: choice.value == opt.currentValue,
          onTap: () => Navigator.of(context).pop<String>(choice.value),
          child: Row(
            children: [
              LunarPhaseIcon(
                phase: lunarPhaseForOption(opt.options, choice.value),
                size: 15,
                glowActive: choice.value == opt.currentValue,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      choice.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: choice.value == opt.currentValue
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                    if (choice.description != null &&
                        choice.description!.isNotEmpty)
                      Text(
                        choice.description!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 10.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                  ],
                ),
              ),
              if (choice.value == opt.currentValue)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Icon(
                    PolyglotIcons.check,
                    size: 14,
                    color: colors.statusOk,
                  ),
                ),
            ],
          ),
        ),
      if (hasSpeed) ...[
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 10),
          child: Divider(
            height: 1,
            thickness: 1,
            color: colors.borderSubtle.withValues(alpha: 0.45),
          ),
        ),
        ComposerAnchoredMenuItem(
          onTap: () => Navigator.of(context).pop<String>('__toggle_fast__'),
          child: Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: colors.accentSecondary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Center(
                  child: FastBoltGlyph(
                    color: colors.accentSecondary,
                    size: 12,
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.composerFastModeTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      l10n.composerFastModeSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 10.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              ComposerMiniToggleSwitch(
                value: isFastModeEnabled,
                activeColor: colors.accentSecondary,
              ),
            ],
          ),
        ),
      ],
    ],
  );

  if (selected == null) return;
  if (selected == '__toggle_fast__') {
    onToggleFastMode?.call(!isFastModeEnabled);
  } else {
    onSelect(selected);
  }
}

/// Opens the semantically grouped Approval Level vs. Workflow (`Plan`) popover,
/// including Codex's separate `collaboration_mode` (`Plan`) switch.
Future<void> showComposerModeMenu({
  required BuildContext context,
  required GlobalKey triggerKey,
  required bool heroMode,
  required String? currentModeId,
  required List<ModeInfo> availableModes,
  required ValueChanged<String>? onSelectMode,
  required ConfigOption? collaborationModeConfigOption,
  required bool isCollaborationPlanEnabled,
  required ValueChanged<bool>? onToggleCollaborationPlan,
}) async {
  final onSelect = onSelectMode;
  if (onSelect == null) return;

  final renderBox = triggerKey.currentContext?.findRenderObject() as RenderBox?;
  if (renderBox == null) return;
  final colors = context.colors;
  final l10n = context.l10n;
  final bypassColor = context.isDark
      ? const Color(0xFFF59E0B)
      : const Color(0xFFD97706);

  final approvalModes = <ModeInfo>[];
  final workflowModes = <ModeInfo>[];
  var hasBypassMode = false;
  for (final mode in availableModes) {
    if (mode.id == SessionSnapshot.bypassPermissionsModeId) {
      hasBypassMode = true;
    }
    if (approvalModeKindForId(mode.id) == ApprovalModeKind.plan) {
      workflowModes.add(mode);
    } else {
      approvalModes.add(mode);
    }
  }
  if (!hasBypassMode) {
    approvalModes.add(
      ModeInfo(
        id: SessionSnapshot.bypassPermissionsModeId,
        name: l10n.settingsModeBypassPermissions,
        description: l10n.composerBypassPermissionsDesc,
      ),
    );
  }
  final hasSeparateCollabPlan =
      collaborationModeConfigOption != null &&
      onToggleCollaborationPlan != null;

  Widget buildModeRow(ModeInfo mode) {
    final isSelected = mode.id == currentModeId;
    final kind = approvalModeKindForId(mode.id);
    final isBypass = kind == ApprovalModeKind.bypass;
    final displayName =
        mode.id == SessionSnapshot.bypassPermissionsModeId ||
            mode.name == SessionSnapshot.bypassPermissionsModeLabel
        ? l10n.settingsModeBypassPermissions
        : mode.name;
    final iconColor = isBypass
        ? bypassColor
        : (isSelected
              ? colors.accentPrimary
              : (kind == ApprovalModeKind.plan
                    ? colors.accentSecondary
                    : colors.textSecondary));
    return ComposerAnchoredMenuItem(
      selected: isSelected,
      onTap: () => Navigator.of(context).pop<String>(mode.id),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1.5),
            child: AnimatedApprovalModeIcon(
              kind: kind,
              color: iconColor,
              size: 15,
              glowActive: isSelected || isBypass,
              glowIntensity: isSelected ? 0.9 : 0.6,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    isBypass && isSelected ? bypassColor : colors.textPrimary,
                    size: 12.5,
                    weight: isSelected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                if (mode.description != null && mode.description!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(
                      mode.description!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 10.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (isSelected)
            Padding(
              padding: const EdgeInsets.only(left: 8, top: 2),
              child: Icon(
                PolyglotIcons.check,
                size: 14,
                color: colors.accentPrimary,
              ),
            ),
        ],
      ),
    );
  }

  final selected = await showComposerAnchoredMenu<String>(
    context: context,
    triggerBox: renderBox,
    preferAbove: !heroMode,
    minWidth: 278,
    maxWidth: 340,
    children: [
      if (approvalModes.isNotEmpty) ...[
        ComposerMenuSectionHeader(label: l10n.composerApprovalLevelHeading),
        for (final mode in approvalModes) buildModeRow(mode),
      ],
      if (approvalModes.isNotEmpty &&
          (workflowModes.isNotEmpty || hasSeparateCollabPlan))
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
          child: Divider(
            height: 1,
            thickness: 1,
            color: colors.borderSubtle.withValues(alpha: 0.45),
          ),
        ),
      if (workflowModes.isNotEmpty) ...[
        ComposerMenuSectionHeader(label: l10n.composerWorkflowHeading),
        for (final mode in workflowModes) buildModeRow(mode),
      ],
      if (hasSeparateCollabPlan) ...[
        if (workflowModes.isEmpty)
          ComposerMenuSectionHeader(label: l10n.composerWorkflowHeading),
        ComposerAnchoredMenuItem(
          selected: isCollaborationPlanEnabled,
          onTap: () => Navigator.of(context).pop<String>('__toggle_plan__'),
          child: Row(
            children: [
              PlanRouteIcon(
                color: isCollaborationPlanEnabled
                    ? colors.accentPrimary
                    : colors.accentSecondary,
                size: 15,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.composerPlanWorkflowTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      l10n.composerPlanWorkflowSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 10.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              ComposerMiniToggleSwitch(
                value: isCollaborationPlanEnabled,
                activeColor: colors.accentPrimary,
              ),
            ],
          ),
        ),
      ],
    ],
  );

  if (selected == null) return;
  if (selected == '__toggle_plan__') {
    onToggleCollaborationPlan?.call(!isCollaborationPlanEnabled);
  } else {
    onSelect(selected);
  }
}

final class _ModelMenuRowContent extends StatelessWidget {
  const _ModelMenuRowContent({
    required this.name,
    required this.description,
    required this.selected,
  });

  final String name;
  final String? description;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
              if (description != null && description!.isNotEmpty)
                Text(
                  description!,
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
        if (selected)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Icon(
              PolyglotIcons.check,
              size: 14,
              color: colors.accentPrimary,
            ),
          ),
      ],
    );
  }
}
