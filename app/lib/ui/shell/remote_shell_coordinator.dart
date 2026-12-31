import 'dart:async';
import 'dart:convert';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../../agents/agent_adapter.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/acpd_ffi_service.dart' show kDesktopLocalEngineNodeId;
import '../../infra/file_preview_loader.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/log_buffer.dart';
import '../../services/app_settings.dart';
import '../../services/hub_relay_service.dart';
import '../../services/shell_assistant_service.dart';
import '../../services/skills_registry.dart';
import '../../session/session_controller.dart';
import '../features/preview/image_lightbox_dialog.dart';
import '../features/preview/preview_plugin.dart';

/// Resolved remote node context for preview links, diffs, and image lightbox
/// fetches originating from either the active remote session or the currently
/// open remote preview tab.
@immutable
final class RemotePreviewContext {
  const RemotePreviewContext({this.nodeId, this.nodeName, this.workspacePath});

  static const RemotePreviewContext local = RemotePreviewContext();

  final String? nodeId;
  final String? nodeName;
  final String? workspacePath;

  bool get isRemote => nodeId != null && nodeId!.isNotEmpty;
}

/// Shell-level UI coordinator encapsulating remote session selection, Hero
/// remote target draft state, on-demand remote skills preloading, remote shell
/// / preview bindings, and remote session creation flows.
///
/// Keeps `AppShell` focused on layout and local workspace orchestration instead
/// of scattering `HubRelayService` null-checks and remote branching across the
/// main shell widget.
final class RemoteShellCoordinator extends ChangeNotifier {
  RemoteShellCoordinator({HubRelayService? relayService, this.logBuffer})
    : _relay = relayService {
    _relay?.addListener(_onRelayChanged);
  }

  HubRelayService? _relay;
  final LogBuffer? logBuffer;

  ({String nodeId, String sessionId})? _activeSession;
  String? _draftNodeId;
  String? _draftWorkspacePath;
  String? _draftAgentId;
  String? _draftModelId;
  String? _draftThoughtLevel;
  String? _draftModeId;
  bool _disposed = false;

  HubRelayService? get relayService => _relay;

  bool get isConnected => _relay != null && _relay!.isConnected;

  ({String nodeId, String sessionId})? get activeSession => _activeSession;
  String? get draftNodeId => _draftNodeId;
  String? get draftWorkspacePath => _draftWorkspacePath;
  String? get draftAgentId => _draftAgentId;
  String? get draftModelId => _draftModelId;
  String? get draftThoughtLevel => _draftThoughtLevel;
  String? get draftModeId => _draftModeId;

  HubNodeInfo? get draftNode {
    final id = _draftNodeId;
    if (id == null || id.isEmpty || !isConnected) return null;
    return _relay!.nodeById(id);
  }

  /// Resolves the active remote [HubRemoteAgent] for the currently targeted Hero
  /// draft node, preferring [_draftAgentId] when installed on that node.
  HubRemoteAgent? get effectiveDraftAgent {
    final node = draftNode;
    if (node == null || node.agents.isEmpty) return null;
    if (_draftAgentId != null && _draftAgentId!.isNotEmpty) {
      for (final a in node.agents) {
        if (a.id == _draftAgentId && a.installed) return a;
      }
    }
    for (final a in node.agents) {
      if (a.installed) return a;
    }
    return node.agents.first;
  }

  List<HubNodeInfo> get remoteNodes =>
      isConnected ? _relay!.remoteNodes : const <HubNodeInfo>[];

  String? get localNodeId => _relay?.localNodeId;

  String? get localDeviceName => _relay?.localDeviceName;

  LocalNodeIdentity get localNodeIdentity =>
      _relay?.localNodeIdentity ??
      LocalNodeIdentity(localEngineNodeId: kDesktopLocalEngineNodeId);

  /// Resolves a human-friendly node display name for [sourceNodeId], matching
  /// connected Hub peer nodes as well as this local Desktop node.
  ///
  /// When [isRemoteMirror] is `true`, only this Desktop's paired Hub `deviceId`
  /// maps to [localDeviceName] — never [kDesktopLocalEngineNodeId] — so an
  /// older remote host emitting its own `'desktop-ffi'` engine ID attributes to
  /// [activeNodeName] instead of misattributing to the local viewer.
  String? resolveNodeDisplayName(
    String? sourceNodeId, {
    bool isRemoteMirror = false,
  }) {
    final clean = sourceNodeId?.trim() ?? '';
    if (clean.isEmpty) return null;
    final peer = _relay?.nodeById(clean);
    if (peer != null && peer.name.trim().isNotEmpty) {
      return peer.name.trim();
    }
    if (isRemoteMirror) {
      final pairedId = localNodeIdentity.pairedDeviceId;
      if (pairedId.isNotEmpty && clean == pairedId) {
        final name = localDeviceName?.trim();
        if (name != null && name.isNotEmpty) return name;
      }
      if (clean == kDesktopLocalEngineNodeId) {
        final remoteName = activeNodeName?.trim();
        if (remoteName != null && remoteName.isNotEmpty) return remoteName;
      }
      return null;
    }
    if (localNodeIdentity.matchesExplicit(clean)) {
      final name = localDeviceName?.trim();
      if (name != null && name.isNotEmpty) return name;
    }
    return null;
  }

  /// Finds the first online remote session matching [sessionId].
  ({String nodeId, String sessionId})? findRemoteSessionById(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return null;
    for (final node in remoteNodes) {
      for (final s in node.sessions) {
        if (s.id == trimmed) {
          return (nodeId: node.nodeId, sessionId: s.id);
        }
      }
    }
    return null;
  }

  /// Resolves full metadata for a known remote session `(nodeId, sessionId)`.
  ({HubNodeInfo node, HubRemoteSession session, HubRemoteProject? project})?
  findRemoteSession(String nodeId, String sessionId) {
    final node = _relay?.nodeById(nodeId);
    if (node == null) return null;
    for (final s in node.sessions) {
      if (s.id == sessionId) {
        HubRemoteProject? project;
        if (s.projectId != null && s.projectId!.isNotEmpty) {
          for (final p in node.projects) {
            if (p.id == s.projectId) {
              project = p;
              break;
            }
          }
        }
        return (node: node, session: s, project: project);
      }
    }
    return null;
  }

  String? get activeNodeId => isConnected ? _activeSession?.nodeId : null;

  String? get activeNodeName {
    final nodeId = activeNodeId;
    if (nodeId == null) return null;
    return _relay?.nodeById(nodeId)?.name ?? nodeId;
  }

  HubNodeInfo? get activeNode {
    final nodeId = activeNodeId;
    if (nodeId == null) return null;
    return _relay?.nodeById(nodeId);
  }

  RemoteSessionMirror? get activeMirror {
    final active = _activeSession;
    if (active == null || !isConnected) return null;
    return _relay!.mirrorFor(active.nodeId, active.sessionId);
  }

  SessionController? get activeMirrorController {
    final active = _activeSession;
    if (active == null || !isConnected) return null;
    return _relay!.mirrorControllerFor(active.nodeId, active.sessionId);
  }

  String? get activeSessionKey {
    final active = _activeSession;
    if (active == null || !isConnected) return null;
    return 'remote::${active.nodeId}::${active.sessionId}';
  }

  String? hostDeviceNameFor(SessionController? effectiveSession) {
    if (effectiveSession != null &&
        effectiveSession.isRemoteMirror &&
        activeNodeName != null) {
      return activeNodeName;
    }
    return localDeviceName;
  }

  /// Updates the backing [HubRelayService] instance when `AppShell` receives a
  /// new widget configuration.
  void updateRelayService(HubRelayService? next) {
    if (_relay == next) return;
    _relay?.removeListener(_onRelayChanged);
    _relay = next;
    _relay?.addListener(_onRelayChanged);
    _notifyIfAlive();
  }

  // ---------------------------------------------------------------------------
  // Remote shell & skills bindings for EmptyStateView and TranscriptView
  // ---------------------------------------------------------------------------

  ShellAssistantProvider? get draftShellAssistant {
    final nodeId = _draftNodeId;
    if (nodeId == null || !isConnected) return null;
    return _relay!.remoteShellAssistantFor(nodeId);
  }

  String? get draftShellTargetLabel {
    final nodeId = _draftNodeId;
    if (nodeId == null || !isConnected) return null;
    return _relay!.remoteShellTargetLabel(nodeId);
  }

  List<PolyglotSkill>? cachedSkillsForDraft({required String agentId}) {
    final nodeId = _draftNodeId;
    if (nodeId == null || !isConnected) return null;
    return _relay!
        .cachedRemoteSkills(
          nodeId: nodeId,
          workspacePath: _draftWorkspacePath,
          agentId: agentId,
        )
        ?.skills;
  }

  List<AvailableCommand>? cachedCommandsForDraft({required String agentId}) {
    final nodeId = _draftNodeId;
    if (nodeId == null || !isConnected) return null;
    return _relay!
        .cachedRemoteSkills(
          nodeId: nodeId,
          workspacePath: _draftWorkspacePath,
          agentId: agentId,
        )
        ?.commands;
  }

  ShellAssistantProvider? shellAssistantForSession(
    SessionController session, {
    required ShellAssistantProvider? localFallback,
  }) {
    final nodeId = activeNodeId;
    if (session.isRemoteMirror && nodeId != null) {
      return _relay!.remoteShellAssistantFor(nodeId);
    }
    return localFallback;
  }

  String? shellTargetLabelForSession(SessionController session) {
    final nodeId = activeNodeId;
    if (session.isRemoteMirror && nodeId != null) {
      return _relay!.remoteShellTargetLabel(nodeId);
    }
    return null;
  }

  List<PolyglotSkill>? cachedSkillsForSession(SessionController session) {
    final nodeId = activeNodeId;
    if (!session.isRemoteMirror || nodeId == null) return null;
    return _relay!
        .cachedRemoteSkills(
          nodeId: nodeId,
          workspacePath: session.state.workspacePath,
          agentId: session.profile.id,
        )
        ?.skills;
  }

  List<AvailableCommand>? cachedCommandsForSession(SessionController session) {
    final nodeId = activeNodeId;
    if (!session.isRemoteMirror || nodeId == null) return null;
    return _relay!
        .cachedRemoteSkills(
          nodeId: nodeId,
          workspacePath: session.state.workspacePath,
          agentId: session.profile.id,
        )
        ?.commands;
  }

  // ---------------------------------------------------------------------------
  // Preview & Lightbox callbacks (zero HubRelayService leakage into preview UI)
  // ---------------------------------------------------------------------------

  RemoteFilePreviewReader? get fileReader {
    final relay = _relay;
    if (relay == null || !relay.isConnected) return null;
    return (
      nodeId,
      path, {
      workspacePath,
      mimeTypeOverride,
      diffOldTextOverride,
      forceRefresh = false,
    }) => relay.readRemoteFilePayload(
      nodeId: nodeId,
      path: path,
      workspacePath: workspacePath,
      mimeTypeOverride: mimeTypeOverride,
      diffOldTextOverride: diffOldTextOverride,
      forceRefresh: forceRefresh,
    );
  }

  RemoteFilePreviewWriter? get fileWriter {
    final relay = _relay;
    if (relay == null || !relay.isConnected) return null;
    return (nodeId, path, text, {workspacePath}) => relay.writeRemoteFile(
      nodeId: nodeId,
      path: path,
      text: text,
      workspacePath: workspacePath,
    );
  }

  RemoteAssetPreviewLoader? assetLoaderForSession(SessionController session) {
    final nodeId = activeNodeId;
    if (!session.isRemoteMirror || nodeId == null) return null;
    final relay = _relay!;
    return (path, {workspacePath}) => relay.readRemoteFilePayload(
      nodeId: nodeId,
      path: path,
      workspacePath: workspacePath ?? session.state.workspacePath,
    );
  }

  /// Chunked `node.file.transfer.*` uploader targeting the Hero draft's
  /// selected remote node, or `null` when targeting the local machine.
  RemoteFileUploader? get draftFileUploader {
    final nodeId = _draftNodeId;
    final relay = _relay;
    if (nodeId == null ||
        nodeId.isEmpty ||
        relay == null ||
        !relay.isConnected) {
      return null;
    }
    final workspacePath = _draftWorkspacePath;
    return ({
      required filename,
      required bytes,
      mimeType,
      transferId,
      onProgress,
      cancelToken,
    }) => relay.uploadFileToRemoteNode(
      nodeId: nodeId,
      filename: filename,
      bytes: bytes,
      mimeType: mimeType,
      workspacePath: workspacePath,
      transferId: transferId,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  /// Best-effort transfer aborter for the Hero draft's selected remote node.
  RemoteFileTransferAborter? get draftFileTransferAborter {
    final nodeId = _draftNodeId;
    final relay = _relay;
    if (nodeId == null ||
        nodeId.isEmpty ||
        relay == null ||
        !relay.isConnected) {
      return null;
    }
    return (transferId, {reason}) => relay.abortRemoteFileTransfer(
      nodeId: nodeId,
      transferId: transferId,
      reason: reason,
    );
  }

  /// Chunked `node.file.transfer.*` uploader for an active mirrored remote
  /// session, or `null` for local sessions.
  RemoteFileUploader? fileUploaderForSession(SessionController session) {
    final nodeId = activeNodeId;
    final relay = _relay;
    if (!session.isRemoteMirror || nodeId == null || relay == null) {
      return null;
    }
    final sessionId = session.state.id;
    final workspacePath = session.state.workspacePath;
    return ({
      required filename,
      required bytes,
      mimeType,
      transferId,
      onProgress,
      cancelToken,
    }) => relay.uploadFileToRemoteNode(
      nodeId: nodeId,
      filename: filename,
      bytes: bytes,
      mimeType: mimeType,
      sessionId: sessionId,
      workspacePath: workspacePath,
      transferId: transferId,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  /// Best-effort transfer aborter for an active mirrored remote session.
  RemoteFileTransferAborter? fileTransferAborterForSession(
    SessionController session,
  ) {
    final nodeId = activeNodeId;
    final relay = _relay;
    if (!session.isRemoteMirror || nodeId == null || relay == null) {
      return null;
    }
    return (transferId, {reason}) => relay.abortRemoteFileTransfer(
      nodeId: nodeId,
      transferId: transferId,
      reason: reason,
    );
  }

  RemotePreviewContext resolvePreviewContext(
    FilePreviewRequest? activePreview,
  ) {
    final active = _activeSession;
    if (active != null && isConnected) {
      final mirror = _relay!.mirrorFor(active.nodeId, active.sessionId);
      return RemotePreviewContext(
        nodeId: active.nodeId,
        nodeName: _relay!.nodeById(active.nodeId)?.name ?? active.nodeId,
        workspacePath: mirror?.header?.workspacePath,
      );
    }
    if (activePreview != null && activePreview.isRemoteNode) {
      final nodeId = activePreview.remoteNodeId!;
      return RemotePreviewContext(
        nodeId: nodeId,
        nodeName:
            activePreview.remoteNodeName ??
            _relay?.nodeById(nodeId)?.name ??
            nodeId,
        workspacePath: activePreview.workspacePath,
      );
    }
    return RemotePreviewContext.local;
  }

  Future<LightboxImageItem?> loadRemoteLightboxItem({
    required String normalizedPath,
    required RemotePreviewContext previewContext,
    String? displayName,
  }) async {
    final relay = _relay;
    final nodeId = previewContext.nodeId;
    if (relay == null || !relay.isConnected || nodeId == null) return null;
    try {
      final payload = await relay.readRemoteFilePayload(
        nodeId: nodeId,
        path: normalizedPath,
        workspacePath: previewContext.workspacePath,
      );
      if (payload.isDeleted || payload.error != null) return null;
      Uint8List? decoded;
      String? svgDataUri;
      if (payload.descriptor.isSvg ||
          normalizedPath.toLowerCase().endsWith('.svg')) {
        final svgText =
            payload.text ??
            (payload.bytes != null
                ? utf8.decode(payload.bytes!, allowMalformed: true)
                : null);
        if (svgText != null && svgText.trim().isNotEmpty) {
          svgDataUri =
              'data:image/svg+xml;base64,${base64Encode(utf8.encode(svgText))}';
        }
      } else {
        decoded = payload.bytes;
      }
      if (decoded == null && svgDataUri == null) return null;
      return LightboxImageItem(
        displayName: displayName ?? normalizedPath.split(RegExp(r'[/\\]')).last,
        url: svgDataUri,
        bytes: decoded,
      );
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Session & draft mutations
  // ---------------------------------------------------------------------------

  void selectDraftTarget(
    String? nodeId, {
    String? workspacePath,
    required String agentId,
  }) {
    if (nodeId == null) {
      if (_draftNodeId == null &&
          _draftWorkspacePath == null &&
          _draftAgentId == null &&
          _draftModelId == null &&
          _draftThoughtLevel == null &&
          _draftModeId == null) {
        return;
      }
      _draftNodeId = null;
      _draftWorkspacePath = null;
      _draftAgentId = null;
      _draftModelId = null;
      _draftThoughtLevel = null;
      _draftModeId = null;
      _notifyIfAlive();
      return;
    }
    final nodeChanged = _draftNodeId != nodeId;
    if (nodeChanged) {
      if (workspacePath == null) {
        _draftWorkspacePath = null;
      }
      _draftAgentId = null;
      _draftModelId = null;
      _draftThoughtLevel = null;
      _draftModeId = null;
    }
    _draftNodeId = nodeId;
    if (workspacePath != null) {
      _draftWorkspacePath = workspacePath.isEmpty ? null : workspacePath;
    }
    final resolvedAgentId = effectiveDraftAgent?.id ?? agentId;
    _ensureSkillsLoaded(
      nodeId: nodeId,
      workspacePath: _draftWorkspacePath,
      agentId: resolvedAgentId,
    );
    _notifyIfAlive();
  }

  void selectDraftAgentModel(String agentId, String? modelId) {
    if (_draftNodeId == null) return;
    final sameAgent = (effectiveDraftAgent?.id ?? _draftAgentId) == agentId;
    _draftAgentId = agentId;
    _draftModelId = (modelId != null && modelId.isNotEmpty) ? modelId : null;
    if (!sameAgent) {
      _draftThoughtLevel = null;
      _draftModeId = null;
    }
    _ensureSkillsLoaded(
      nodeId: _draftNodeId!,
      workspacePath: _draftWorkspacePath,
      agentId: agentId,
    );
    _notifyIfAlive();
  }

  void selectDraftThoughtLevel(String level) {
    if (_draftNodeId == null) return;
    _draftThoughtLevel = level;
    _notifyIfAlive();
  }

  void selectDraftMode(String modeId) {
    if (_draftNodeId == null) return;
    _draftModeId = modeId;
    _notifyIfAlive();
  }

  void onDraftAgentChanged(String agentId) {
    final nodeId = _draftNodeId;
    if (nodeId == null) return;
    _ensureSkillsLoaded(
      nodeId: nodeId,
      workspacePath: _draftWorkspacePath,
      agentId: effectiveDraftAgent?.id ?? agentId,
    );
  }

  void selectSession(String nodeId, String sessionId) {
    final prev = _activeSession;
    if (prev != null &&
        (prev.nodeId != nodeId || prev.sessionId != sessionId)) {
      _relay?.unsubscribeRemoteSession(prev.nodeId, prev.sessionId);
    }
    _relay?.setActiveRemoteSession(nodeId, sessionId);
    _relay?.subscribeRemoteSession(
      nodeId,
      sessionId,
      trigger: HubSubscribeTrigger.manual,
    );
    final mirrorHeader = _relay?.mirrorFor(nodeId, sessionId)?.header;
    _ensureSkillsLoaded(
      nodeId: nodeId,
      workspacePath: mirrorHeader?.workspacePath,
      agentId: mirrorHeader?.agentId,
    );
    _activeSession = (nodeId: nodeId, sessionId: sessionId);
    _notifyIfAlive();
  }

  void clearActiveSession() {
    final prev = _activeSession;
    if (prev == null) return;
    _relay?.setActiveRemoteSession(null, null);
    _relay?.unsubscribeRemoteSession(prev.nodeId, prev.sessionId);
    _activeSession = null;
    _notifyIfAlive();
  }

  Future<bool> createAndSelectSession(
    String nodeId, {
    String? projectId,
    String? workspacePath,
  }) async {
    final relay = _relay;
    if (relay == null || !relay.isConnected) return false;
    try {
      final created = await relay.createRemoteSession(
        nodeId: nodeId,
        projectId: projectId,
        workspacePath: workspacePath,
      );
      if (_disposed) return false;
      selectSession(nodeId, created.id);
      return true;
    } catch (err) {
      logBuffer?.add(
        LogSource.app,
        '[RelayHub] Failed to create remote session on $nodeId: $err',
        tag: 'relay',
      );
      return false;
    }
  }

  /// Handles EmptyState prompt submission when a remote peer node is targeted.
  /// Returns `true` when handled remotely, or `false` to proceed locally.
  Future<bool> submitFromEmptyState({
    required String text,
    required String agentId,
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
  }) async {
    final targetNodeId = _draftNodeId;
    final relay = _relay;
    if (targetNodeId == null || relay == null || !relay.isConnected) {
      return false;
    }
    final remoteWs = _draftWorkspacePath;
    final effectiveAgentId =
        effectiveDraftAgent?.id ?? _draftAgentId ?? agentId;
    final effectiveModelId = _draftModelId;
    final effectiveThought = _draftThoughtLevel;
    final effectiveMode = _draftModeId;
    final sessionAtts = attachments
        .where((a) => a.kind == ComposerAttachmentKind.session)
        .toList(growable: false);
    final structuredAtts = attachments
        .where((a) => a.kind != ComposerAttachmentKind.session)
        .toList(growable: false);
    final wirePrompt = sessionAtts.isEmpty
        ? text.trim()
        : AgentAdapter.formatRemoteContextAttachments(
            text.trim(),
            sessionAtts,
            targetNodeId: targetNodeId,
            localNodeId: relay.localNodeId,
            localDeviceName: relay.localDeviceName,
          );
    final created = await relay.createRemoteSession(
      nodeId: targetNodeId,
      workspacePath: remoteWs != null && remoteWs.isNotEmpty ? remoteWs : null,
      agentId: effectiveAgentId,
      modelId: effectiveModelId,
      thoughtLevel: effectiveThought,
      modeId: effectiveMode,
    );
    if (_disposed) return true;
    _draftNodeId = null;
    _draftWorkspacePath = null;
    _draftAgentId = null;
    _draftModelId = null;
    _draftThoughtLevel = null;
    _draftModeId = null;
    selectSession(targetNodeId, created.id);
    if (wirePrompt.isNotEmpty || structuredAtts.isNotEmpty) {
      relay.sendRemotePrompt(
        nodeId: targetNodeId,
        sessionId: created.id,
        prompt: wirePrompt,
        attachments: structuredAtts,
      );
    }
    return true;
  }

  /// Handles EmptyState multi-agent broadcast when a remote peer node is
  /// targeted. Returns `true` when handled remotely, or `false` to proceed
  /// locally.
  Future<bool> broadcastFromEmptyState({
    required String text,
    required String agentId,
    required List<BroadcastTargetSlot> targets,
    required bool autoLand,
    required BranchReturnPolicy returnPolicy,
    required bool singleRound,
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
  }) async {
    final targetNodeId = _draftNodeId;
    final relay = _relay;
    if (targetNodeId == null || relay == null || !relay.isConnected) {
      return false;
    }
    final remoteWs = _draftWorkspacePath;
    final primaryAgentId = targets.isNotEmpty
        ? targets.first.agentId
        : (effectiveDraftAgent?.id ?? _draftAgentId ?? agentId);
    final created = await relay.createRemoteSession(
      nodeId: targetNodeId,
      workspacePath: remoteWs != null && remoteWs.isNotEmpty ? remoteWs : null,
      agentId: primaryAgentId,
      modelId: _draftModelId,
      thoughtLevel: _draftThoughtLevel,
      modeId: _draftModeId,
    );
    if (_disposed) return true;
    _draftNodeId = null;
    _draftWorkspacePath = null;
    _draftAgentId = null;
    _draftModelId = null;
    _draftThoughtLevel = null;
    _draftModeId = null;
    selectSession(targetNodeId, created.id);
    final mirrorCtrl = relay.mirrorControllerFor(targetNodeId, created.id);
    await mirrorCtrl.broadcastPrompt(
      prompt: text.trim(),
      targets: targets
          .take(kMaxBroadcastTargets)
          .map((s) => s.toBranchTargetSpec())
          .toList(growable: false),
      autoLand: autoLand,
      returnPolicy: returnPolicy,
      maxRounds: returnPolicy.isDirectMode ? 1 : null,
      attachments: attachments,
    );
    return true;
  }

  /// Handles EmptyState `!` / `!!` shell execution when a remote peer node is
  /// targeted. Returns `true` when handled remotely, or `false` to run locally.
  Future<bool> runShellFromEmptyState({
    required String command,
    required bool sharedWithAgent,
    required String agentId,
  }) async {
    final targetNodeId = _draftNodeId;
    if (targetNodeId == null) return false;
    final relay = _relay;
    if (relay == null || !relay.isConnected) return true;
    final remoteWs = _draftWorkspacePath;
    final effectiveAgentId =
        effectiveDraftAgent?.id ?? _draftAgentId ?? agentId;
    final created = await relay.createRemoteSession(
      nodeId: targetNodeId,
      workspacePath: remoteWs != null && remoteWs.isNotEmpty ? remoteWs : null,
      agentId: effectiveAgentId,
      modelId: _draftModelId,
      thoughtLevel: _draftThoughtLevel,
      modeId: _draftModeId,
    );
    if (_disposed) return true;
    _draftNodeId = null;
    _draftWorkspacePath = null;
    _draftAgentId = null;
    _draftModelId = null;
    _draftThoughtLevel = null;
    _draftModeId = null;
    selectSession(targetNodeId, created.id);
    await relay.runRemoteShellCommand(
      nodeId: targetNodeId,
      sessionId: created.id,
      command: command,
      sharedWithAgent: sharedWithAgent,
      workspacePath: remoteWs != null && remoteWs.isNotEmpty ? remoteWs : null,
    );
    return true;
  }

  void _ensureSkillsLoaded({
    required String nodeId,
    String? workspacePath,
    String? agentId,
  }) {
    final relay = _relay;
    if (relay == null || !relay.isConnected) return;
    unawaited(
      relay
          .listRemoteSkills(
            nodeId: nodeId,
            workspacePath: workspacePath,
            agentId: agentId,
          )
          .catchError(
            (Object _) => RemoteNodeSkillsSnapshot(
              nodeId: nodeId,
              skills: const <PolyglotSkill>[],
              commands: const <AvailableCommand>[],
              fetchedAt: DateTime.now(),
              workspacePath: workspacePath,
              agentId: agentId,
            ),
          ),
    );
  }

  void _onRelayChanged() => _notifyIfAlive();

  void _notifyIfAlive() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _relay?.removeListener(_onRelayChanged);
    super.dispose();
  }
}
