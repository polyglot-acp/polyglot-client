import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart'
    show SourceAnchor, WorkspacePathCatalog;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show PolyglotSessionPortalTarget;

import '../../agents/agent_registry.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/desktop_window.dart' show FileLinkTarget;
import '../../infra/hub_protocol.dart';
import '../../infra/log_buffer.dart';
import '../../knowledge/knowledge_service.dart';
import '../../services/app_settings.dart';
import '../../services/built_in_browser_service.dart';
import '../../services/command_registry.dart';
import '../../services/composer_history_service.dart';
import '../../services/hub_relay_service.dart';
import '../../services/shell_assistant_service.dart';
import '../../services/skills_registry.dart';
import '../../services/workspace_service.dart';
import '../../session/session_controller.dart';
import '../../session/session_manager.dart';
import '../design/polyglot_theme.dart';
import '../features/composer/broadcast_config_tray.dart';
import '../features/composer/composer_overlays.dart';
import '../features/empty/empty_state_view.dart';
import '../features/preview/image_lightbox_dialog.dart';
import '../features/settings/settings_dialog.dart';
import '../features/transcript/transcript_view.dart';
import 'context_panel.dart';
import 'remote_shell_coordinator.dart';
import 'shell_layout_coordinator.dart';
import 'shell_session_actions.dart';
import 'sidebar_panel.dart';

/// Builds the animated center workspace pane switching between
/// [EmptyStateView] and the active local/remote [TranscriptView].
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell.build` so the root
/// shell stays focused on layout geometry and cross-pane state coordination.
Widget buildShellCenterPane({
  required BuildContext context,
  required SessionController? effectiveSession,
  required String? effectiveKey,
  required AppSettings settings,
  required bool showLogTab,
  required TextEditingController composerController,
  required FocusNode emptyComposerFocusNode,
  required FocusNode Function(String sessionKey) focusNodeForSession,
  required AgentRegistry agentRegistry,
  required WorkspaceService workspaceService,
  required SettingsService settingsService,
  required SessionManager sessionManager,
  required SkillsRegistry skillsRegistry,
  required RemoteShellCoordinator remoteCoordinator,
  required ShellAssistantService? shellAssistant,
  required ComposerHistoryService? inputHistory,
  required ComposerAttachmentInbox composerAttachmentInbox,
  required Stream<List<String>> droppedFilesStream,
  required String effectiveDraftAgentId,
  required String? draftModelId,
  required String? draftThoughtLevel,
  required String? draftModeId,
  required ShellLayoutCoordinator layout,
  required ValueNotifier<({String? entryId, bool atBottom})>
  mainlineReadingPosition,
  required Future<void> Function(String path) onSelectWorkspace,
  required void Function(String agentId, String? modelId)
  onSelectDraftProviderModel,
  required ValueChanged<String> onSetDraftThoughtLevel,
  required ValueChanged<String> onSetDraftMode,
  required Future<void> Function(
    String text,
    List<ComposerAttachment> attachments,
  )
  onSubmitFromEmptyState,
  required Future<void> Function(
    String text,
    List<BroadcastTargetSlot> targets, {
    required bool autoLand,
    required BranchReturnPolicy returnPolicy,
    required bool singleRound,
    List<ComposerAttachment> attachments,
  })
  onBroadcastFromEmptyState,
  required Future<void> Function(
    String command, {
    required bool sharedWithAgent,
  })
  onRunShellFromEmptyState,
  required void Function({SettingsTab initialTab}) onOpenSettings,
  required Future<void> Function() onOpenAddCustomAgent,
  required void Function(
    String actionId,
    String args,
    SessionController? activeSession,
  )
  onUniversalCommand,
  required VoidCallback onOpenLogPanel,
  required ValueChanged<String> onOpenDiffInReview,
  required Future<void> Function() onCopyRedactedDiagnostics,
  required VoidCallback onCloseInThreadSearch,
  required void Function(SessionController session, String modelId)
  onSelectSessionModel,
  required void Function(
    SessionController session,
    String agentId,
    String? modelId,
  )
  onSwitchSessionProviderModel,
  required void Function(
    SessionController session,
    String agentId,
    String? modelId,
  )
  onSwitchRemoteSessionProviderModel,
  required void Function(SessionController session, String level)
  onSelectSessionThoughtLevel,
  required void Function(SessionController session, String modeId)
  onSelectSessionMode,
  required Future<void> Function(SessionController session)
  onOpenAuthenticateForSession,
  required VoidCallback onOpenUsageTab,
  required ValueChanged<FileLinkTarget> onOpenFileLink,
  required void Function(List<LightboxImageItem> items, {int initialIndex})
  onOpenImageLightbox,
  required void Function([String? targetSessionId, String? targetBranchId])
  onOpenTurnGraph,
  required VoidCallback onClearActiveRemoteSession,
  required void Function(String nodeId, String sessionId) onSelectRemoteSession,
}) {
  return AnimatedSwitcher(
    duration: PolyglotMotion.normal(context),
    switchInCurve: PolyglotMotion.easeOut,
    switchOutCurve: Curves.easeInCubic,
    layoutBuilder: (currentChild, previousChildren) => Stack(
      fit: StackFit.expand,
      children: [...previousChildren, ?currentChild],
    ),
    child: effectiveSession == null
        ? EmptyStateView(
            key: const ValueKey<String>('__empty__'),
            hoistedAtmosphere: true,
            composerController: composerController,
            composerFocusNode: emptyComposerFocusNode,
            agentRegistry: agentRegistry,
            selectedAgentId: remoteCoordinator.draftNodeId != null
                ? (remoteCoordinator.effectiveDraftAgent?.id ??
                      effectiveDraftAgentId)
                : effectiveDraftAgentId,
            selectedModelId: remoteCoordinator.draftNodeId != null
                ? remoteCoordinator.draftModelId
                : draftModelId,
            selectedThoughtLevel: remoteCoordinator.draftNodeId != null
                ? remoteCoordinator.draftThoughtLevel
                : draftThoughtLevel,
            selectedModeId: remoteCoordinator.draftNodeId != null
                ? remoteCoordinator.draftModeId
                : draftModeId,
            workspacePath: workspaceService.activeWorkspacePath,
            recentWorkspaces: workspaceService.recentWorkspaces(limit: 20),
            remoteNodes: remoteCoordinator.remoteNodes,
            selectedRemoteNodeId: remoteCoordinator.draftNodeId,
            remoteWorkspacePath: remoteCoordinator.draftWorkspacePath,
            onSelectRemoteTarget: (nodeId, {workspacePath}) {
              remoteCoordinator.selectDraftTarget(
                nodeId,
                workspacePath: workspacePath,
                agentId: effectiveDraftAgentId,
              );
              if (nodeId == null && workspacePath != null) {
                unawaited(onSelectWorkspace(workspacePath));
              }
            },
            remoteShellAssistant: remoteCoordinator.draftShellAssistant,
            remoteShellTargetLabel: remoteCoordinator.draftShellTargetLabel,
            remoteSkills: remoteCoordinator.cachedSkillsForDraft(
              agentId:
                  remoteCoordinator.effectiveDraftAgent?.id ??
                  effectiveDraftAgentId,
            ),
            remoteCommands: remoteCoordinator.cachedCommandsForDraft(
              agentId:
                  remoteCoordinator.effectiveDraftAgent?.id ??
                  effectiveDraftAgentId,
            ),
            onUploadRemoteFile: remoteCoordinator.draftFileUploader,
            onAbortRemoteFileTransfer:
                remoteCoordinator.draftFileTransferAborter,
            onSelectWorkspace: (path) => unawaited(onSelectWorkspace(path)),
            onSelectModel: (id) {
              if (remoteCoordinator.draftNodeId != null) {
                remoteCoordinator.selectDraftAgentModel(
                  remoteCoordinator.effectiveDraftAgent?.id ??
                      effectiveDraftAgentId,
                  id,
                );
                return;
              }
              onSelectDraftProviderModel(effectiveDraftAgentId, id);
            },
            onSwitchProviderModel: (agentId, modelId) {
              if (remoteCoordinator.draftNodeId != null) {
                remoteCoordinator.selectDraftAgentModel(agentId, modelId);
                return;
              }
              onSelectDraftProviderModel(agentId, modelId);
            },
            onSelectThoughtLevel: (lvl) {
              if (remoteCoordinator.draftNodeId != null) {
                remoteCoordinator.selectDraftThoughtLevel(lvl);
                return;
              }
              onSetDraftThoughtLevel(lvl);
            },
            onSelectMode: (mode) {
              if (remoteCoordinator.draftNodeId != null) {
                remoteCoordinator.selectDraftMode(mode);
                return;
              }
              onSetDraftMode(mode);
            },
            onSubmitPrompt: (text, attachments) =>
                unawaited(onSubmitFromEmptyState(text, attachments)),
            onBroadcastPrompt:
                (
                  text,
                  targets, {
                  required autoLand,
                  required returnPolicy,
                  required singleRound,
                  attachments = const <ComposerAttachment>[],
                }) => unawaited(
                  onBroadcastFromEmptyState(
                    text,
                    targets,
                    autoLand: autoLand,
                    returnPolicy: returnPolicy,
                    singleRound: singleRound,
                    attachments: attachments,
                  ),
                ),
            defaultBroadcastSingleRound: settings.broadcastSingleRoundDefault,
            defaultBranchReturnPolicy: settings.effectiveUiBranchReturnPolicy,
            savedBroadcastTargets: settings.savedBroadcastTargets,
            onSavedBroadcastTargetsChanged: (slots) =>
                unawaited(settingsService.setSavedBroadcastTargets(slots)),
            requireBranchBypassConsent: !settings.branchBypassConsentDismissed,
            onDismissBranchBypassConsent: () => unawaited(
              settingsService.setBranchBypassConsentDismissed(true),
            ),
            onRunShellCommand: (cmd, {required sharedWithAgent}) => unawaited(
              onRunShellFromEmptyState(cmd, sharedWithAgent: sharedWithAgent),
            ),
            onOpenSettings: onOpenSettings,
            onOpenAgentsSettings: () =>
                onOpenSettings(initialTab: SettingsTab.agents),
            onAddCustomAgent: () => unawaited(onOpenAddCustomAgent()),
            hubSkills: skillsRegistry.skills,
            availableSessions: buildAvailableSessionReferences(
              sessionManager: sessionManager,
              workspaceService: workspaceService,
              remoteCoordinator: remoteCoordinator,
            ),
            existingSessionIds: buildExistingSessionIds(
              sessionManager: sessionManager,
              remoteCoordinator: remoteCoordinator,
            ),
            attachmentInbox: composerAttachmentInbox,
            shellAssistant: shellAssistant,
            inputHistory: inputHistory,
            droppedFilesStream: droppedFilesStream,
            onUniversalCommand: (actionId, args) =>
                onUniversalCommand(actionId, args, null),
          )
        : TranscriptView(
            key: ValueKey<String>(effectiveKey!),
            controller: effectiveSession,
            composerController: composerController,
            composerFocusNode: focusNodeForSession(effectiveKey),
            recentWorkspaces: workspaceService.recentWorkspaces(limit: 3),
            workspacePathCatalog: effectiveSession.isRemoteMirror
                ? WorkspacePathCatalog.empty
                : workspaceService.buildPathCatalog(),
            agentRegistry: agentRegistry,
            showLogButton: showLogTab,
            onOpenLog: onOpenLogPanel,
            onOpenNetworkSettings: () =>
                onOpenSettings(initialTab: SettingsTab.network),
            onOpenDiffInReview: onOpenDiffInReview,
            onRetryConnect: () =>
                unawaited(effectiveSession.connect(manualRetry: true)),
            onCopyDiagnostics: onCopyRedactedDiagnostics,
            isSearchOpen: layout.transcriptSearchOpen,
            initialSearchQuery: layout.transcriptSearchQuery,
            jumpToEntryId: layout.transcriptJumpEntryId,
            searchRequestEpoch: layout.transcriptSearchEpoch,
            onCloseSearch: onCloseInThreadSearch,
            onReadingPositionChanged: (entryId, atBottom) {
              final next = (entryId: entryId, atBottom: atBottom);
              if (mainlineReadingPosition.value != next) {
                mainlineReadingPosition.value = next;
              }
            },
            onSelectModel: (id) => effectiveSession.isRemoteMirror
                ? unawaited(effectiveSession.selectModel(id))
                : onSelectSessionModel(effectiveSession, id),
            onSwitchProviderModel: (agentId, modelId) =>
                effectiveSession.isRemoteMirror
                ? onSwitchRemoteSessionProviderModel(
                    effectiveSession,
                    agentId,
                    modelId,
                  )
                : onSwitchSessionProviderModel(
                    effectiveSession,
                    agentId,
                    modelId,
                  ),
            onAddCustomAgent: () => unawaited(onOpenAddCustomAgent()),
            onSelectThoughtLevel: (level) => effectiveSession.isRemoteMirror
                ? unawaited(effectiveSession.selectThoughtLevel(level))
                : onSelectSessionThoughtLevel(effectiveSession, level),
            onToggleFastMode: effectiveSession.isRemoteMirror
                ? null
                : (enabled) => unawaited(effectiveSession.setFastMode(enabled)),
            onSelectMode: (modeId) => effectiveSession.isRemoteMirror
                ? unawaited(effectiveSession.selectMode(modeId))
                : onSelectSessionMode(effectiveSession, modeId),
            onToggleCollaborationPlan: effectiveSession.isRemoteMirror
                ? null
                : (enabled) => unawaited(
                    effectiveSession.setCollaborationPlanMode(enabled),
                  ),
            onAuthenticateAgent: effectiveSession.isRemoteMirror
                ? null
                : () =>
                      unawaited(onOpenAuthenticateForSession(effectiveSession)),
            onOpenUsage: onOpenUsageTab,
            onOpenFileLink: onOpenFileLink,
            onOpenImageLightbox: onOpenImageLightbox,
            showImageThumbnails: settings.showImageThumbnails,
            showChainOfThought: settings.showChainOfThought,
            showTelemetryStatusBar: settings.showTelemetryStatusBar,
            busySubmitBehavior: settings.busySubmitBehavior,
            defaultBroadcastSingleRound: settings.broadcastSingleRoundDefault,
            defaultBranchReturnPolicy: settings.effectiveUiBranchReturnPolicy,
            savedBroadcastTargets: settings.savedBroadcastTargets,
            onSavedBroadcastTargetsChanged: (slots) =>
                unawaited(settingsService.setSavedBroadcastTargets(slots)),
            requireBranchBypassConsent: !settings.branchBypassConsentDismissed,
            onDismissBranchBypassConsent: () => unawaited(
              settingsService.setBranchBypassConsentDismissed(true),
            ),
            externalForkAnchor: layout.pendingForkAnchor,
            externalForkRevision: layout.pendingForkRevision,
            onOpenTurnGraph: onOpenTurnGraph,
            directJumpEntryId: layout.directJumpEntryId,
            directJumpRevision: layout.directJumpRevision,
            skillsRegistry: skillsRegistry,
            shellAssistant: remoteCoordinator.shellAssistantForSession(
              effectiveSession,
              localFallback: shellAssistant,
            ),
            remoteShellTargetLabel: remoteCoordinator
                .shellTargetLabelForSession(effectiveSession),
            remoteAgents: effectiveSession.isRemoteMirror
                ? remoteCoordinator.activeNode?.agents
                : null,
            remoteSkills: remoteCoordinator.cachedSkillsForSession(
              effectiveSession,
            ),
            remoteCommands: remoteCoordinator.cachedCommandsForSession(
              effectiveSession,
            ),
            remoteFileLoader: remoteCoordinator.assetLoaderForSession(
              effectiveSession,
            ),
            onUploadRemoteFile: remoteCoordinator.fileUploaderForSession(
              effectiveSession,
            ),
            onAbortRemoteFileTransfer: remoteCoordinator
                .fileTransferAborterForSession(effectiveSession),
            inputHistory: inputHistory,
            availableSessions: buildAvailableSessionReferences(
              sessionManager: sessionManager,
              workspaceService: workspaceService,
              remoteCoordinator: remoteCoordinator,
              excludeSessionId: effectiveSession.state.id,
              excludeRemoteNodeId: effectiveSession.isRemoteMirror
                  ? remoteCoordinator.activeNodeId
                  : null,
            ),
            existingSessionIds: buildExistingSessionIds(
              sessionManager: sessionManager,
              remoteCoordinator: remoteCoordinator,
            ),
            attachmentInbox: composerAttachmentInbox,
            onOpenSession: (id) {
              if (sessionManager.sessionById(id) != null) {
                onClearActiveRemoteSession();
                sessionManager.selectSession(id);
                return;
              }
              final remoteHit = remoteCoordinator.findRemoteSessionById(id);
              if (remoteHit != null) {
                onSelectRemoteSession(remoteHit.nodeId, remoteHit.sessionId);
              }
            },
            onOpenSessionPortal: (target) => _handleShellSessionPortal(
              target: target,
              sessionManager: sessionManager,
              remoteCoordinator: remoteCoordinator,
              onClearActiveRemoteSession: onClearActiveRemoteSession,
              onSelectRemoteSession: onSelectRemoteSession,
              onOpenTurnGraph: onOpenTurnGraph,
            ),
            resolveNodeName: (nodeId) =>
                remoteCoordinator.resolveNodeDisplayName(
                  nodeId,
                  isRemoteMirror: effectiveSession.isRemoteMirror,
                ),
            hostDeviceName: remoteCoordinator.hostDeviceNameFor(
              effectiveSession,
            ),
            droppedFilesStream: droppedFilesStream,
            onUniversalCommand: effectiveSession.isRemoteMirror
                ? null
                : (actionId, args) =>
                      onUniversalCommand(actionId, args, effectiveSession),
          ),
  );
}

/// Builds the collapsible left [SidebarPanel] wired to local/remote sessions,
/// project folders, and search hits.
Widget buildShellSidebarPanel({
  required bool isOpen,
  required double width,
  required bool isResizing,
  required bool floatPanels,
  required SessionManager sessionManager,
  required WorkspaceService workspaceService,
  required HubRelayService? hubRelayService,
  KnowledgeService? knowledgeService,
  void Function(SourceAnchor anchor, {String? sourceLabel})? onJumpToAnchor,
  required RemoteShellCoordinator remoteCoordinator,
  required AgentRegistry agentRegistry,
  required CommandRegistry commandRegistry,
  required void Function(
    String nodeId,
    String sessionId, {
    bool closeFloatingSidebar,
  })
  onSelectRemoteSession,
  required Future<void> Function(
    String nodeId, {
    String? projectId,
    String? workspacePath,
    bool closeFloatingSidebar,
  })
  onNewRemoteSession,
  required void Function({SettingsTab initialTab}) onOpenSettings,
  required Future<void> Function() onOpenAddProjectFolderDialog,
  required ValueChanged<String> onReferenceSession,
  required void Function(String nodeId, String sessionId)
  onReferenceRemoteSession,
  required Future<void> Function(
    String folderPath, {
    required bool closeFloatingSidebar,
  })
  onNewSessionInFolder,
  required Future<void> Function(ProjectFolder folder) onRenameProjectFolder,
  required VoidCallback onNewSession,
  required ValueChanged<String> onSelectLocalSession,
  required void Function(
    TranscriptSearchHit hit,
    String query, {
    bool closeFloatingSidebar,
  })
  onSelectSearchHit,
}) {
  return SidebarPanel(
    isOpen: isOpen,
    sessionManager: sessionManager,
    workspaceService: workspaceService,
    hubRelayService: hubRelayService,
    knowledgeService: knowledgeService,
    onJumpToAnchor: onJumpToAnchor,
    selectedRemoteSession: remoteCoordinator.activeSession,
    onSelectRemoteSession: (nodeId, sessionId) => onSelectRemoteSession(
      nodeId,
      sessionId,
      closeFloatingSidebar: floatPanels,
    ),
    onNewRemoteSession: (nodeId, {projectId, workspacePath}) =>
        onNewRemoteSession(
          nodeId,
          projectId: projectId,
          workspacePath: workspacePath,
          closeFloatingSidebar: floatPanels,
        ),
    onOpenRelaySettings: () => onOpenSettings(initialTab: SettingsTab.relay),
    agentRegistry: agentRegistry,
    newSessionShortcutLabel: commandRegistry
        .effectiveShortcut('session.new')
        ?.platformLabel,
    width: width,
    isResizing: isResizing,
    elevatedOverlay: floatPanels,
    onAddProjectFolder: () => unawaited(onOpenAddProjectFolderDialog()),
    onReferenceSession: onReferenceSession,
    onReferenceRemoteSession: onReferenceRemoteSession,
    onNewSessionInFolder: (folderPath) => unawaited(
      onNewSessionInFolder(folderPath, closeFloatingSidebar: floatPanels),
    ),
    onRenameProjectFolder: (folder) => unawaited(onRenameProjectFolder(folder)),
    onTogglePinProjectFolder: (folder) => unawaited(
      workspaceService.updateProjectFolder(folder.id, pinned: !folder.pinned),
    ),
    onRemoveProjectFolder: (folder) =>
        unawaited(workspaceService.removeProjectFolder(folder.id)),
    onNewSession: onNewSession,
    onSelectSession: onSelectLocalSession,
    onSelectSearchHit: (hit, query) =>
        onSelectSearchHit(hit, query, closeFloatingSidebar: floatPanels),
    onTogglePinSession: sessionManager.togglePinSession,
    onCloseSession: (id) => unawaited(sessionManager.closeSession(id)),
    onOpenSettings: onOpenSettings,
  );
}

/// Builds the collapsible right [ContextPanel] wired to plan, review, graph,
/// changes, usage, browser, and diagnostics tabs.
Widget buildShellContextPanel({
  required ShellLayoutCoordinator layout,
  required ShellPanelLayoutMetrics metrics,
  required ContextPanelTab activeTab,
  required bool showLogTab,
  required LogBuffer logBuffer,
  required String Function() buildDiagnosticsBundle,
  required AgentRegistry agentRegistry,
  required SessionManager sessionManager,
  required SessionController? effectiveSession,
  WorkspacePathCatalog workspacePathCatalog = WorkspacePathCatalog.empty,
  required ValueNotifier<({String? entryId, bool atBottom})>
  mainlineReadingPosition,
  required ValueChanged<String> onSelectEntry,
  required ValueChanged<ComposerForkAnchor> onRequestFork,
  required ValueChanged<String> onPrefillComposer,
  required void Function([String? targetSessionId, String? targetBranchId])
  onOpenTurnGraph,
  required VoidCallback onClearActiveRemoteSession,
  required void Function(String nodeId, String sessionId) onSelectRemoteSession,
  required ValueChanged<String> onInspectDiff,
  required ValueChanged<FileLinkTarget> onOpenFileLink,
  required void Function(
    String pathOrUrl, {
    Uint8List? bytes,
    String? displayName,
  })
  onOpenImageLightbox,
  required AppSettings settings,
  required SettingsService settingsService,
  required BuiltInBrowserService? browserService,
  required RemoteShellCoordinator remoteCoordinator,
  required CommandRegistry commandRegistry,
  required void Function({SettingsTab initialTab}) onOpenSettings,
}) {
  return ContextPanel(
    isOpen: metrics.effectiveContextOpen,
    activeTab: activeTab,
    showLogTab: showLogTab,
    onSelectTab: layout.selectContextTab,
    logBuffer: logBuffer,
    buildDiagnosticsBundle: buildDiagnosticsBundle,
    agentRegistry: agentRegistry,
    activeSession: effectiveSession,
    workspacePathCatalog: workspacePathCatalog,
    focusedReviewToolCallId: layout.focusedReviewToolCallId,
    reviewFocusRevision: layout.reviewFocusRevision,
    focusedBranchId: layout.focusedBranchId,
    branchFocusRevision: layout.branchFocusRevision,
    mainlineReadingPosition: mainlineReadingPosition,
    onSelectEntry: onSelectEntry,
    onRequestFork: onRequestFork,
    onPrefillComposer: onPrefillComposer,
    onOpenTurnGraph: onOpenTurnGraph,
    onOpenSessionPortal: (target) => _handleShellSessionPortal(
      target: target,
      sessionManager: sessionManager,
      remoteCoordinator: remoteCoordinator,
      onClearActiveRemoteSession: onClearActiveRemoteSession,
      onSelectRemoteSession: onSelectRemoteSession,
      onOpenTurnGraph: onOpenTurnGraph,
    ),
    remoteAgents: effectiveSession != null && effectiveSession.isRemoteMirror
        ? (remoteCoordinator.activeNode?.agents ?? const <HubRemoteAgent>[])
        : const <HubRemoteAgent>[],
    onInspectDiff: onInspectDiff,
    previewRequest: layout.activePreviewRequest,
    previewRequestRevision: layout.previewRequestRevision,
    onOpenFileLink: onOpenFileLink,
    onOpenImageLightbox: onOpenImageLightbox,
    settings: settings,
    settingsService: settingsService,
    browserService: browserService,
    remoteFileReader: remoteCoordinator.fileReader,
    remoteFileWriter: remoteCoordinator.fileWriter,
    remoteNodeId: remoteCoordinator.activeNodeId,
    remoteNodeName: remoteCoordinator.activeNodeName,
    commandRegistry: commandRegistry,
    nativeAutoCompactEnvVarFor: (agentId) => sessionManager.acpdEngineBridge
        ?.observedNativeAutoCompactEnvVarFor(agentId),
    onOpenAllUsage: () => onOpenSettings(initialTab: SettingsTab.usage),
    onOpenBrowserSettings: () =>
        onOpenSettings(initialTab: SettingsTab.browser),
    width: metrics.contextPanelWidth,
    isResizing: layout.draggingContextPanelWidth != null,
    elevatedOverlay: metrics.floatPanels,
  );
}

void _handleShellSessionPortal({
  required PolyglotSessionPortalTarget target,
  required SessionManager sessionManager,
  required RemoteShellCoordinator remoteCoordinator,
  required VoidCallback onClearActiveRemoteSession,
  required void Function(String nodeId, String sessionId) onSelectRemoteSession,
  required void Function([String? targetSessionId, String? targetBranchId])
  onOpenTurnGraph,
}) => handleShellSessionPortalNavigation(
  target: target,
  hasLocalSession: (id) => sessionManager.sessionById(id) != null,
  isRemoteConnected: remoteCoordinator.isConnected,
  localNodeId: remoteCoordinator.localNodeId,
  localNodeIdentity: remoteCoordinator.localNodeIdentity,
  activeRemoteSession: remoteCoordinator.isConnected
      ? remoteCoordinator.activeSession
      : null,
  hasRemoteNode: (nodeId) =>
      remoteCoordinator.remoteNodes.any((node) => node.nodeId == nodeId),
  findRemoteSessionById: remoteCoordinator.findRemoteSessionById,
  onClearActiveRemoteSession: onClearActiveRemoteSession,
  onSelectLocalSession: sessionManager.selectSession,
  onSelectRemoteSession: onSelectRemoteSession,
  onOpenTurnGraph: onOpenTurnGraph,
);

/// Routes a tapped [PolyglotSessionPortalTarget] across local sessions,
/// connected Relay Hub remote sessions, and Turn Graph side branches.
///
/// Guards remote routing against disconnected relays, self-node echoes
/// (`targetNodeId == localNodeId`), and unknown peer node IDs. Supports
/// remote+branch chaining and active remote mirror fallbacks when a remote
/// session is outside the Relay Hub's 50-session inventory cache.
void handleShellSessionPortalNavigation({
  required PolyglotSessionPortalTarget target,
  required bool Function(String sessionId) hasLocalSession,
  required bool isRemoteConnected,
  required String? localNodeId,
  LocalNodeIdentity? localNodeIdentity,
  ({String nodeId, String sessionId})? activeRemoteSession,
  required bool Function(String nodeId) hasRemoteNode,
  required ({String nodeId, String sessionId})? Function(String sessionId)
  findRemoteSessionById,
  required VoidCallback onClearActiveRemoteSession,
  required ValueChanged<String> onSelectLocalSession,
  required void Function(String nodeId, String sessionId) onSelectRemoteSession,
  required void Function([String? targetSessionId, String? targetBranchId])
  onOpenTurnGraph,
}) {
  final sessionId = target.sessionId?.trim();
  final rawNodeId = target.nodeId?.trim();
  final nodeId =
      (activeRemoteSession != null &&
          rawNodeId != null &&
          rawNodeId.isNotEmpty &&
          rawNodeId != localNodeId &&
          !hasRemoteNode(rawNodeId) &&
          (localNodeIdentity?.localEngineNodeId.isNotEmpty == true &&
              rawNodeId == localNodeIdentity!.localEngineNodeId))
      ? activeRemoteSession.nodeId
      : rawNodeId;
  final hasSession = sessionId != null && sessionId.isNotEmpty;
  final hasNode = nodeId != null && nodeId.isNotEmpty;
  final isSelfNode =
      hasNode &&
      (activeRemoteSession == null
          ? (localNodeIdentity?.matchesExplicit(nodeId) ??
                (localNodeId != null && nodeId == localNodeId))
          : (localNodeId != null && nodeId == localNodeId));

  bool canRouteRemoteNode(String id) =>
      isRemoteConnected &&
      (localNodeId == null || id != localNodeId) &&
      hasRemoteNode(id);

  // Branch-only target (no sessionId): open local Turn Graph unless bound to an
  // external remote node.
  if (!hasSession) {
    if (target.hasBranch && (!hasNode || isSelfNode)) {
      onOpenTurnGraph(null, target.branchId);
    }
    return;
  }

  // Resolve destination once: explicit remote node -> local -> remote lookup ->
  // active remote mirror fallback (for remote sessions beyond top-50 cache).
  String? resolvedRemoteNodeId;
  var resolvedLocal = false;
  var alreadyActiveRemote = false;

  if (hasNode && !isSelfNode) {
    if (canRouteRemoteNode(nodeId)) {
      final hit = findRemoteSessionById(sessionId);
      if (hit?.nodeId == nodeId || !hasLocalSession(sessionId)) {
        resolvedRemoteNodeId = nodeId;
      } else {
        resolvedLocal = true;
      }
    } else if (hasLocalSession(sessionId)) {
      resolvedLocal = true;
    } else {
      return;
    }
  } else if (hasLocalSession(sessionId)) {
    resolvedLocal = true;
  } else if (activeRemoteSession != null &&
      activeRemoteSession.sessionId == sessionId &&
      canRouteRemoteNode(activeRemoteSession.nodeId)) {
    alreadyActiveRemote = true;
  } else {
    final hit = findRemoteSessionById(sessionId);
    if (hit != null && canRouteRemoteNode(hit.nodeId)) {
      resolvedRemoteNodeId = hit.nodeId;
    } else if (activeRemoteSession != null &&
        canRouteRemoteNode(activeRemoteSession.nodeId)) {
      resolvedRemoteNodeId = activeRemoteSession.nodeId;
    }
  }

  if (resolvedLocal) {
    onClearActiveRemoteSession();
    if (target.hasBranch) {
      onOpenTurnGraph(sessionId, target.branchId);
    } else {
      onSelectLocalSession(sessionId);
    }
  } else if (alreadyActiveRemote) {
    if (target.hasBranch) {
      onOpenTurnGraph(null, target.branchId);
    }
  } else if (resolvedRemoteNodeId != null) {
    onSelectRemoteSession(resolvedRemoteNodeId, sessionId);
    if (target.hasBranch) {
      onOpenTurnGraph(null, target.branchId);
    }
  }
}
