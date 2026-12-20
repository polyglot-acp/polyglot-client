import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'http_client_factory.dart';

/// Current wire version of Polyglot Node/Hub Protocol v1.
/// Matches `polyglot-acpd/spec/hub-protocol-v1.schema.json` and `polyglot-server`.
const int kHubProtocolVersion = 1;

/// Canonical Hub Protocol v1 message types plus Milestone 1 C2C aliases
/// accepted by `polyglot-server`.
abstract final class HubMessageType {
  static const String ack = 'ack';
  static const String error = 'error';

  static const String nodeRegister = 'node.register';
  static const String nodeHeartbeat = 'node.heartbeat';
  static const String nodeInventory = 'node.inventory';
  static const String nodePresence = 'node.presence';
  static const String nodeSessionsList = 'node.sessions.list';
  static const String nodeSkillsList = 'node.skills.list';
  static const String nodeFileRead = 'node.file.read';
  static const String nodeFileWrite = 'node.file.write';
  static const String nodeFileTransferInit = 'node.file.transfer.init';
  static const String nodeFileTransferChunk = 'node.file.transfer.chunk';
  static const String nodeFileTransferCommit = 'node.file.transfer.commit';
  static const String nodeFileTransferAbort = 'node.file.transfer.abort';
  static const String nodeMcpCall = 'node.mcp.call';

  static const String sessionCreate = 'session.create';
  static const String sessionUpdate = 'session.update';
  static const String sessionConfigSet = 'session.config.set';
  static const String sessionSwitchProvider = 'session.switch_provider';
  static const String sessionCompact = 'session.compact';
  static const String sessionMainlineReset = 'session.mainline.reset';
  static const String sessionMainlineResetResult =
      'session.mainline.reset.result';
  static const String sessionMainlineUndoReset = 'session.mainline.undo_reset';
  static const String sessionBranchDispose = 'session.branch.dispose';
  static const String sessionBranchDisposed = 'session.branch.disposed';
  static const String sessionBranchBroadcast = 'session.branch.broadcast';
  static const String sessionBranchBroadcastResult =
      'session.branch.broadcast.result';
  static const String sessionBranchFork = 'session.branch.fork';
  static const String sessionBranchLand = 'session.branch.land';
  static const String sessionBranchLandResult = 'session.branch.land.result';
  static const String sessionBranchLandBatch = 'session.branch.land_batch';
  static const String sessionBranchLandBatchResult =
      'session.branch.land_batch.result';
  static const String sessionBranchCancel = 'session.branch.cancel';
  static const String sessionBranchPrune = 'session.branch.prune';
  static const String sessionBranchPeek = 'session.branch.peek';
  static const String sessionBranchPeekResult = 'session.branch.peek.result';
  static const String sessionBranchSend = 'session.branch.send';
  static const String sessionBranchUpdate = 'session.branch.update';
  static const String sessionBranchRestore = 'session.branch.restore';
  static const String sessionShell = 'session.shell';
  static const String shellHighlight = 'shell.highlight';
  static const String shellComplete = 'shell.complete';
  static const String sessionSubscribe = 'session.subscribe';
  static const String sessionUnsubscribe = 'session.unsubscribe';
  static const String sessionEntriesPage = 'session.entries.page';
  static const String sessionSnapshot = 'session.snapshot';
  static const String sessionDelta = 'session.delta';

  static const String promptSend = 'prompt.send';
  static const String promptCancel = 'prompt.cancel';
  static const String promptQueueControl = 'prompt.queue.control';
  static const String sessionPromptAlias = 'session.prompt';

  static const String approvalRequested = 'approval.requested';
  static const String approvalRequestAlias = 'approval.request';
  static const String approvalDecide = 'approval.decide';
  static const String approvalDecisionAlias = 'approval.decision';
  static const String approvalResolved = 'approval.resolved';

  static const String sendToSession = 'orchestration.send_to_session';
  static const String sendToSessionResult =
      'orchestration.send_to_session.result';
  static const String sessionDispatchAlias = 'session.dispatch';

  static const String hostHookInvoke = 'host.hook.invoke';
  static const String hostHookResult = 'host.hook.result';
}

/// Exception thrown by [HubRelayClient] HTTP or WebSocket operations.
final class HubRelayException implements Exception {
  const HubRelayException(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  @override
  String toString() => statusCode != null
      ? 'HubRelayException($statusCode): $message'
      : 'HubRelayException: $message';
}

/// Generates a short random message ID for [HubEnvelope].
String generateHubMessageId() {
  final rng = Random.secure();
  final buf = StringBuffer('msg_');
  for (var i = 0; i < 8; i++) {
    buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// Normalizes a user-entered Relay Hub URL into an HTTP(S) base [Uri] without
/// trailing slash.
Uri parseHubBaseUri(String rawUrl) {
  var trimmed = rawUrl.trim();
  if (trimmed.isEmpty) {
    throw const HubRelayException('Server URL cannot be empty.');
  }
  if (!trimmed.contains('://')) {
    trimmed = 'http://$trimmed';
  }
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null || parsed.host.isEmpty) {
    throw HubRelayException('Invalid server URL: $rawUrl');
  }
  final scheme = switch (parsed.scheme.toLowerCase()) {
    'ws' => 'http',
    'wss' => 'https',
    'http' => 'http',
    'https' => 'https',
    final other => throw HubRelayException(
      'Unsupported URL scheme "$other". Expected http:// or https://.',
    ),
  };
  var path = parsed.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return parsed.replace(
    scheme: scheme,
    path: path,
    query: null,
    fragment: null,
  );
}

/// Resolves a relative API path (e.g. `/v1/ws`) against a normalized base URI.
Uri resolveHubEndpoint(Uri baseUri, String endpointPath, {bool ws = false}) {
  final scheme = ws
      ? (baseUri.scheme == 'https' ? 'wss' : 'ws')
      : baseUri.scheme;
  final cleanEndpoint = endpointPath.startsWith('/')
      ? endpointPath
      : '/$endpointPath';
  final fullPath = baseUri.path.isEmpty
      ? cleanEndpoint
      : '${baseUri.path}$cleanEndpoint';
  return baseUri.replace(
    scheme: scheme,
    path: fullPath,
    query: null,
    fragment: null,
  );
}

Map<String, Object?> _asJsonMap(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((key, value) => MapEntry(key.toString(), value));
  }
  return const <String, Object?>{};
}

List<Map<String, Object?>> _asJsonMapList(Object? raw) {
  if (raw is! List) return const <Map<String, Object?>>[];
  return raw.map(_asJsonMap).toList(growable: false);
}

List<String> _asStringList(Object? raw) {
  if (raw is! List) return const <String>[];
  return raw
      .whereType<Object>()
      .map((e) => e.toString())
      .toList(growable: false);
}

DateTime? _parseDateTime(Object? raw) {
  if (raw is String && raw.trim().isNotEmpty) {
    return DateTime.tryParse(raw.trim())?.toUtc();
  }
  return null;
}

int _asInt(Object? raw, {int fallback = 0}) =>
    raw is num ? raw.toInt() : fallback;

bool _asBool(Object? raw, {bool fallback = false}) =>
    raw is bool ? raw : fallback;

String _asString(Object? raw, {String fallback = ''}) =>
    raw is String ? raw : fallback;

String? _asNullableString(Object? raw) =>
    raw is String && raw.isNotEmpty ? raw : null;

/// Versioned outer wire frame exchanged over WebSocket with `polyglot-server`.
@immutable
final class HubEnvelope {
  HubEnvelope({
    this.version = kHubProtocolVersion,
    String? id,
    required this.type,
    DateTime? timestamp,
    this.nodeId,
    this.correlationId,
    this.payload = const <String, Object?>{},
  }) : id = (id != null && id.isNotEmpty) ? id : generateHubMessageId(),
       timestamp = (timestamp ?? DateTime.now()).toUtc();

  factory HubEnvelope.fromJson(Map<String, Object?> json) {
    return HubEnvelope(
      version: _asInt(json['version'], fallback: kHubProtocolVersion),
      id: _asString(json['id']),
      type: _asString(json['type']),
      timestamp: _parseDateTime(json['timestamp']) ?? DateTime.now().toUtc(),
      nodeId: _asNullableString(json['nodeId']),
      correlationId: _asNullableString(json['correlationId']),
      payload: _asJsonMap(json['payload']),
    );
  }

  final int version;
  final String id;
  final String type;
  final DateTime timestamp;
  final String? nodeId;
  final String? correlationId;
  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'id': id,
    'type': type,
    'timestamp': timestamp.toUtc().toIso8601String(),
    if (nodeId != null && nodeId!.isNotEmpty) 'nodeId': nodeId,
    if (correlationId != null && correlationId!.isNotEmpty)
      'correlationId': correlationId,
    'payload': payload,
  };
}

/// Response from `GET /v1/health`.
@immutable
final class HubHealthInfo {
  const HubHealthInfo({
    required this.ok,
    required this.service,
    required this.version,
    required this.protocolVersion,
    required this.onlineNodes,
  });

  factory HubHealthInfo.fromJson(Map<String, Object?> json) => HubHealthInfo(
    ok: _asBool(json['ok']),
    service: _asString(json['service']),
    version: _asString(json['version']),
    protocolVersion: _asInt(
      json['protocolVersion'],
      fallback: kHubProtocolVersion,
    ),
    onlineNodes: _asInt(json['onlineNodes']),
  );

  final bool ok;
  final String service;
  final String version;
  final int protocolVersion;
  final int onlineNodes;
}

/// Response from `POST /v1/pair`.
@immutable
final class HubPairResponse {
  const HubPairResponse({
    required this.deviceId,
    required this.deviceName,
    required this.role,
    required this.token,
    this.issuedAt,
  });

  factory HubPairResponse.fromJson(Map<String, Object?> json) =>
      HubPairResponse(
        deviceId: _asString(json['deviceId']),
        deviceName: _asString(json['deviceName']),
        role: _asString(json['role'], fallback: 'dual'),
        token: _asString(json['token']),
        issuedAt: _parseDateTime(json['issuedAt']),
      );

  final String deviceId;
  final String deviceName;
  final String role;
  final String token;
  final DateTime? issuedAt;
}

/// Response from `POST /v1/pairing-codes` (minted by an already-paired device).
@immutable
final class HubPairingCodeResponse {
  const HubPairingCodeResponse({
    required this.pairingCode,
    this.expiresAt,
    this.label = '',
  });

  factory HubPairingCodeResponse.fromJson(Map<String, Object?> json) =>
      HubPairingCodeResponse(
        pairingCode: _asString(json['pairingCode']),
        expiresAt: _parseDateTime(json['expiresAt']),
        label: _asString(json['label']),
      );

  final String pairingCode;
  final DateTime? expiresAt;
  final String label;
}

/// Remote Git worktree / workspace folder summary advertised by a peer Node.
@immutable
final class HubRemoteWorktree {
  const HubRemoteWorktree({
    required this.path,
    required this.kind,
    required this.displayLabel,
    this.branch,
    this.isDetached = false,
    this.exists = true,
    this.sessionCount = 0,
  });

  factory HubRemoteWorktree.fromJson(Map<String, Object?> json) =>
      HubRemoteWorktree(
        path: _asString(json['path']),
        kind: _asString(json['kind'], fallback: 'main'),
        displayLabel: _asString(json['displayLabel']),
        branch: _asNullableString(json['branch']),
        isDetached: _asBool(json['isDetached']),
        exists: _asBool(json['exists'], fallback: true),
        sessionCount: _asInt(json['sessionCount']),
      );

  final String path;
  final String kind;
  final String displayLabel;
  final String? branch;
  final bool isDetached;
  final bool exists;
  final int sessionCount;
}

/// Remote logical Project summary advertised by a peer Node.
@immutable
final class HubRemoteProject {
  const HubRemoteProject({
    required this.id,
    required this.rootPath,
    required this.displayName,
    this.isGitRepo = false,
    this.pinned = false,
    this.exists = true,
    this.sessionCount = 0,
    this.workspaces = const <HubRemoteWorktree>[],
  });

  factory HubRemoteProject.fromJson(Map<String, Object?> json) =>
      HubRemoteProject(
        id: _asString(json['id']),
        rootPath: _asString(
          json['rootPath'],
          fallback: _asString(json['path']),
        ),
        displayName: _asString(json['displayName']),
        isGitRepo: _asBool(json['isGitRepo']),
        pinned: _asBool(json['pinned']),
        exists: _asBool(json['exists'], fallback: true),
        sessionCount: _asInt(json['sessionCount']),
        workspaces: _asJsonMapList(json['workspaces'])
            .map(HubRemoteWorktree.fromJson)
            .toList(growable: false),
      );

  final String id;
  final String rootPath;
  final String displayName;
  final bool isGitRepo;
  final bool pinned;
  final bool exists;
  final int sessionCount;
  final List<HubRemoteWorktree> workspaces;
}

/// Remote session header advertised by a peer Node.
@immutable
final class HubRemoteSession {
  const HubRemoteSession({
    required this.id,
    required this.nodeId,
    required this.title,
    required this.agentId,
    required this.status,
    this.workspacePath = '',
    this.projectId,
    this.worktreeBranch,
    this.hasWorkspace = false,
    this.pinned = false,
    this.isActive = false,
    this.entryCount = 0,
    this.queuedPromptCount = 0,
    this.hasPendingPermission = false,
    this.hasPendingQuestion = false,
    this.currentModelId,
    this.currentModelLabel,
    this.currentModeId,
    this.currentThoughtLevelLabel,
    this.mainlineEpoch = 0,
    this.activeBranchCount = 0,
    this.updatedAt,
  });

  factory HubRemoteSession.fromJson(
    Map<String, Object?> json, {
    String fallbackNodeId = '',
  }) => HubRemoteSession(
    id: _asString(json['id']),
    nodeId: _asString(json['nodeId'], fallback: fallbackNodeId),
    title: _asString(json['title'], fallback: 'Untitled session'),
    agentId: _asString(json['agentId']),
    status: _asString(json['status'], fallback: 'idle'),
    workspacePath: _asString(json['workspacePath']),
    projectId: _asNullableString(json['projectId']),
    worktreeBranch: _asNullableString(json['worktreeBranch']),
    hasWorkspace: _asBool(json['hasWorkspace']),
    pinned: _asBool(json['pinned']),
    isActive: _asBool(json['isActive']),
    entryCount: _asInt(json['entryCount']),
    queuedPromptCount: _asInt(json['queuedPromptCount']),
    hasPendingPermission: _asBool(json['hasPendingPermission']),
    hasPendingQuestion: _asBool(json['hasPendingQuestion']),
    currentModelId: _asNullableString(json['currentModelId']),
    currentModelLabel: _asNullableString(json['currentModelLabel']),
    currentModeId: _asNullableString(json['currentModeId']),
    currentThoughtLevelLabel: _asNullableString(
      json['currentThoughtLevelLabel'],
    ),
    mainlineEpoch: _asInt(json['mainlineEpoch']),
    activeBranchCount: _asInt(json['activeBranchCount']),
    updatedAt: _parseDateTime(json['updatedAt']),
  );

  final String id;
  final String nodeId;
  final String title;
  final String agentId;
  final String status;
  final String workspacePath;
  final String? projectId;
  final String? worktreeBranch;
  final bool hasWorkspace;
  final bool pinned;
  final bool isActive;
  final int entryCount;
  final int queuedPromptCount;
  final bool hasPendingPermission;
  final bool hasPendingQuestion;
  final String? currentModelId;
  final String? currentModelLabel;
  final String? currentModeId;
  final String? currentThoughtLevelLabel;
  final int mainlineEpoch;
  final int activeBranchCount;
  final DateTime? updatedAt;

  HubRemoteSession copyWith({
    String? title,
    String? workspacePath,
    String? status,
    int? entryCount,
    bool? hasPendingPermission,
    String? currentModelId,
    String? currentModelLabel,
    String? currentModeId,
    String? currentThoughtLevelLabel,
    int? mainlineEpoch,
    int? activeBranchCount,
    DateTime? updatedAt,
  }) => HubRemoteSession(
    id: id,
    nodeId: nodeId,
    title: title ?? this.title,
    agentId: agentId,
    status: status ?? this.status,
    workspacePath: workspacePath ?? this.workspacePath,
    projectId: projectId,
    worktreeBranch: worktreeBranch,
    hasWorkspace: hasWorkspace,
    pinned: pinned,
    isActive: isActive,
    entryCount: entryCount ?? this.entryCount,
    queuedPromptCount: queuedPromptCount,
    hasPendingPermission: hasPendingPermission ?? this.hasPendingPermission,
    hasPendingQuestion: hasPendingQuestion,
    currentModelId: currentModelId ?? this.currentModelId,
    currentModelLabel: currentModelLabel ?? this.currentModelLabel,
    currentModeId: currentModeId ?? this.currentModeId,
    currentThoughtLevelLabel:
        currentThoughtLevelLabel ?? this.currentThoughtLevelLabel,
    mainlineEpoch: mainlineEpoch ?? this.mainlineEpoch,
    activeBranchCount: activeBranchCount ?? this.activeBranchCount,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// Selectable choice within a [HubRemoteConfigOption].
@immutable
final class HubRemoteConfigChoice {
  const HubRemoteConfigChoice({
    required this.value,
    required this.name,
    this.description,
    this.group,
  });

  factory HubRemoteConfigChoice.fromJson(Map<String, Object?> json) =>
      HubRemoteConfigChoice(
        value: _asString(json['value']),
        name: _asString(json['name'], fallback: _asString(json['value'])),
        description: _asNullableString(json['description']),
        group: _asNullableString(json['group']),
      );

  final String value;
  final String name;
  final String? description;
  final String? group;
}

/// Session configuration option (model, thought_level, mode, etc.) streamed in
/// `session.snapshot`.
@immutable
final class HubRemoteConfigOption {
  const HubRemoteConfigOption({
    required this.id,
    required this.name,
    required this.currentValue,
    this.category,
    this.description,
    this.options = const <HubRemoteConfigChoice>[],
  });

  factory HubRemoteConfigOption.fromJson(Map<String, Object?> json) {
    final choices = <HubRemoteConfigChoice>[];
    for (final raw in _asJsonMapList(json['options'])) {
      if (raw['options'] is List) {
        final groupName =
            _asNullableString(raw['name']) ?? _asNullableString(raw['group']);
        for (final nested in _asJsonMapList(raw['options'])) {
          final parsed = HubRemoteConfigChoice.fromJson(nested);
          if (parsed.value.isEmpty) continue;
          choices.add(
            HubRemoteConfigChoice(
              value: parsed.value,
              name: parsed.name,
              description: parsed.description,
              group: parsed.group ?? groupName,
            ),
          );
        }
      } else {
        final parsed = HubRemoteConfigChoice.fromJson(raw);
        if (parsed.value.isNotEmpty) {
          choices.add(parsed);
        }
      }
    }
    return HubRemoteConfigOption(
      id: _asString(json['id']),
      name: _asString(json['name'], fallback: _asString(json['id'])),
      currentValue: _asString(json['currentValue']),
      category: _asNullableString(json['category']),
      description: _asNullableString(json['description']),
      options: List<HubRemoteConfigChoice>.unmodifiable(choices),
    );
  }

  final String id;
  final String name;
  final String currentValue;
  final String? category;
  final String? description;
  final List<HubRemoteConfigChoice> options;

  String get currentLabel {
    for (final choice in options) {
      if (choice.value == currentValue) return choice.name;
    }
    return currentValue;
  }
}

/// Agent capability descriptor advertised by a peer Node in `node.register` /
/// `node.inventory` and `GET /v1/nodes`.
@immutable
final class HubRemoteAgent {
  const HubRemoteAgent({
    required this.id,
    required this.name,
    this.providerKind = 'custom',
    this.isBuiltIn = false,
    this.installed = false,
    this.version,
    this.authStatus = 'unknown',
    this.tierLabel,
    this.configOptions = const <HubRemoteConfigOption>[],
    this.modelConfigOptions = const <String, List<HubRemoteConfigOption>>{},
    this.availableCommands = const <HubRemoteCommandSummary>[],
  });

  factory HubRemoteAgent.fromJson(Map<String, Object?> json) {
    final rawByModel = json['modelConfigOptions'];
    final byModel = <String, List<HubRemoteConfigOption>>{};
    if (rawByModel is Map) {
      for (final entry in rawByModel.entries) {
        final key = entry.key.toString().trim();
        if (key.isEmpty) continue;
        byModel[key] = _asJsonMapList(entry.value)
            .map(HubRemoteConfigOption.fromJson)
            .toList(growable: false);
      }
    }
    return HubRemoteAgent(
      id: _asString(json['id']),
      name: _asString(json['name'], fallback: _asString(json['id'])),
      providerKind: _asString(json['providerKind'], fallback: 'custom'),
      isBuiltIn: _asBool(json['isBuiltIn']),
      installed: _asBool(json['installed']),
      version: _asNullableString(json['version']),
      authStatus: _asString(json['authStatus'], fallback: 'unknown'),
      tierLabel: _asNullableString(json['tierLabel']),
      configOptions: _asJsonMapList(json['configOptions'])
          .map(HubRemoteConfigOption.fromJson)
          .toList(growable: false),
      modelConfigOptions: Map<String, List<HubRemoteConfigOption>>.unmodifiable(
        byModel,
      ),
      availableCommands: _asJsonMapList(json['availableCommands'])
          .map(HubRemoteCommandSummary.fromJson)
          .toList(growable: false),
    );
  }

  final String id;
  final String name;
  final String providerKind;
  final bool isBuiltIn;
  final bool installed;
  final String? version;
  final String authStatus;
  final String? tierLabel;
  final List<HubRemoteConfigOption> configOptions;
  final Map<String, List<HubRemoteConfigOption>> modelConfigOptions;
  final List<HubRemoteCommandSummary> availableCommands;
}

/// Online peer Node advertised by `GET /v1/nodes`, `node.presence`, or `node.inventory`.
@immutable
final class HubNodeInfo {
  const HubNodeInfo({
    required this.nodeId,
    required this.name,
    required this.kind,
    this.deviceId = '',
    this.platform = '',
    this.arch = '',
    this.appVersion = '',
    this.online = true,
    this.status = 'online',
    this.connectedAt,
    this.lastSeenAt,
    this.activeSessionCount = 0,
    this.runningSessionCount = 0,
    this.pendingApprovalCount = 0,
    this.agents = const <HubRemoteAgent>[],
    this.projects = const <HubRemoteProject>[],
    this.sessions = const <HubRemoteSession>[],
  });

  factory HubNodeInfo.fromJson(Map<String, Object?> json) {
    final nodeId = _asString(json['nodeId']);
    final sessions = _asJsonMapList(json['sessions'])
        .map((s) => HubRemoteSession.fromJson(s, fallbackNodeId: nodeId))
        .toList(growable: false);
    final projects = _asJsonMapList(json['projects'])
        .map(HubRemoteProject.fromJson)
        .toList(growable: false);
    final agents = _asJsonMapList(json['agents'])
        .map(HubRemoteAgent.fromJson)
        .where((a) => a.id.isNotEmpty)
        .toList(growable: false);
    return HubNodeInfo(
      nodeId: nodeId,
      deviceId: _asString(json['deviceId']),
      name: _asString(json['name'], fallback: nodeId),
      kind: _asString(json['kind'], fallback: 'desktop'),
      platform: _asString(json['platform']),
      arch: _asString(json['arch']),
      appVersion: _asString(json['appVersion']),
      online: _asBool(json['online'], fallback: true),
      status: _asString(json['status'], fallback: 'online'),
      connectedAt: _parseDateTime(json['connectedAt']),
      lastSeenAt: _parseDateTime(json['lastSeenAt']),
      activeSessionCount: _asInt(
        json['activeSessionCount'],
        fallback: sessions.length,
      ),
      runningSessionCount: _asInt(json['runningSessionCount']),
      pendingApprovalCount: _asInt(json['pendingApprovalCount']),
      agents: agents,
      projects: projects,
      sessions: sessions,
    );
  }

  final String nodeId;
  final String deviceId;
  final String name;
  final String kind;
  final String platform;
  final String arch;
  final String appVersion;
  final bool online;
  final String status;
  final DateTime? connectedAt;
  final DateTime? lastSeenAt;
  final int activeSessionCount;
  final int runningSessionCount;
  final int pendingApprovalCount;
  final List<HubRemoteAgent> agents;
  final List<HubRemoteProject> projects;
  final List<HubRemoteSession> sessions;

  HubNodeInfo copyWith({
    String? name,
    String? platform,
    bool? online,
    String? status,
    DateTime? lastSeenAt,
    int? activeSessionCount,
    int? runningSessionCount,
    int? pendingApprovalCount,
    List<HubRemoteAgent>? agents,
    List<HubRemoteProject>? projects,
    List<HubRemoteSession>? sessions,
  }) => HubNodeInfo(
    nodeId: nodeId,
    deviceId: deviceId,
    name: name ?? this.name,
    kind: kind,
    platform: platform ?? this.platform,
    arch: arch,
    appVersion: appVersion,
    online: online ?? this.online,
    status: status ?? this.status,
    connectedAt: connectedAt,
    lastSeenAt: lastSeenAt ?? this.lastSeenAt,
    activeSessionCount: activeSessionCount ?? this.activeSessionCount,
    runningSessionCount: runningSessionCount ?? this.runningSessionCount,
    pendingApprovalCount: pendingApprovalCount ?? this.pendingApprovalCount,
    agents: agents ?? this.agents,
    projects: projects ?? this.projects,
    sessions: sessions ?? this.sessions,
  );
}

/// Diff entry serialized inside a remote `tool_call` transcript item.
@immutable
final class HubRemoteDiff {
  const HubRemoteDiff({
    required this.path,
    this.oldText,
    required this.newText,
  });

  factory HubRemoteDiff.fromJson(Map<String, Object?> json) => HubRemoteDiff(
    path: _asString(json['path']),
    oldText: _asNullableString(json['oldText']),
    newText: _asString(json['newText']),
  );

  final String path;
  final String? oldText;
  final String newText;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    if (oldText != null) 'oldText': oldText,
    'newText': newText,
  };
}

/// Lightweight skill summary returned by `node.skills.list` (metadata only;
/// skill bodies and assets stay on the remote node).
@immutable
final class HubRemoteSkillSummary {
  const HubRemoteSkillSummary({
    required this.slug,
    required this.name,
    required this.description,
    required this.sourceId,
    this.argumentHint,
    this.requiredMcpHints = const <String>[],
    this.tags = const <String>[],
  });

  factory HubRemoteSkillSummary.fromJson(Map<String, Object?> json) =>
      HubRemoteSkillSummary(
        slug: _asString(json['slug']),
        name: _asString(json['name'], fallback: _asString(json['slug'])),
        description: _asString(json['description']),
        sourceId: _asString(json['source'], fallback: 'polyglot'),
        argumentHint: _asNullableString(json['argumentHint']),
        requiredMcpHints: _asStringList(json['requiredMcpHints']),
        tags: _asStringList(json['tags']),
      );

  final String slug;
  final String name;
  final String description;
  final String sourceId;
  final String? argumentHint;
  final List<String> requiredMcpHints;
  final List<String> tags;

  Map<String, Object?> toJson() => <String, Object?>{
    'slug': slug,
    'name': name,
    'description': description,
    'source': sourceId,
    if (argumentHint != null && argumentHint!.isNotEmpty)
      'argumentHint': argumentHint,
    if (requiredMcpHints.isNotEmpty) 'requiredMcpHints': requiredMcpHints,
    if (tags.isNotEmpty) 'tags': tags,
  };
}

/// Lightweight slash-command descriptor returned by `node.skills.list`.
@immutable
final class HubRemoteCommandSummary {
  const HubRemoteCommandSummary({
    required this.name,
    required this.description,
    this.inputHint,
  });

  factory HubRemoteCommandSummary.fromJson(Map<String, Object?> json) =>
      HubRemoteCommandSummary(
        name: _asString(json['name']),
        description: _asString(json['description']),
        inputHint: _asNullableString(json['inputHint']),
      );

  final String name;
  final String description;
  final String? inputHint;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'description': description,
    if (inputHint != null && inputHint!.isNotEmpty) 'inputHint': inputHint,
  };
}

/// File payload returned by `node.file.read` for remote Preview Plugin Hub
/// rendering (Markdown, Code & Diff, Images, SVG, etc.).
@immutable
final class HubRemoteFileReadResult {
  const HubRemoteFileReadResult({
    required this.path,
    required this.resolvedPath,
    required this.exists,
    required this.isBinary,
    required this.mimeType,
    this.byteSize,
    this.truncated = false,
    this.text,
    this.base64Bytes,
    this.diffBaselineText,
    this.modifiedAtMs,
    this.error,
  });

  factory HubRemoteFileReadResult.fromJson(Map<String, Object?> json) =>
      HubRemoteFileReadResult(
        path: _asString(json['path']),
        resolvedPath: _asString(
          json['resolvedPath'],
          fallback: _asString(json['path']),
        ),
        exists: _asBool(json['exists'], fallback: true),
        isBinary: _asBool(json['isBinary']),
        mimeType: _asString(json['mimeType'], fallback: 'text/plain'),
        byteSize: json['byteSize'] is num
            ? (json['byteSize']! as num).toInt()
            : null,
        truncated: _asBool(json['truncated']),
        text: json['text'] is String ? json['text']! as String : null,
        base64Bytes: json['base64Bytes'] is String
            ? json['base64Bytes']! as String
            : null,
        diffBaselineText: json['diffBaselineText'] is String
            ? json['diffBaselineText']! as String
            : null,
        modifiedAtMs: json['modifiedAtMs'] is num
            ? (json['modifiedAtMs']! as num).toInt()
            : null,
        error: _asNullableString(json['error']),
      );

  final String path;
  final String resolvedPath;
  final bool exists;
  final bool isBinary;
  final String mimeType;
  final int? byteSize;
  final bool truncated;
  final String? text;
  final String? base64Bytes;
  final String? diffBaselineText;
  final int? modifiedAtMs;
  final String? error;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'resolvedPath': resolvedPath,
    'exists': exists,
    'isBinary': isBinary,
    'mimeType': mimeType,
    if (byteSize != null) 'byteSize': byteSize,
    if (truncated) 'truncated': true,
    if (text != null) 'text': text,
    if (base64Bytes != null) 'base64Bytes': base64Bytes,
    if (diffBaselineText != null) 'diffBaselineText': diffBaselineText,
    if (modifiedAtMs != null) 'modifiedAtMs': modifiedAtMs,
    if (error != null && error!.isNotEmpty) 'error': error,
  };
}

/// Normalized transcript entry transferred over `session.snapshot` / `session.delta`.
@immutable
final class HubRemoteTranscriptEntry {
  const HubRemoteTranscriptEntry({
    required this.id,
    required this.type,
    required this.timestamp,
    this.text = '',
    this.isStreaming = false,
    this.agentId,
    this.modelLabel,
    this.title,
    this.status,
    this.kind,
    this.command,
    this.output,
    this.toolCallId,
    this.diffFiles = const <String>[],
    this.diffs = const <HubRemoteDiff>[],
    this.senderDeviceName,
    this.workingDirectory,
    this.stdout = '',
    this.stderr = '',
    this.exitCode,
    this.isRunning = false,
    this.sharedWithAgent = true,
    this.contextDelivered = false,
    this.durationMs,
    this.branchId,
    this.detached = false,
    this.summaryOfBranchId,
    this.mergeGroupId,
    this.landedBy,
    this.landedTrace = const <HubRemoteTranscriptEntry>[],
  });

  factory HubRemoteTranscriptEntry.fromJson(Map<String, Object?> json) =>
      HubRemoteTranscriptEntry(
        id: _asString(json['id']),
        type: _asString(json['type']),
        timestamp: _parseDateTime(json['timestamp']) ?? DateTime.now().toUtc(),
        text: _asString(json['text']),
        isStreaming: _asBool(json['isStreaming']),
        agentId: _asNullableString(json['agentId']),
        modelLabel: _asNullableString(json['modelLabel']),
        title: _asNullableString(json['title']),
        status: _asNullableString(json['status']),
        kind: _asNullableString(json['kind']),
        command: _asNullableString(json['command']),
        output: _asNullableString(json['output']),
        toolCallId: _asNullableString(json['toolCallId']),
        diffFiles: _asStringList(json['diffFiles']),
        diffs: _asJsonMapList(json['diffs'])
            .map(HubRemoteDiff.fromJson)
            .toList(growable: false),
        senderDeviceName: _asNullableString(json['senderDeviceName']),
        workingDirectory: _asNullableString(json['workingDirectory']),
        stdout: _asString(json['stdout']),
        stderr: _asString(json['stderr']),
        exitCode: json['exitCode'] is num
            ? (json['exitCode']! as num).toInt()
            : null,
        isRunning: _asBool(json['isRunning']),
        sharedWithAgent: _asBool(json['sharedWithAgent'], fallback: true),
        contextDelivered: _asBool(json['contextDelivered']),
        durationMs: json['durationMs'] is num
            ? (json['durationMs']! as num).toInt()
            : null,
        branchId: _asNullableString(json['branchId']),
        detached: _asBool(json['detached']),
        summaryOfBranchId: _asNullableString(json['summaryOfBranchId']),
        mergeGroupId: _asNullableString(json['mergeGroupId']),
        landedBy: _asNullableString(json['landedBy']),
        landedTrace: _asJsonMapList(json['landedTrace'])
            .map(HubRemoteTranscriptEntry.fromJson)
            .toList(growable: false),
      );

  final String id;
  final String type;
  final DateTime timestamp;
  final String text;
  final bool isStreaming;
  final String? agentId;
  final String? modelLabel;
  final String? title;
  final String? status;
  final String? kind;
  final String? command;
  final String? output;
  final String? toolCallId;
  final List<String> diffFiles;
  final List<HubRemoteDiff> diffs;
  final String? senderDeviceName;
  final String? workingDirectory;
  final String stdout;
  final String stderr;
  final int? exitCode;
  final bool isRunning;
  final bool sharedWithAgent;
  final bool contextDelivered;
  final int? durationMs;
  final String? branchId;
  final bool detached;
  final String? summaryOfBranchId;
  final String? mergeGroupId;
  final String? landedBy;
  final List<HubRemoteTranscriptEntry> landedTrace;

  HubRemoteTranscriptEntry copyWith({
    String? text,
    bool? isStreaming,
    String? title,
    String? status,
    String? output,
    bool? detached,
    String? mergeGroupId,
    List<HubRemoteTranscriptEntry>? landedTrace,
  }) => HubRemoteTranscriptEntry(
    id: id,
    type: type,
    timestamp: timestamp,
    text: text ?? this.text,
    isStreaming: isStreaming ?? this.isStreaming,
    agentId: agentId,
    modelLabel: modelLabel,
    title: title ?? this.title,
    status: status ?? this.status,
    kind: kind,
    command: command,
    output: output ?? this.output,
    toolCallId: toolCallId,
    diffFiles: diffFiles,
    diffs: diffs,
    senderDeviceName: senderDeviceName,
    workingDirectory: workingDirectory,
    stdout: stdout,
    stderr: stderr,
    exitCode: exitCode,
    isRunning: isRunning,
    sharedWithAgent: sharedWithAgent,
    contextDelivered: contextDelivered,
    durationMs: durationMs,
    branchId: branchId,
    detached: detached ?? this.detached,
    summaryOfBranchId: summaryOfBranchId,
    mergeGroupId: mergeGroupId ?? this.mergeGroupId,
    landedBy: landedBy,
    landedTrace: landedTrace ?? this.landedTrace,
  );
}

/// Permission option carried inside [HubRemotePendingPermission].
@immutable
final class HubRemotePermissionOption {
  const HubRemotePermissionOption({
    required this.optionId,
    required this.name,
    required this.kind,
  });

  factory HubRemotePermissionOption.fromJson(Map<String, Object?> json) =>
      HubRemotePermissionOption(
        optionId: _asString(json['optionId']),
        name: _asString(json['name']),
        kind: _asString(json['kind']),
      );

  final String optionId;
  final String name;
  final String kind;

  Map<String, Object?> toJson() => <String, Object?>{
    'optionId': optionId,
    'name': name,
    'kind': kind,
  };
}

/// Permission details attached to an `approval.requested` event.
@immutable
final class HubRemotePendingPermission {
  const HubRemotePendingPermission({
    this.toolCallId,
    this.toolName,
    this.title,
    this.kind,
    this.commandPreview,
    this.toolCall = const <String, Object?>{},
    this.options = const <HubRemotePermissionOption>[],
  });

  factory HubRemotePendingPermission.fromJson(Map<String, Object?> json) =>
      HubRemotePendingPermission(
        toolCallId: _asNullableString(json['toolCallId']),
        toolName: _asNullableString(json['toolName']),
        title: _asNullableString(json['title']),
        kind: _asNullableString(json['kind']),
        commandPreview: _asNullableString(json['commandPreview']),
        toolCall: _asJsonMap(json['toolCall']),
        options: _asJsonMapList(json['options'])
            .map(HubRemotePermissionOption.fromJson)
            .toList(growable: false),
      );

  final String? toolCallId;
  final String? toolName;
  final String? title;
  final String? kind;
  final String? commandPreview;
  final Map<String, Object?> toolCall;
  final List<HubRemotePermissionOption> options;

  Map<String, Object?> toJson() => <String, Object?>{
    if (toolCallId != null) 'toolCallId': toolCallId,
    if (toolName != null) 'toolName': toolName,
    if (title != null) 'title': title,
    if (kind != null) 'kind': kind,
    if (commandPreview != null) 'commandPreview': commandPreview,
    'toolCall': toolCall,
    'options': options.map((o) => o.toJson()).toList(growable: false),
  };
}

/// Incoming or outgoing `approval.requested` event payload.
@immutable
final class HubRemoteApprovalRequest {
  const HubRemoteApprovalRequest({
    required this.approvalId,
    required this.nodeId,
    required this.sessionId,
    required this.kind,
    required this.receivedAt,
    this.branchId,
    this.permission,
    this.question,
  });

  factory HubRemoteApprovalRequest.fromJson(
    Map<String, Object?> json, {
    String fallbackNodeId = '',
  }) => HubRemoteApprovalRequest(
    approvalId: _asString(json['approvalId']),
    nodeId: _asString(json['nodeId'], fallback: fallbackNodeId),
    sessionId: _asString(json['sessionId']),
    kind: _asString(json['kind'], fallback: 'permission'),
    receivedAt: _parseDateTime(json['receivedAt']) ?? DateTime.now().toUtc(),
    branchId: _asNullableString(json['branchId']),
    permission: json['permission'] is Map
        ? HubRemotePendingPermission.fromJson(_asJsonMap(json['permission']))
        : null,
    question: json['question'] is Map ? _asJsonMap(json['question']) : null,
  );

  final String approvalId;
  final String nodeId;
  final String sessionId;
  final String kind;
  final DateTime receivedAt;
  final String? branchId;
  final HubRemotePendingPermission? permission;
  final Map<String, Object?>? question;

  Map<String, Object?> toJson() => <String, Object?>{
    'approvalId': approvalId,
    'nodeId': nodeId,
    'sessionId': sessionId,
    'kind': kind,
    'receivedAt': receivedAt.toUtc().toIso8601String(),
    if (branchId != null && branchId!.isNotEmpty) 'branchId': branchId,
    if (permission != null) 'permission': permission!.toJson(),
    if (question != null) 'question': question,
  };
}

/// Decision outcome for `approval.decide` and `approval.resolved`.
@immutable
final class HubApprovalOutcome {
  const HubApprovalOutcome({
    required this.kind,
    this.optionId,
    this.decision,
    this.content,
  });

  factory HubApprovalOutcome.permissionSelected(String optionId) =>
      HubApprovalOutcome(kind: 'permission_selected', optionId: optionId);

  factory HubApprovalOutcome.permissionCancelled() =>
      const HubApprovalOutcome(kind: 'permission_cancelled');

  factory HubApprovalOutcome.elicitationAccept([
    Map<String, Object?>? content,
  ]) => HubApprovalOutcome(kind: 'elicitation_accept', content: content);

  factory HubApprovalOutcome.elicitationDecline() =>
      const HubApprovalOutcome(kind: 'elicitation_decline');

  factory HubApprovalOutcome.elicitationCancel() =>
      const HubApprovalOutcome(kind: 'elicitation_cancel');

  factory HubApprovalOutcome.fromJson(Map<String, Object?> json) =>
      HubApprovalOutcome(
        kind: _asString(json['kind']),
        optionId: _asNullableString(json['optionId']),
        decision: _asNullableString(json['decision']),
        content: json['content'] is Map ? _asJsonMap(json['content']) : null,
      );

  final String kind;
  final String? optionId;
  final String? decision;
  final Map<String, Object?>? content;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind,
    if (optionId != null && optionId!.isNotEmpty) 'optionId': optionId,
    if (decision != null && decision!.isNotEmpty) 'decision': decision,
    if (content != null) 'content': content,
  };
}

/// Active WebSocket connection to a `polyglot-server` Hub.
final class HubWebSocketConnection {
  HubWebSocketConnection._(this._socket) {
    _socketSub = _socket.listen(
      (raw) {
        if (raw is! String) return;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            _incomingController.add(HubEnvelope.fromJson(_asJsonMap(decoded)));
          }
        } catch (err) {
          _incomingController.addError(err);
        }
      },
      onError: (Object err, StackTrace st) {
        if (!_incomingController.isClosed) {
          _incomingController.addError(err, st);
        }
      },
      onDone: () {
        _closed = true;
        if (!_doneCompleter.isCompleted) {
          _doneCompleter.complete();
        }
        unawaited(_incomingController.close());
      },
    );
  }

  final WebSocket _socket;
  final StreamController<HubEnvelope> _incomingController =
      StreamController<HubEnvelope>.broadcast();
  final Completer<void> _doneCompleter = Completer<void>();
  StreamSubscription<dynamic>? _socketSub;
  bool _closed = false;

  /// Stream of decoded incoming [HubEnvelope] frames.
  Stream<HubEnvelope> get incoming => _incomingController.stream;

  /// Completes when the underlying WebSocket closes.
  Future<void> get done => _doneCompleter.future;

  bool get isClosed => _closed || _socket.readyState != WebSocket.open;

  void send(HubEnvelope envelope) {
    if (isClosed) {
      throw const HubRelayException('WebSocket connection is closed.');
    }
    _socket.add(jsonEncode(envelope.toJson()));
  }

  Future<void> close([
    int code = WebSocketStatus.normalClosure,
    String? reason,
  ]) async {
    _closed = true;
    try {
      await _socket.close(code, reason);
    } catch (_) {
      // Ignore close races on already-closed sockets.
    }
    await _socketSub?.cancel();
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }
}

/// Generates a unique `xfer_...` transfer identifier for resumable uploads.
String generateHubTransferId() {
  final micros = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
  final hash = Object().hashCode.toRadixString(16);
  final raw = '$micros$hash';
  final suffix = raw.length > 16 ? raw.substring(raw.length - 16) : raw;
  return 'xfer_$suffix';
}

/// Callback that uploads local file/image bytes to the active remote Relay node.
typedef RemoteFileUploader = Future<HubFileTransferResultFile> Function({
  required String filename,
  required List<int> bytes,
  String? mimeType,
  String? transferId,
  void Function(int percent)? onProgress,
  HubRelayCancellationToken? cancelToken,
});

/// Best-effort abort callback invoked when an in-flight remote upload is removed
/// or cancelled by the user.
typedef RemoteFileTransferAborter = Future<void> Function(
  String transferId, {
  String? reason,
});

/// Cooperative cancellation token for in-flight remote file transfers.
final class HubRelayCancellationToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final copy = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final fn in copy) {
      try {
        fn();
      } catch (_) {}
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }
}

/// Thrown when an in-flight remote file transfer is cancelled by the user.
final class HubRelayCancelledException implements Exception {
  const HubRelayCancelledException([this.message = 'Upload cancelled']);
  final String message;

  @override
  String toString() => 'HubRelayCancelledException: $message';
}

/// Metadata for a file staged on a remote node via `node.file.transfer.commit`.
final class HubFileTransferResultFile {
  const HubFileTransferResultFile({
    required this.resolvedPath,
    required this.displayName,
    required this.byteSize,
    required this.isImage,
    this.mimeType,
    this.sha256,
  });

  factory HubFileTransferResultFile.fromJson(Map<String, Object?> json) =>
      HubFileTransferResultFile(
        resolvedPath: _asString(json['resolvedPath']),
        displayName: _asString(json['displayName']),
        byteSize: _asInt(json['byteSize']),
        isImage: json['isImage'] == true,
        mimeType: _asNullableString(json['mimeType']),
        sha256: _asNullableString(json['sha256']),
      );

  final String resolvedPath;
  final String displayName;
  final int byteSize;
  final bool isImage;
  final String? mimeType;
  final String? sha256;
}

/// Response returned by `node.file.transfer.init`.
final class HubFileTransferInitResult {
  const HubFileTransferInitResult({
    required this.transferId,
    required this.chunkSize,
    required this.maxBytes,
    required this.resumeOffset,
    this.alreadyCommitted = false,
    this.file,
  });

  factory HubFileTransferInitResult.fromJson(Map<String, Object?> json) {
    final rawFile = json['file'];
    return HubFileTransferInitResult(
      transferId: _asString(json['transferId']),
      chunkSize: _asInt(json['chunkSize'], fallback: 512 * 1024),
      maxBytes: _asInt(json['maxBytes'], fallback: 50 * 1024 * 1024),
      resumeOffset: _asInt(json['resumeOffset']),
      alreadyCommitted: json['alreadyCommitted'] == true,
      file: rawFile is Map<Object?, Object?>
          ? HubFileTransferResultFile.fromJson(_asJsonMap(rawFile))
          : null,
    );
  }

  final String transferId;
  final int chunkSize;
  final int maxBytes;
  final int resumeOffset;
  final bool alreadyCommitted;
  final HubFileTransferResultFile? file;
}

/// Response returned by `PUT /v1/nodes/{nodeId}/transfers/{transferId}/chunks`.
final class HubFileTransferChunkResult {
  const HubFileTransferChunkResult({
    required this.transferId,
    required this.receivedOffset,
  });

  factory HubFileTransferChunkResult.fromJson(Map<String, Object?> json) =>
      HubFileTransferChunkResult(
        transferId: _asString(json['transferId']),
        receivedOffset: _asInt(json['receivedOffset']),
      );

  final String transferId;
  final int receivedOffset;
}

/// Pure `dart:io` HTTP + WebSocket client for `polyglot-server` (Hub Protocol v1).
final class HubRelayClient {
  const HubRelayClient({
    this.requestTimeout = const Duration(seconds: 12),
    this.pingInterval = const Duration(seconds: 25),
  });

  final Duration requestTimeout;
  final Duration? pingInterval;

  HttpClient _createHttpClient(Uri uri) =>
      PolyglotHttpClient.create(connectionTimeout: requestTimeout);

  Future<HubHealthInfo> checkHealth(Uri baseUri) async {
    final uri = resolveHubEndpoint(baseUri, '/v1/health');
    final json = await _requestJson('GET', uri);
    return HubHealthInfo.fromJson(json);
  }

  Future<HubPairResponse> pair(
    Uri baseUri, {
    required String pairingCode,
    required String deviceName,
    String role = 'dual',
  }) async {
    final uri = resolveHubEndpoint(baseUri, '/v1/pair');
    final json = await _requestJson(
      'POST',
      uri,
      body: <String, Object?>{
        'pairingCode': pairingCode.trim(),
        'deviceName': deviceName.trim(),
        'role': role,
      },
    );
    return HubPairResponse.fromJson(json);
  }

  Future<List<HubNodeInfo>> listNodes(
    Uri baseUri, {
    required String token,
  }) async {
    final uri = resolveHubEndpoint(baseUri, '/v1/nodes');
    final json = await _requestJson('GET', uri, bearerToken: token);
    return _asJsonMapList(json['nodes'])
        .map(HubNodeInfo.fromJson)
        .toList(growable: false);
  }

  /// Mints a new single-use pairing code for another device via
  /// `POST /v1/pairing-codes` using an existing paired device's bearer token.
  Future<HubPairingCodeResponse> mintPairingCode(
    Uri baseUri, {
    required String token,
    int ttlSeconds = 600,
    String? label,
  }) async {
    final uri = resolveHubEndpoint(baseUri, '/v1/pairing-codes');
    final json = await _requestJson(
      'POST',
      uri,
      bearerToken: token,
      body: <String, Object?>{
        'ttlSeconds': ttlSeconds,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
      },
    );
    return HubPairingCodeResponse.fromJson(json);
  }

  Future<HubWebSocketConnection> connectWebSocket(
    Uri baseUri, {
    required String token,
    Duration? pingInterval,
  }) async {
    final wsUri = resolveHubEndpoint(baseUri, '/v1/ws', ws: true);
    final httpClient = _createHttpClient(wsUri);
    try {
      final socket = await WebSocket.connect(
        wsUri.toString(),
        headers: <String, Object>{
          HttpHeaders.authorizationHeader: 'Bearer $token',
        },
        customClient: httpClient,
      ).timeout(requestTimeout);
      final effectivePing = pingInterval ?? this.pingInterval;
      if (effectivePing != null && effectivePing > Duration.zero) {
        socket.pingInterval = effectivePing;
      }
      return HubWebSocketConnection._(socket);
    } on TimeoutException {
      httpClient.close(force: true);
      throw HubRelayException('Timed out connecting to $wsUri');
    } on SocketException catch (err) {
      httpClient.close(force: true);
      throw HubRelayException('Cannot reach $wsUri: ${err.message}');
    } on WebSocketException catch (err) {
      httpClient.close(force: true);
      throw HubRelayException('WebSocket handshake failed: ${err.message}');
    }
  }

  /// Uploads a single raw binary chunk for `node.file.transfer.*` via
  /// `PUT /v1/nodes/{nodeId}/transfers/{transferId}/chunks`.
  Future<HubFileTransferChunkResult> uploadFileTransferChunk({
    required Uri baseUri,
    required String token,
    required String nodeId,
    required String transferId,
    required int offset,
    required List<int> chunkBytes,
    bool isLast = false,
    HubRelayCancellationToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }
    final query = <String, String>{
      'offset': '$offset',
      if (isLast) 'isLast': 'true',
    };
    final uri = baseUri.replace(
      path:
          '${baseUri.path.endsWith('/') ? baseUri.path.substring(0, baseUri.path.length - 1) : baseUri.path}'
          '/v1/nodes/${Uri.encodeComponent(nodeId)}'
          '/transfers/${Uri.encodeComponent(transferId)}/chunks',
      queryParameters: query,
    );
    final client = _createHttpClient(uri);
    cancelToken?.addListener(() {
      try {
        client.close(force: true);
      } catch (_) {}
    });
    try {
      final req = await client.openUrl('PUT', uri).timeout(requestTimeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      if (token.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      req.contentLength = chunkBytes.length;
      req.add(chunkBytes);
      final resp = await req.close().timeout(requestTimeout);
      final rawBody = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(requestTimeout);
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      Map<String, Object?> decoded = const <String, Object?>{};
      if (rawBody.trim().isNotEmpty) {
        decoded = _asJsonMap(jsonDecode(rawBody));
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final message = _asString(
          decoded['error'],
          fallback: 'HTTP ${resp.statusCode} uploading chunk to ${uri.path}',
        );
        throw HubRelayException(message, statusCode: resp.statusCode);
      }
      return HubFileTransferChunkResult.fromJson(decoded);
    } on HubRelayCancelledException {
      rethrow;
    } on TimeoutException {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      throw HubRelayException(
        'Uploading chunk to ${uri.path} timed out.',
        statusCode: 408,
      );
    } on SocketException catch (err) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      throw HubRelayException(
        'Cannot reach ${uri.authority}: ${err.message}',
        statusCode: 503,
      );
    } catch (_) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, Object?>> _requestJson(
    String method,
    Uri uri, {
    String? bearerToken,
    Map<String, Object?>? body,
  }) async {
    final client = _createHttpClient(uri);
    try {
      final req = await client.openUrl(method, uri).timeout(requestTimeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (bearerToken != null && bearerToken.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
      }
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final resp = await req.close().timeout(requestTimeout);
      final rawBody = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(requestTimeout);
      Map<String, Object?> decoded = const <String, Object?>{};
      if (rawBody.trim().isNotEmpty) {
        final parsed = jsonDecode(rawBody);
        decoded = _asJsonMap(parsed);
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final message = _asString(
          decoded['error'],
          fallback: 'HTTP ${resp.statusCode} from ${uri.path}',
        );
        throw HubRelayException(message, statusCode: resp.statusCode);
      }
      return decoded;
    } on TimeoutException {
      throw HubRelayException('Request to ${uri.path} timed out.');
    } on SocketException catch (err) {
      throw HubRelayException('Cannot reach ${uri.authority}: ${err.message}');
    } finally {
      client.close(force: true);
    }
  }
}
