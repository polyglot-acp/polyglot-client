import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../agents/agent_adapter.dart';
import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/app_paths.dart';
import '../../infra/desktop_notifier.dart';
import '../../infra/desktop_window.dart';
import '../../infra/diagnostics_bundle.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/log_buffer.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/built_in_browser_service.dart';
import '../../services/command_registry.dart';
import '../../services/computer_use_service.dart';
import '../../services/external_mcp_service.dart';
import '../../services/hooks_config_service.dart';
import '../../services/hub_relay_service.dart';
import '../../services/pet_runtime_service.dart';
import '../../services/skills_registry.dart';
import '../../services/web_chip_yaml_plugin.dart';
import '../../services/workspace_service.dart';
import '../../session/session_controller.dart';
import '../../session/session_manager.dart';
import '../../session/transcript_exporter.dart';
import '../../session/transcript_models.dart';
import '../features/composer/composer_overlays.dart';
import '../features/preview/image_lightbox_dialog.dart';
import '../features/preview/plugins/image_media_preview_plugin.dart';
import '../features/preview/preview_plugin.dart';
import '../features/review/fork_review_dialog.dart';
import '../features/settings/agent_auth_dialog.dart';
import '../features/settings/settings_dialog.dart';
import '../features/settings/shortcuts_settings_tab.dart';
import '../features/transcript/transcript_export_dialog.dart';
import 'context_panel.dart';
import 'quick_prompt_coordinator.dart';
import 'remote_shell_coordinator.dart';

/// Builds the combined list of local and remote session reference options
/// shown in the `@` composer mention picker.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell`.
List<SessionReferenceOption> buildAvailableSessionReferences({
  required SessionManager sessionManager,
  required WorkspaceService workspaceService,
  required RemoteShellCoordinator remoteCoordinator,
  String? excludeSessionId,
  String? excludeRemoteNodeId,
}) {
  final result = <SessionReferenceOption>[];
  for (final c in sessionManager.sessions) {
    final st = c.state;
    if (excludeRemoteNodeId == null &&
        excludeSessionId != null &&
        st.id == excludeSessionId) {
      continue;
    }
    final owner = st.hasWorkspace
        ? workspaceService.resolveProjectForWorkspace(st.workspacePath)
        : null;
    final wsInfo = st.hasWorkspace
        ? workspaceService.resolveWorkspaceInfo(st.workspacePath)
        : null;
    result.add(
      SessionReferenceOption(
        id: st.id,
        title: st.displayTitle,
        projectName: owner?.displayName,
        workspacePath: st.hasWorkspace ? st.workspacePath : null,
        worktreeBranch: wsInfo?.branch,
        agentId: st.agentProfileId,
      ),
    );
  }
  for (final node in remoteCoordinator.remoteNodes) {
    final projectById = <String, String>{
      for (final p in node.projects) p.id: p.displayName,
    };
    for (final s in node.sessions) {
      if (excludeRemoteNodeId == node.nodeId &&
          excludeSessionId != null &&
          s.id == excludeSessionId) {
        continue;
      }
      result.add(
        SessionReferenceOption(
          id: s.id,
          title: s.title,
          projectName: s.projectId != null ? projectById[s.projectId!] : null,
          workspacePath: s.workspacePath,
          worktreeBranch: s.worktreeBranch,
          agentId: s.agentId,
          remoteNodeId: node.nodeId,
          remoteNodeName: node.name,
        ),
      );
    }
  }
  return List<SessionReferenceOption>.unmodifiable(result);
}

/// Returns the set of all currently known local and remote session IDs.
Set<String> buildExistingSessionIds({
  required SessionManager sessionManager,
  required RemoteShellCoordinator remoteCoordinator,
}) => <String>{
  for (final s in sessionManager.sessions) s.state.id,
  for (final node in remoteCoordinator.remoteNodes)
    for (final s in node.sessions) s.id,
};

/// Normalizes image paths, HTTP(S) URLs, and embedded `data:image` URIs.
String normalizeShellImageSource(String raw) {
  final trimmed = raw.trim();
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('data:') ||
      lower.startsWith('http://') ||
      lower.startsWith('https://')) {
    return trimmed;
  }
  final dataIdx = lower.indexOf('data:image');
  if (dataIdx > 0) {
    return trimmed.substring(dataIdx).replaceAll('\\', '/');
  }
  return trimmed;
}

/// Opens a clicked file/directory/image link either in the OS default app,
/// external editor, or the docked Review preview pane according to settings.
void openShellFileLink({
  required FileLinkTarget target,
  required AppSettings settings,
  required SessionManager sessionManager,
  required WorkspaceService workspaceService,
  required RemoteShellCoordinator remoteCoordinator,
  required FilePreviewRequest? activePreviewRequest,
  required ValueChanged<FilePreviewRequest> onOpenInReviewPreview,
}) {
  final remoteCtx = remoteCoordinator.resolvePreviewContext(
    activePreviewRequest,
  );
  final isRemoteTarget = remoteCtx.isRemote;
  final ws = isRemoteTarget
      ? remoteCtx.workspacePath
      : (sessionManager.activeSession?.state.workspacePath ??
            workspaceService.activeWorkspacePath);
  final normalized = normalizeShellImageSource(target.path);
  final lower = normalized.toLowerCase();
  final isRemoteOrData =
      lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('data:');
  final desc = FilePreviewDescriptor.fromPath(normalized);
  final isImageTarget =
      desc.isImage ||
      desc.isSvg ||
      lower.startsWith('data:image/') ||
      PolyglotImageCodec.isSvgSource(normalized);

  if (!isRemoteOrData && !isRemoteTarget) {
    final resolvedLocal = DesktopWindow.resolveLocalPath(
      normalized,
      workspacePath: ws,
    );
    if (FileSystemEntity.isDirectorySync(resolvedLocal)) {
      unawaited(DesktopWindow.openInDefaultApp(resolvedLocal));
      return;
    }
  }

  if (!isRemoteTarget &&
      !settings.openFileLinksInPreview &&
      !isRemoteOrData &&
      !isImageTarget) {
    unawaited(
      DesktopWindow.openInExternalEditor(
        target.path,
        workspacePath: ws,
        line: target.startLine,
        editorCommandTemplate: settings.effectiveExternalEditorCommand,
      ),
    );
    return;
  }

  onOpenInReviewPreview(
    FilePreviewRequest(
      path: normalized,
      workspacePath: ws,
      startLine: target.startLine,
      endLine: target.endLine,
      remoteNodeId: isRemoteOrData ? null : remoteCtx.nodeId,
      remoteNodeName: isRemoteOrData ? null : remoteCtx.nodeName,
      displayNameOverride: PolyglotImageCodec.isDataUri(normalized)
          ? PolyglotImageCodec.displayNameForDataUri(normalized)
          : null,
    ),
  );
}

/// Routes a gallery/image click into the docked Review preview pane.
void openShellImageLightboxItems({
  required List<LightboxImageItem> items,
  required int initialIndex,
  required SessionManager sessionManager,
  required WorkspaceService workspaceService,
  required RemoteShellCoordinator remoteCoordinator,
  required FilePreviewRequest? activePreviewRequest,
  required ValueChanged<FilePreviewRequest> onOpenInReviewPreview,
}) {
  if (items.isEmpty) return;
  final remoteCtx = remoteCoordinator.resolvePreviewContext(
    activePreviewRequest,
  );
  final isRemoteTarget = remoteCtx.isRemote;
  final ws = isRemoteTarget
      ? remoteCtx.workspacePath
      : (sessionManager.activeSession?.state.workspacePath ??
            workspaceService.activeWorkspacePath);
  final safeIndex = initialIndex.clamp(0, items.length - 1);
  final item = items[safeIndex];
  final rawSource = (item.url != null && item.url!.trim().isNotEmpty)
      ? normalizeShellImageSource(item.url!)
      : (item.path != null && item.path!.trim().isNotEmpty)
      ? normalizeShellImageSource(item.path!)
      : item.effectiveDisplayName;
  final isRemoteUrlOrData =
      PolyglotImageCodec.isRemoteUrl(rawSource) ||
      PolyglotImageCodec.isDataUri(rawSource);

  onOpenInReviewPreview(
    FilePreviewRequest(
      path: rawSource,
      workspacePath: ws,
      inlineBytes: item.bytes,
      remoteNodeId: isRemoteUrlOrData ? null : remoteCtx.nodeId,
      remoteNodeName: isRemoteUrlOrData ? null : remoteCtx.nodeName,
      displayNameOverride: item.effectiveDisplayName,
    ),
  );
}

/// Opens a standalone full-screen [ImageLightboxDialog] for a single local,
/// remote, URL, or inline-byte image.
void openShellSingleImageLightbox({
  required BuildContext context,
  required bool Function() isMounted,
  required String pathOrUrl,
  required Uint8List? bytes,
  required String? displayName,
  required AppSettings settings,
  required SessionManager sessionManager,
  required WorkspaceService workspaceService,
  required RemoteShellCoordinator remoteCoordinator,
  required FilePreviewRequest? activePreviewRequest,
}) {
  final normalized = normalizeShellImageSource(pathOrUrl);
  final isRemoteOrData =
      PolyglotImageCodec.isRemoteUrl(normalized) ||
      PolyglotImageCodec.isDataUri(normalized);
  final remoteCtx = remoteCoordinator.resolvePreviewContext(
    activePreviewRequest,
  );
  if (bytes == null &&
      !isRemoteOrData &&
      remoteCtx.isRemote &&
      remoteCoordinator.isConnected) {
    unawaited(() async {
      final item = await remoteCoordinator.loadRemoteLightboxItem(
        normalizedPath: normalized,
        previewContext: remoteCtx,
        displayName: displayName,
      );
      if (!isMounted() || item == null) return;
      if (!context.mounted) return;
      await ImageLightboxDialog.show(
        context,
        items: [item],
        initialIndex: 0,
        workspacePath: remoteCtx.workspacePath,
        settings: settings,
      );
    }());
    return;
  }
  final ws =
      sessionManager.activeSession?.state.workspacePath ??
      workspaceService.activeWorkspacePath;
  unawaited(
    ImageLightboxDialog.show(
      context,
      items: [
        LightboxImageItem(
          displayName:
              displayName ??
              (PolyglotImageCodec.isDataUri(normalized)
                  ? PolyglotImageCodec.displayNameForDataUri(normalized)
                  : normalized.split(RegExp(r'[/\\]')).last),
          path: (isRemoteOrData || remoteCtx.isRemote)
              ? null
              : DesktopWindow.resolveLocalPath(normalized, workspacePath: ws),
          url: isRemoteOrData ? normalized : null,
          bytes: bytes,
        ),
      ],
      initialIndex: 0,
      workspacePath: ws,
      settings: settings,
    ),
  );
}

/// Resolves a permission decision (`allow`, `allow_always`, `reject`, or
/// explicit [optionId]) against a local session's active permission prompt.
void resolveSessionPermissionDecision({
  required SessionManager sessionManager,
  required String sessionId,
  required String decision,
  String? optionId,
}) {
  SessionController? session;
  for (final s in sessionManager.sessions) {
    if (s.state.id == sessionId) {
      session = s;
      break;
    }
  }
  final pending = session?.state.pendingPermission;
  if (session == null || pending == null) return;
  if (optionId != null && optionId.isNotEmpty) {
    session.respondToPermission(PermissionSelected(optionId));
    return;
  }
  switch (decision) {
    case 'allow':
      final opt = pending.request.primaryAllowOption;
      if (opt != null) {
        session.respondToPermission(PermissionSelected(opt.optionId));
      }
    case 'allow_always':
      final opt =
          pending.request.primaryAllowAlwaysOption ??
          pending.request.primaryAllowOption;
      if (opt != null) {
        session.respondToPermission(PermissionSelected(opt.optionId));
      }
    default:
      final rej = pending.request.primaryRejectOption;
      if (rej != null) {
        session.respondToPermission(PermissionSelected(rej.optionId));
      } else {
        session.respondToPermission(const PermissionCancelled());
      }
  }
}

/// Emits an OS desktop notification for a pending permission request when the
/// main window is not currently focused.
void notifyPermissionIfUnfocused({
  required PermissionRequest request,
  required bool isWindowFocused,
  required AppLocalizations l10n,
}) {
  if (isWindowFocused) return;
  final detail =
      request.title ??
      request.commandPreview ??
      l10n.approvalNotificationFallback;
  unawaited(
    DesktopNotifier.notify(title: l10n.approvalNotificationTitle, body: detail),
  );
}

/// Selects a model for an active local session and probes missing thought-level
/// metadata when disconnected.
void selectSessionModel({
  required SessionController session,
  required String modelId,
  required AgentRegistry agentRegistry,
  required SettingsService settingsService,
}) {
  final cached = agentRegistry.capabilitiesFor(session.profile.id);
  unawaited(
    settingsService.setPreferredModelId(modelId, agentId: session.profile.id),
  );
  unawaited(session.selectModel(modelId, cachedCapabilities: cached));
  if (!session.state.isConnected &&
      (cached == null || !cached.hasThoughtLevelMetadataForModel(modelId))) {
    unawaited(
      agentRegistry.probeModelThoughtLevels(
        session.profile.id,
        workingDirectory: session.state.workspacePath,
      ),
    );
  }
}

/// Switches a local session to another ACP provider/model while preserving
/// bypass-permissions state and persisting user preferences.
void switchSessionProviderModel({
  required SessionController session,
  required String agentId,
  required String? modelId,
  required AgentRegistry agentRegistry,
  required SettingsService settingsService,
}) {
  final adapter = agentRegistry.adapterById(agentId);
  if (adapter == null) return;
  if (agentId == session.profile.id) {
    if (modelId != null) {
      selectSessionModel(
        session: session,
        modelId: modelId,
        agentRegistry: agentRegistry,
        settingsService: settingsService,
      );
    }
    return;
  }
  final settings = settingsService.settings;
  final override = settings.executableOverrideFor(agentId);
  final cached = agentRegistry.capabilitiesFor(agentId);
  final effectiveModel = modelId ?? settings.preferredModelForAgent(agentId);
  final targetThought = settings.preferredThoughtLevelForAgent(agentId);
  final targetMode = session.state.bypassPermissions
      ? SessionSnapshot.bypassPermissionsModeId
      : settings.preferredModeForAgent(agentId);
  unawaited(settingsService.setDefaultAgentId(agentId));
  if (modelId != null) {
    unawaited(settingsService.setPreferredModelId(modelId, agentId: agentId));
  }
  unawaited(
    session.switchProvider(
      targetProfile: adapter.profile,
      targetModelId: effectiveModel,
      targetThoughtLevel: targetThought,
      targetModeId: targetMode,
      executableOverride: override,
      cachedCapabilities: cached,
    ),
  );
}

/// Switches a remote mirror session to another remote-advertised agent/model.
void switchRemoteSessionProviderModel({
  required SessionController session,
  required String agentId,
  required String? modelId,
  required RemoteShellCoordinator remoteCoordinator,
}) {
  if (agentId == session.profile.id) {
    if (modelId != null && modelId.isNotEmpty) {
      unawaited(session.selectModel(modelId));
    }
    return;
  }
  final remoteAgents =
      remoteCoordinator.activeNode?.agents ?? const <HubRemoteAgent>[];
  HubRemoteAgent? matched;
  for (final agent in remoteAgents) {
    if (agent.id == agentId) {
      matched = agent;
      break;
    }
  }
  final kind = AgentProviderKind.fromWire(
    (matched != null && matched.providerKind.isNotEmpty)
        ? matched.providerKind
        : agentId,
  );
  final targetProfile = AgentProfile(
    id: agentId,
    name: (matched != null && matched.name.isNotEmpty) ? matched.name : agentId,
    command: '',
    isBuiltIn: kind != AgentProviderKind.custom,
    providerKind: kind,
  );
  unawaited(
    session.switchProvider(
      targetProfile: targetProfile,
      targetModelId: modelId,
    ),
  );
}

/// Matches a `/switch <query>` fragment against registered provider IDs, names,
/// or cached model IDs/labels and switches either [activeSession] or the draft.
bool switchShellByQuery({
  required String rawQuery,
  required SessionController? activeSession,
  required AgentRegistry agentRegistry,
  required void Function(
    SessionController session,
    String agentId,
    String? modelId,
  )
  onSwitchSession,
  required void Function(String agentId, String? modelId) onSelectDraft,
}) {
  final q = rawQuery.trim().toLowerCase();
  if (q.isEmpty) return false;
  for (final adapter in agentRegistry.adapters) {
    if (adapter.id.toLowerCase() == q ||
        adapter.name.toLowerCase().contains(q)) {
      if (activeSession != null) {
        onSwitchSession(activeSession, adapter.id, null);
      } else {
        onSelectDraft(adapter.id, null);
      }
      return true;
    }
    final modelOpt = agentRegistry
        .capabilitiesFor(adapter.id)
        ?.optionForSlot(AgentConfigSlot.model);
    if (modelOpt != null) {
      for (final choice in modelOpt.options) {
        if (choice.value.toLowerCase().contains(q) ||
            choice.name.toLowerCase().contains(q)) {
          if (activeSession != null) {
            onSwitchSession(activeSession, adapter.id, choice.value);
          } else {
            onSelectDraft(adapter.id, choice.value);
          }
          return true;
        }
      }
    }
  }
  return false;
}

/// Builds a redacted diagnostics bundle string for clipboard copy or bug
/// reporting.
String buildShellRedactedDiagnostics({
  required LogBuffer logBuffer,
  required AgentRegistry agentRegistry,
  required SessionController? activeSession,
}) {
  final active = activeSession?.state;
  return DiagnosticsBundleBuilder.build(
    logBuffer: logBuffer,
    agentRegistry: agentRegistry,
    activeSession: active == null
        ? null
        : DiagnosticsSessionSummary(
            id: active.id,
            agentProfileId: active.agentProfileId,
            modelLabel: active.currentModelLabel ?? active.currentModelId,
            statusName: active.status.name,
            hasWorkspace: active.hasWorkspace,
            workspacePath: active.workspacePath,
            entryCount: active.entries.length,
            diffCount: active.consolidatedDiffs.length,
            planStepCount: active.plan.length,
            activeGoal: active.activeGoal,
            lastErrorMessage: active.error?.message,
          ),
  );
}

/// Opens the local Polyglot logs folder in the OS file manager (best-effort).
void openShellLogsFolder(LogBuffer logBuffer) {
  final logsDir =
      logBuffer.fileSink?.logsDirPath ?? AppPaths.resolve().logsDirPath;
  try {
    Directory(logsDir).createSync(recursive: true);
  } catch (_) {}
  try {
    if (Platform.isWindows) {
      unawaited(Process.start('explorer', [logsDir]));
    } else if (Platform.isMacOS) {
      unawaited(Process.start('open', [logsDir]));
    } else {
      unawaited(Process.start('xdg-open', [logsDir]));
    }
  } catch (_) {}
}

/// Submits a prompt from the empty-state hero composer, routing to remote
/// relay if a remote draft target is active or creating a new local session.
Future<void> submitShellFromEmptyState({
  required String text,
  required List<ComposerAttachment> attachments,
  required String effectiveDraftAgentId,
  required String? draftModelId,
  required String? draftThoughtLevel,
  required String? draftModeId,
  required RemoteShellCoordinator remoteCoordinator,
  required WorkspaceService workspaceService,
  required AgentRegistry agentRegistry,
  required SettingsService settingsService,
  required SessionManager sessionManager,
  required SkillsRegistry skillsRegistry,
  required void Function(PermissionRequest request) onPermissionRequested,
}) async {
  if (await remoteCoordinator.submitFromEmptyState(
    text: text,
    agentId: effectiveDraftAgentId,
    attachments: attachments,
  )) {
    return;
  }

  final ws = workspaceService.activeWorkspacePath ?? '';
  final adapter =
      agentRegistry.adapterById(effectiveDraftAgentId) ??
      agentRegistry.defaultAdapter;
  final settings = settingsService.settings;
  final controller = sessionManager.createSession(
    profile: adapter.profile,
    workspacePath: ws,
    executableOverride: settings.executableOverrideFor(adapter.id),
    autoCancelPermissions: false,
    preferredModelId:
        draftModelId ?? settings.preferredModelForAgent(adapter.id),
    preferredThoughtLevel:
        draftThoughtLevel ?? settings.preferredThoughtLevelForAgent(adapter.id),
    preferredModeId: draftModeId ?? settings.preferredModeForAgent(adapter.id),
    onPermissionRequested: onPermissionRequested,
  );
  await controller.sendPrompt(
    text,
    attachments: attachments,
    skillsRegistry: skillsRegistry,
  );
}

/// Launches a multi-agent broadcast directly from the empty-state hero
/// composer (remote or local).
Future<void> broadcastShellFromEmptyState({
  required String text,
  required List<BroadcastTargetSlot> targets,
  required bool autoLand,
  required BranchReturnPolicy returnPolicy,
  required bool singleRound,
  required List<ComposerAttachment> attachments,
  required String effectiveDraftAgentId,
  required String? draftModelId,
  required String? draftThoughtLevel,
  required String? draftModeId,
  required RemoteShellCoordinator remoteCoordinator,
  required WorkspaceService workspaceService,
  required AgentRegistry agentRegistry,
  required SettingsService settingsService,
  required SessionManager sessionManager,
  required void Function(PermissionRequest request) onPermissionRequested,
}) async {
  if (await remoteCoordinator.broadcastFromEmptyState(
    text: text,
    agentId: effectiveDraftAgentId,
    targets: targets,
    autoLand: autoLand,
    returnPolicy: returnPolicy,
    singleRound: singleRound,
    attachments: attachments,
  )) {
    return;
  }

  final ws = workspaceService.activeWorkspacePath ?? '';
  final primaryId = targets.isNotEmpty
      ? targets.first.agentId
      : effectiveDraftAgentId;
  final adapter =
      agentRegistry.adapterById(primaryId) ??
      agentRegistry.adapterById(effectiveDraftAgentId) ??
      agentRegistry.defaultAdapter;
  final settings = settingsService.settings;
  final controller = sessionManager.createSession(
    profile: adapter.profile,
    workspacePath: ws,
    executableOverride: settings.executableOverrideFor(adapter.id),
    autoCancelPermissions: false,
    preferredModelId:
        draftModelId ?? settings.preferredModelForAgent(adapter.id),
    preferredThoughtLevel:
        draftThoughtLevel ?? settings.preferredThoughtLevelForAgent(adapter.id),
    preferredModeId: draftModeId ?? settings.preferredModeForAgent(adapter.id),
    onPermissionRequested: onPermissionRequested,
  );
  await controller.broadcastPrompt(
    prompt: text,
    targets: targets
        .take(kMaxBroadcastTargets)
        .map((s) => s.toBranchTargetSpec())
        .toList(growable: false),
    autoLand: autoLand,
    returnPolicy: returnPolicy,
    maxRounds: returnPolicy.isDirectMode ? 1 : null,
    attachments: attachments,
  );
}

/// Runs an inline `!` / `!!` shell command from the empty-state hero composer
/// (remote or local).
Future<void> runShellCommandFromEmptyState({
  required String command,
  required bool sharedWithAgent,
  required String effectiveDraftAgentId,
  required String? draftModelId,
  required String? draftThoughtLevel,
  required String? draftModeId,
  required RemoteShellCoordinator remoteCoordinator,
  required WorkspaceService workspaceService,
  required AgentRegistry agentRegistry,
  required SettingsService settingsService,
  required SessionManager sessionManager,
  required void Function(PermissionRequest request) onPermissionRequested,
}) async {
  if (await remoteCoordinator.runShellFromEmptyState(
    command: command,
    sharedWithAgent: sharedWithAgent,
    agentId: effectiveDraftAgentId,
  )) {
    return;
  }
  final ws = workspaceService.activeWorkspacePath ?? '';
  final adapter =
      agentRegistry.adapterById(effectiveDraftAgentId) ??
      agentRegistry.defaultAdapter;
  final settings = settingsService.settings;
  final controller = sessionManager.createSession(
    profile: adapter.profile,
    workspacePath: ws,
    executableOverride: settings.executableOverrideFor(adapter.id),
    autoCancelPermissions: false,
    preferredModelId:
        draftModelId ?? settings.preferredModelForAgent(adapter.id),
    preferredThoughtLevel:
        draftThoughtLevel ?? settings.preferredThoughtLevelForAgent(adapter.id),
    preferredModeId: draftModeId ?? settings.preferredModeForAgent(adapter.id),
    onPermissionRequested: onPermissionRequested,
  );
  await controller.runLocalShellCommand(
    command,
    sharedWithAgent: sharedWithAgent,
  );
}

/// Opens the 1-click Fork & Review modal for [session], switching provider
/// in-thread or spawning a forked review session.
Future<void> openShellForkReview({
  required BuildContext context,
  required bool Function() isMounted,
  required SessionController session,
  required AgentRegistry agentRegistry,
  required SettingsService settingsService,
  required SessionManager sessionManager,
  required TextEditingController composerController,
  required VoidCallback onRequestComposerFocus,
  required void Function(PermissionRequest request) onPermissionRequested,
}) async {
  final request = await ForkReviewDialog.show(
    context,
    agentRegistry: agentRegistry,
    settingsService: settingsService,
    sourceAgentId: session.profile.id,
    sourceTitle: session.state.title ?? context.l10n.cmdCatSession,
    diffCount: session.state.allDiffs.length,
  );
  if (request == null || !isMounted()) return;
  final adapter = agentRegistry.adapterById(request.agentId);
  if (adapter == null) return;
  final override = settingsService.settings.executableOverrideFor(adapter.id);

  if (request.switchInThread) {
    await session.switchProvider(
      targetProfile: adapter.profile,
      targetModelId: request.modelId,
      targetThoughtLevel: request.thoughtLevel,
      executableOverride: override,
      cachedCapabilities: agentRegistry.capabilitiesFor(adapter.id),
    );
    if (request.prompt.isNotEmpty) {
      composerController.text = request.prompt;
      onRequestComposerFocus();
    }
    return;
  }

  await sessionManager.forkForReview(
    source: session,
    reviewerProfile: adapter.profile,
    executableOverride: override,
    modelId: request.modelId,
    thoughtLevel: request.thoughtLevel,
    modeId: request.modeId,
    customPrompt: request.prompt,
    includeSummary: request.includeSummary,
    includeDiffs: request.includeDiffs,
    includeTerminalOutput: request.includeTerminal,
    onPermissionRequested: onPermissionRequested,
  );
}

/// Resolved empty-state draft provider, model, thought-level, and mode tuple.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell._selectDraftProviderModel`.
final class DraftProviderSelection {
  const DraftProviderSelection({
    required this.agentId,
    required this.modelId,
    required this.thoughtLevel,
    required this.modeId,
    required this.needsThoughtProbe,
  });

  final String agentId;
  final String? modelId;
  final String? thoughtLevel;
  final String? modeId;
  final bool needsThoughtProbe;
}

/// Resolves the next empty-state draft provider/model/thought/mode tuple given
/// cached provider capabilities and user settings.
DraftProviderSelection resolveDraftProviderSelection({
  required String agentId,
  required String? modelId,
  required String currentEffectiveAgentId,
  required String? currentDraftThoughtLevel,
  required String? currentDraftModeId,
  required AppSettings settings,
  required AgentRegistry agentRegistry,
}) {
  final sameAgent = agentId == currentEffectiveAgentId;
  final cached = agentRegistry.capabilitiesFor(agentId);
  final rawModelOpt = cached?.optionForSlot(AgentConfigSlot.model);
  final savedModelForAgent = settings.preferredModelForAgent(agentId);
  final effectiveModelId =
      modelId ??
      (savedModelForAgent != null &&
              (rawModelOpt == null ||
                  rawModelOpt.options.any((o) => o.value == savedModelForAgent))
          ? savedModelForAgent
          : rawModelOpt?.currentValue);

  final thoughtOpt = cached?.thoughtLevelForModel(effectiveModelId);
  final desiredThought = sameAgent
      ? (currentDraftThoughtLevel ??
            settings.preferredThoughtLevelForAgent(agentId))
      : settings.preferredThoughtLevelForAgent(agentId);
  final nextThoughtLevel = thoughtOpt == null
      ? desiredThought
      : AgentAdapter.resolvePreferredThoughtLevel(thoughtOpt, desiredThought);

  final modeOpt = cached?.optionForSlot(AgentConfigSlot.mode);
  final desiredMode = sameAgent
      ? (currentDraftModeId ?? settings.preferredModeForAgent(agentId))
      : settings.preferredModeForAgent(agentId);
  final nextModeId = desiredMode == SessionSnapshot.bypassPermissionsModeId
      ? SessionSnapshot.bypassPermissionsModeId
      : (AgentAdapter.resolvePreferredModeId(modeOpt, desiredMode) ??
            desiredMode);

  return DraftProviderSelection(
    agentId: agentId,
    modelId: effectiveModelId,
    thoughtLevel: nextThoughtLevel,
    modeId: nextModeId,
    needsThoughtProbe:
        cached == null ||
        !cached.hasThoughtLevelMetadataForModel(effectiveModelId),
  );
}

/// Submits a prompt from the Quick-Prompt surface (either isolated window or
/// in-window fallback), reusing [targetSessionId] when present or creating a
/// new session for [agentId].
Future<SessionController?> submitShellFromQuickPrompt({
  required String text,
  required List<ComposerAttachment> attachments,
  required String? targetSessionId,
  required String agentId,
  required SessionManager sessionManager,
  required AgentRegistry agentRegistry,
  required SettingsService settingsService,
  required SkillsRegistry skillsRegistry,
  required void Function(PermissionRequest request) onPermissionRequested,
}) async {
  SessionController? controller;
  if (targetSessionId != null) {
    for (final s in sessionManager.sessions) {
      if (s.state.id == targetSessionId) {
        controller = s;
        break;
      }
    }
  }
  if (controller == null) {
    final adapter =
        agentRegistry.adapterById(agentId) ?? agentRegistry.defaultAdapter;
    final settings = settingsService.settings;
    controller = sessionManager.createSession(
      profile: adapter.profile,
      workspacePath: '',
      executableOverride: settings.executableOverrideFor(adapter.id),
      autoCancelPermissions: false,
      preferredModelId: settings.preferredModelForAgent(adapter.id),
      preferredThoughtLevel: settings.preferredThoughtLevelForAgent(adapter.id),
      preferredModeId: settings.preferredModeForAgent(adapter.id),
      onPermissionRequested: onPermissionRequested,
    );
  } else {
    sessionManager.selectSession(controller.state.id);
  }
  unawaited(
    controller.sendPrompt(
      text,
      attachments: attachments,
      skillsRegistry: skillsRegistry,
    ),
  );
  return controller;
}

/// Opens the Transcript Export dialog after ensuring all lazy transcript
/// entries are hydrated.
Future<void> openShellExportDialog({
  required BuildContext context,
  required SessionController? activeSession,
  required String Function(String agentId) resolveAgentName,
}) async {
  if (activeSession == null) return;
  activeSession.ensureEntriesLoaded();
  activeSession.ensureAllEntriesLoaded();
  await TranscriptExportDialog.show(
    context,
    snapshot: activeSession.state,
    resolveAgentName: resolveAgentName,
  );
}

/// Copies the active session transcript as Markdown to the system clipboard.
Future<void> copyShellTranscriptMarkdown({
  required SessionController? activeSession,
  required String Function(String agentId) resolveAgentName,
}) async {
  if (activeSession == null) return;
  activeSession.ensureEntriesLoaded();
  final md = TranscriptExporter.toMarkdown(
    activeSession.state,
    resolveAgentName: resolveAgentName,
  );
  await Clipboard.setData(ClipboardData(text: md));
}

/// Prompts the user to pick a workspace folder via native directory picker and
/// optionally migrates [targetSession] to that workspace.
Future<void> pickShellWorkspaceFolder({
  required BuildContext context,
  required SessionController? targetSession,
  required WorkspaceService workspaceService,
  required SessionManager sessionManager,
  required Future<void> Function(String path) onSelectWorkspace,
}) async {
  final initialDir =
      (targetSession != null &&
          targetSession.state.workspacePath.trim().isNotEmpty)
      ? targetSession.state.workspacePath
      : workspaceService.activeWorkspacePath;
  final chosen = await getDirectoryPath(
    initialDirectory: initialDir,
    confirmButtonText: context.l10n.commonSelectWorkspace,
  );
  if (chosen != null && chosen.trim().isNotEmpty) {
    await onSelectWorkspace(chosen);
    if (targetSession != null && !targetSession.isRemoteMirror) {
      sessionManager.moveSessionToWorkspace(targetSession.state.id, chosen);
    }
  }
}

/// Opens the provider authentication dialog for [session] and reconnects when
/// sign-in succeeds.
Future<void> openShellAuthenticateForSession({
  required BuildContext context,
  required bool Function() isMounted,
  required SessionController session,
  required AgentRegistry agentRegistry,
}) async {
  final adapter =
      agentRegistry.adapterById(session.profile.id) ??
      AgentAdapterFactory.forProfile(session.profile);
  final signedIn = await AgentAuthDialog.show(
    context,
    adapter: adapter,
    agentRegistry: agentRegistry,
    workingDirectory: session.state.hasWorkspace
        ? session.state.workspacePath
        : null,
  );
  if (signedIn == true && isMounted()) {
    unawaited(session.connect());
  }
}

/// Opens the main [SettingsDialog] wired to all shell services and callbacks.
Future<void> openShellSettingsDialog({
  required BuildContext context,
  required SettingsService settingsService,
  required AgentRegistry agentRegistry,
  required SkillsRegistry skillsRegistry,
  HooksConfigService? hooksConfigService,
  required CommandRegistry commandRegistry,
  required SessionManager sessionManager,
  required WorkspaceService workspaceService,
  required BuiltInBrowserService? browserService,
  required ComputerUseService? computerUseService,
  required PetRuntimeService? petRuntimeService,
  ExternalMcpManagerPort? externalMcpService,
  required HubRelayService? hubRelayService,
  required Stream<List<String>> droppedFilesStream,
  required WebChipYamlPluginManager? webChipYamlPluginManager,
  required QuickPromptHotkeyHealth quickPromptHealth,
  required VoidCallback onOpenQuickPrompt,
  required ValueChanged<FileLinkTarget> onOpenFileLink,
  required Future<void> Function() onCopyDiagnostics,
  required VoidCallback onOpenLogsFolder,
  required ValueChanged<String> onDraftAgentPrompt,
  required void Function(String nodeId, String sessionId) onOpenRemoteSession,
  required Future<void> Function(
    String nodeId, {
    String? projectId,
    String? workspacePath,
  })
  onCreateRemoteSession,
  SettingsTab initialTab = SettingsTab.appearance,
}) => SettingsDialog.show(
  context,
  settingsService: settingsService,
  agentRegistry: agentRegistry,
  skillsRegistry: skillsRegistry,
  hooksConfigService: hooksConfigService,
  commandRegistry: commandRegistry,
  browserService: browserService,
  computerUseService: computerUseService,
  petRuntimeService: petRuntimeService,
  externalMcpService: externalMcpService,
  hubRelayService: hubRelayService,
  droppedFilesStream: droppedFilesStream,
  webChipYamlPluginManager: webChipYamlPluginManager,
  quickPromptHealth: quickPromptHealth,
  onOpenQuickPrompt: onOpenQuickPrompt,
  onPreviewSkill: (skill) =>
      onOpenFileLink(FileLinkTarget(path: skill.skillFilePath)),
  onCopyDiagnostics: onCopyDiagnostics,
  onOpenLogsFolder: onOpenLogsFolder,
  onDraftAgentPrompt: onDraftAgentPrompt,
  onOpenRemoteSession: onOpenRemoteSession,
  onCreateRemoteSession: onCreateRemoteSession,
  nativeAutoCompactEnvVarFor: (agentId) => sessionManager.acpdEngineBridge
      ?.observedNativeAutoCompactEnvVarFor(agentId),
  onCompactionPoliciesChanged: () =>
      sessionManager.syncCompactionPoliciesForAllSessions(),
  onHooksChanged: () => sessionManager.syncHookSubscriptionsForAllSessions(),
  onOpenHookFilePath: (path) => onOpenFileLink(FileLinkTarget(path: path)),
  workingDirectory: workspaceService.activeWorkspacePath,
  initialTab: initialTab,
);

/// Enqueues a local session reference attachment into [inbox].
void enqueueLocalSessionReference({
  required String sessionId,
  required int refIndex,
  required SessionManager sessionManager,
  required WorkspaceService workspaceService,
  required ComposerAttachmentInbox inbox,
}) {
  final target = sessionManager.sessionById(sessionId);
  if (target == null) return;
  final st = target.state;
  final owner = st.hasWorkspace
      ? workspaceService.resolveProjectForWorkspace(st.workspacePath)
      : null;
  inbox.enqueue(
    ComposerAttachment.session(
      id: 'sessref-${DateTime.now().microsecondsSinceEpoch}-$refIndex',
      sessionId: st.id,
      title: st.displayTitle,
      projectName: owner?.displayName,
      workspacePath: st.hasWorkspace ? st.workspacePath : null,
    ),
  );
}

/// Enqueues a remote session reference attachment into [inbox].
void enqueueRemoteSessionReference({
  required String nodeId,
  required String sessionId,
  required int refIndex,
  required RemoteShellCoordinator remoteCoordinator,
  required ComposerAttachmentInbox inbox,
}) {
  final hit = remoteCoordinator.findRemoteSession(nodeId, sessionId);
  if (hit == null) return;
  inbox.enqueue(
    ComposerAttachment.session(
      id: 'sessref-${DateTime.now().microsecondsSinceEpoch}-$refIndex',
      sessionId: hit.session.id,
      title: hit.session.title,
      projectName: hit.project?.displayName,
      workspacePath: hit.session.workspacePath,
      sourceNodeId: hit.node.nodeId,
      sourceNodeName: hit.node.name,
    ),
  );
}

/// Routes a desktop companion pet action to Quick-Prompt, permission
/// resolution, or main window expansion.
void handleShellPetAction({
  required PetActionEvent event,
  required ShellQuickPromptCoordinator quickPromptCoordinator,
  required SessionManager sessionManager,
}) {
  switch (event.action) {
    case 'open_chat':
      unawaited(
        quickPromptCoordinator.openForSession(
          event.sessionId,
          anchorRect: event.windowRect,
        ),
      );
    case 'drop_files':
      final paths = event.droppedPaths;
      if (paths.isNotEmpty) {
        unawaited(
          quickPromptCoordinator.openForSession(
            event.sessionId,
            anchorRect: event.windowRect,
            initialAttachmentPaths: paths,
          ),
        );
      }
    case 'permission_decision':
      final sid = event.sessionId;
      if (sid != null && sid.isNotEmpty) {
        resolveSessionPermissionDecision(
          sessionManager: sessionManager,
          sessionId: sid,
          decision: event.permissionDecision ?? 'reject',
          optionId: event.permissionOptionId,
        );
      }
    case 'open_main':
      quickPromptCoordinator.expandToMain(event.sessionId);
  }
}

/// Synchronizes Hub skills into native provider directories (when enabled) and
/// refreshes [skillsRegistry] for [workspacePath].
Future<void> syncShellSkillsHub({
  required SkillsRegistry skillsRegistry,
  required String? workspacePath,
  required List<String> disabledSkillSources,
  required bool syncHubSkillsToProviders,
}) async {
  final disabledSet = disabledSkillSources.toSet();
  if (syncHubSkillsToProviders) {
    try {
      await skillsRegistry.syncHubSkillsToNativeDirs(
        disabledSourceIds: disabledSet,
        refreshAfter: false,
      );
    } catch (_) {}
  }
  await skillsRegistry.refresh(
    workspacePath: workspacePath,
    disabledSourceIds: disabledSet,
    force: syncHubSkillsToProviders,
  );
}

/// Dispatches universal composer slash commands (`/fork`, `/usage`, `/changes`,
/// `/new`, `/export`, `/switch`).
void handleShellUniversalSlashCommand({
  required String actionId,
  required String args,
  required SessionController? activeSession,
  required AgentRegistry agentRegistry,
  required Future<void> Function(SessionController session) onOpenForkReview,
  required ValueChanged<ContextPanelTab> onOpenContextTab,
  required VoidCallback onStartNewSession,
  required Future<void> Function() onOpenExportDialog,
  required void Function(
    SessionController session,
    String agentId,
    String? modelId,
  )
  onSwitchSession,
  required void Function(String agentId, String? modelId) onSelectDraft,
  required void Function({SettingsTab initialTab}) onOpenSettings,
}) {
  switch (actionId) {
    case 'fork':
      if (activeSession != null) {
        unawaited(onOpenForkReview(activeSession));
      }
    case 'usage':
      onOpenContextTab(ContextPanelTab.usage);
    case 'changes':
      onOpenContextTab(ContextPanelTab.changes);
    case 'new':
      onStartNewSession();
    case 'export':
      if (activeSession != null) {
        unawaited(onOpenExportDialog());
      }
    case 'switch':
      if (!switchShellByQuery(
        rawQuery: args,
        activeSession: activeSession,
        agentRegistry: agentRegistry,
        onSwitchSession: onSwitchSession,
        onSelectDraft: onSelectDraft,
      )) {
        onOpenSettings(initialTab: SettingsTab.agents);
      }
  }
}
