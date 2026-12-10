import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Compact summary of a recent session displayed in the floating Quick-Prompt
/// target selector dropdown.
@immutable
final class QuickPromptSessionItem {
  const QuickPromptSessionItem({
    required this.id,
    required this.title,
    required this.agentId,
    this.workspacePath = '',
    this.isBusy = false,
  });

  factory QuickPromptSessionItem.fromJson(Map<Object?, Object?> json) =>
      QuickPromptSessionItem(
        id: (json['id'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        agentId: (json['agentId'] as String?) ?? 'antigravity',
        workspacePath: (json['workspacePath'] as String?) ?? '',
        isBusy: json['isBusy'] == true,
      );

  final String id;
  final String title;
  final String agentId;
  final String workspacePath;
  final bool isBusy;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'agentId': agentId,
    'workspacePath': workspacePath,
    'isBusy': isBusy,
  };
}

/// Compact summary of an available ACP agent displayed in Quick-Prompt.
@immutable
final class QuickPromptAgentItem {
  const QuickPromptAgentItem({required this.id, required this.name});

  factory QuickPromptAgentItem.fromJson(Map<Object?, Object?> json) =>
      QuickPromptAgentItem(
        id: (json['id'] as String?) ?? 'antigravity',
        name: (json['name'] as String?) ?? 'Agent',
      );

  final String id;
  final String name;

  Map<String, Object?> toJson() => <String, Object?>{'id': id, 'name': name};
}

/// Wire DTO for an attachment submitted from the floating Quick-Prompt isolate
/// back to the main Polyglot isolate.
@immutable
final class QuickPromptAttachmentDto {
  const QuickPromptAttachmentDto({
    required this.id,
    required this.kind,
    required this.displayName,
    this.path,
    this.relativePath,
    this.mimeType,
    this.bytesBase64,
    this.byteSize,
  });

  factory QuickPromptAttachmentDto.fromJson(Map<Object?, Object?> json) =>
      QuickPromptAttachmentDto(
        id: (json['id'] as String?) ?? '',
        kind: (json['kind'] as String?) ?? 'file',
        displayName: (json['displayName'] as String?) ?? 'attachment',
        path: json['path'] as String?,
        relativePath: json['relativePath'] as String?,
        mimeType: json['mimeType'] as String?,
        bytesBase64: json['bytesBase64'] as String?,
        byteSize: json['byteSize'] is int ? json['byteSize']! as int : null,
      );

  final String id;
  final String kind; // 'file' | 'folder' | 'image'
  final String displayName;
  final String? path;
  final String? relativePath;
  final String? mimeType;
  final String? bytesBase64;
  final int? byteSize;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind,
    'displayName': displayName,
    'path': ?path,
    'relativePath': ?relativePath,
    'mimeType': ?mimeType,
    'bytesBase64': ?bytesBase64,
    'byteSize': ?byteSize,
  };
}

/// Request sent from the floating Quick-Prompt isolate when the user presses
/// Enter to submit a prompt.
@immutable
final class QuickPromptSubmitRequest {
  const QuickPromptSubmitRequest({
    required this.text,
    required this.agentId,
    this.targetSessionId,
    this.attachments = const <QuickPromptAttachmentDto>[],
  });

  factory QuickPromptSubmitRequest.fromJson(Map<Object?, Object?> json) {
    final rawAttachments = json['attachments'];
    final attachments = <QuickPromptAttachmentDto>[];
    if (rawAttachments is List<Object?>) {
      for (final item in rawAttachments) {
        if (item is Map<Object?, Object?>) {
          attachments.add(QuickPromptAttachmentDto.fromJson(item));
        }
      }
    }
    final rawTarget = json['targetSessionId'] as String?;
    return QuickPromptSubmitRequest(
      text: (json['text'] as String?) ?? '',
      agentId: (json['agentId'] as String?) ?? 'antigravity',
      targetSessionId: (rawTarget != null && rawTarget.isNotEmpty)
          ? rawTarget
          : null,
      attachments: List<QuickPromptAttachmentDto>.unmodifiable(attachments),
    );
  }

  final String text;
  final String agentId;
  final String? targetSessionId;
  final List<QuickPromptAttachmentDto> attachments;

  Map<String, Object?> toJson() => <String, Object?>{
    'text': text,
    'agentId': agentId,
    'targetSessionId': targetSessionId,
    'attachments': attachments.map((a) => a.toJson()).toList(growable: false),
  };
}

/// Snapshot of an active `session/request_permission` prompt rendered inline
/// inside the floating Quick-Prompt window so users can Approve / Always Allow
/// / Deny in one click without switching away from their current app.
@immutable
final class QuickPromptPermissionDto {
  const QuickPromptPermissionDto({
    required this.sessionId,
    required this.toolTitle,
    this.commandPreview,
    this.allowOptionId,
    this.allowLabel,
    this.allowAlwaysOptionId,
    this.allowAlwaysLabel,
    this.rejectOptionId,
    this.rejectLabel,
  });

  factory QuickPromptPermissionDto.fromJson(Map<Object?, Object?> json) =>
      QuickPromptPermissionDto(
        sessionId: (json['sessionId'] as String?)?.trim() ?? '',
        toolTitle: (json['toolTitle'] as String?)?.trim() ?? '',
        commandPreview: (json['commandPreview'] as String?)?.trim(),
        allowOptionId: (json['allowOptionId'] as String?)?.trim(),
        allowLabel: (json['allowLabel'] as String?)?.trim(),
        allowAlwaysOptionId: (json['allowAlwaysOptionId'] as String?)?.trim(),
        allowAlwaysLabel: (json['allowAlwaysLabel'] as String?)?.trim(),
        rejectOptionId: (json['rejectOptionId'] as String?)?.trim(),
        rejectLabel: (json['rejectLabel'] as String?)?.trim(),
      );

  final String sessionId;
  final String toolTitle;
  final String? commandPreview;
  final String? allowOptionId;
  final String? allowLabel;
  final String? allowAlwaysOptionId;
  final String? allowAlwaysLabel;
  final String? rejectOptionId;
  final String? rejectLabel;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'toolTitle': toolTitle,
    if (commandPreview != null && commandPreview!.isNotEmpty)
      'commandPreview': commandPreview,
    if (allowOptionId != null && allowOptionId!.isNotEmpty)
      'allowOptionId': allowOptionId,
    if (allowLabel != null && allowLabel!.isNotEmpty) 'allowLabel': allowLabel,
    if (allowAlwaysOptionId != null && allowAlwaysOptionId!.isNotEmpty)
      'allowAlwaysOptionId': allowAlwaysOptionId,
    if (allowAlwaysLabel != null && allowAlwaysLabel!.isNotEmpty)
      'allowAlwaysLabel': allowAlwaysLabel,
    if (rejectOptionId != null && rejectOptionId!.isNotEmpty)
      'rejectOptionId': rejectOptionId,
    if (rejectLabel != null && rejectLabel!.isNotEmpty)
      'rejectLabel': rejectLabel,
  };
}

/// One-click permission response sent from the floating Quick-Prompt back to
/// the main Polyglot process.
@immutable
final class QuickPromptPermissionDecision {
  const QuickPromptPermissionDecision({
    required this.sessionId,
    required this.decision,
    this.optionId,
  });

  factory QuickPromptPermissionDecision.fromJson(Map<Object?, Object?> json) =>
      QuickPromptPermissionDecision(
        sessionId: (json['sessionId'] as String?)?.trim() ?? '',
        decision: (json['decision'] as String?)?.trim().toLowerCase() ?? 'reject',
        optionId: (json['optionId'] as String?)?.trim(),
      );

  final String sessionId;
  final String decision;
  final String? optionId;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'decision': decision,
    if (optionId != null && optionId!.isNotEmpty) 'optionId': optionId,
  };
}

/// Compact live activity row (thinking or tool call) from the currently
/// running turn, displayed inside Quick-Prompt so users see real-time progress
/// instead of only the previous turn's completed answer.
@immutable
final class QuickPromptActivityStep {
  const QuickPromptActivityStep({
    required this.kind,
    required this.title,
    this.status = 'running',
  });

  factory QuickPromptActivityStep.fromJson(Map<Object?, Object?> json) =>
      QuickPromptActivityStep(
        kind: (json['kind'] as String?)?.trim() ?? 'tool',
        title: (json['title'] as String?)?.trim() ?? '',
        status: (json['status'] as String?)?.trim() ?? 'running',
      );

  /// `'thought'` or `'tool'`.
  final String kind;
  final String title;

  /// `'running'`, `'completed'`, or `'failed'`.
  final String status;

  bool get isRunning => status == 'running';
  bool get isFailed => status == 'failed';

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind,
    'title': title,
    'status': status,
  };
}

/// Complete immutable snapshot pushed from the main Polyglot isolate to the
/// lightweight floating Quick-Prompt window isolate.
@immutable
final class QuickPromptStatePayload {
  static const double defaultWidth = 640.0;
  static const double compactHeight = 168.0;
  static const double compactWithAttachmentsHeight = 216.0;
  static const double expandedHeight = 470.0;

  const QuickPromptStatePayload({
    this.isDark = true,
    this.accentId = 'supernova',
    this.localeCode = 'en',
    this.fileIconThemeId = 'catppuccin',
    this.glowEnabled = true,
    this.targetSessionId,
    this.selectedAgentId = 'antigravity',
    this.sessions = const <QuickPromptSessionItem>[],
    this.agents = const <QuickPromptAgentItem>[],
    this.latestAssistantMarkdown,
    this.isBusy = false,
    this.liveState,
    this.liveStatus,
    this.liveSteps = const <QuickPromptActivityStep>[],
    this.hasPendingPermission = false,
    this.hasPendingQuestion = false,
    this.pendingPermission,
    this.errorMessage,
  });

  factory QuickPromptStatePayload.fromJson(Map<Object?, Object?> json) {
    final rawSessions = json['sessions'];
    final sessions = <QuickPromptSessionItem>[];
    if (rawSessions is List<Object?>) {
      for (final item in rawSessions) {
        if (item is Map<Object?, Object?>) {
          sessions.add(QuickPromptSessionItem.fromJson(item));
        }
      }
    }
    final rawAgents = json['agents'];
    final agents = <QuickPromptAgentItem>[];
    if (rawAgents is List<Object?>) {
      for (final item in rawAgents) {
        if (item is Map<Object?, Object?>) {
          agents.add(QuickPromptAgentItem.fromJson(item));
        }
      }
    }
    final rawSteps = json['liveSteps'];
    final liveSteps = <QuickPromptActivityStep>[];
    if (rawSteps is List<Object?>) {
      for (final item in rawSteps) {
        if (item is Map<Object?, Object?>) {
          liveSteps.add(QuickPromptActivityStep.fromJson(item));
        }
      }
    }
    final rawTarget = json['targetSessionId'] as String?;
    return QuickPromptStatePayload(
      isDark: json['isDark'] is bool ? json['isDark']! as bool : true,
      accentId: (json['accentId'] as String?) ?? 'supernova',
      localeCode: (json['localeCode'] as String?) ?? 'en',
      fileIconThemeId: (json['fileIconThemeId'] as String?) ?? 'catppuccin',
      glowEnabled: json['glowEnabled'] is bool
          ? json['glowEnabled']! as bool
          : true,
      targetSessionId: (rawTarget != null && rawTarget.isNotEmpty)
          ? rawTarget
          : null,
      selectedAgentId: (json['selectedAgentId'] as String?) ?? 'antigravity',
      sessions: List<QuickPromptSessionItem>.unmodifiable(sessions),
      agents: List<QuickPromptAgentItem>.unmodifiable(agents),
      latestAssistantMarkdown: json['latestAssistantMarkdown'] as String?,
      isBusy: json['isBusy'] == true,
      liveState: json['liveState'] as String?,
      liveStatus: json['liveStatus'] as String?,
      liveSteps: List<QuickPromptActivityStep>.unmodifiable(liveSteps),
      hasPendingPermission: json['hasPendingPermission'] == true,
      hasPendingQuestion: json['hasPendingQuestion'] == true,
      pendingPermission: json['pendingPermission'] is Map<Object?, Object?>
          ? QuickPromptPermissionDto.fromJson(
              json['pendingPermission']! as Map<Object?, Object?>,
            )
          : null,
      errorMessage: json['errorMessage'] as String?,
    );
  }

  static QuickPromptStatePayload? tryDecode(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        return QuickPromptStatePayload.fromJson(decoded);
      }
    } catch (_) {
      // Ignore malformed payloads.
    }
    return null;
  }

  final bool isDark;
  final String accentId;
  final String localeCode;
  final String fileIconThemeId;
  final bool glowEnabled;
  final String? targetSessionId;
  final String selectedAgentId;
  final List<QuickPromptSessionItem> sessions;
  final List<QuickPromptAgentItem> agents;
  final String? latestAssistantMarkdown;
  final bool isBusy;
  final String? liveState;
  final String? liveStatus;
  final List<QuickPromptActivityStep> liveSteps;
  final bool hasPendingPermission;
  final bool hasPendingQuestion;
  final QuickPromptPermissionDto? pendingPermission;
  final String? errorMessage;

  bool get hasResponsePane =>
      isBusy ||
      liveSteps.isNotEmpty ||
      (liveStatus != null && liveStatus!.trim().isNotEmpty) ||
      hasPendingPermission ||
      hasPendingQuestion ||
      (latestAssistantMarkdown != null &&
          latestAssistantMarkdown!.trim().isNotEmpty) ||
      (errorMessage != null && errorMessage!.trim().isNotEmpty);

  double get preferredHeight =>
      hasResponsePane ? expandedHeight : compactHeight;

  QuickPromptSessionItem? get targetSession {
    final id = targetSessionId;
    if (id == null) return null;
    for (final s in sessions) {
      if (s.id == id) return s;
    }
    return null;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'isDark': isDark,
    'accentId': accentId,
    'localeCode': localeCode,
    'fileIconThemeId': fileIconThemeId,
    'glowEnabled': glowEnabled,
    'targetSessionId': targetSessionId,
    'selectedAgentId': selectedAgentId,
    'sessions': sessions.map((s) => s.toJson()).toList(growable: false),
    'agents': agents.map((a) => a.toJson()).toList(growable: false),
    'latestAssistantMarkdown': latestAssistantMarkdown,
    'isBusy': isBusy,
    if (liveState != null && liveState!.isNotEmpty) 'liveState': liveState,
    if (liveStatus != null && liveStatus!.isNotEmpty) 'liveStatus': liveStatus,
    if (liveSteps.isNotEmpty)
      'liveSteps': liveSteps.map((s) => s.toJson()).toList(growable: false),
    'hasPendingPermission': hasPendingPermission,
    'hasPendingQuestion': hasPendingQuestion,
    if (pendingPermission != null)
      'pendingPermission': pendingPermission!.toJson(),
    'errorMessage': errorMessage,
  };

  String encode() => jsonEncode(toJson());
}

/// Main-isolate controller talking to the native Windows/macOS Quick-Prompt
/// host window over `polyglot/quick_prompt_host`.
final class QuickPromptHostBridge {
  QuickPromptHostBridge({
    this.onSubmit,
    this.onExpandToMain,
    this.onDismissed,
    this.onSelectTarget,
    this.onSelectAgent,
    this.onRespondPermission,
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel('polyglot/quick_prompt_host') {
    _channel.setMethodCallHandler(_handleIncoming);
  }

  final MethodChannel _channel;
  final void Function(QuickPromptSubmitRequest request)? onSubmit;
  final void Function(String? sessionId)? onExpandToMain;
  final VoidCallback? onDismissed;
  final void Function(String? sessionId)? onSelectTarget;
  final void Function(String agentId)? onSelectAgent;
  final void Function(QuickPromptPermissionDecision decision)?
  onRespondPermission;

  Future<Object?> _handleIncoming(MethodCall call) async {
    switch (call.method) {
      case 'onSubmit':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          onSubmit?.call(QuickPromptSubmitRequest.fromJson(args));
        }
      case 'onExpandToMain':
        final args = call.arguments;
        String? sessionId;
        if (args is Map<Object?, Object?>) {
          final raw = args['sessionId'] as String?;
          if (raw != null && raw.isNotEmpty) sessionId = raw;
        }
        onExpandToMain?.call(sessionId);
      case 'onDismissed':
        onDismissed?.call();
      case 'onSelectTarget':
        final args = call.arguments;
        String? sessionId;
        if (args is Map<Object?, Object?>) {
          final raw = args['sessionId'] as String?;
          if (raw != null && raw.isNotEmpty) sessionId = raw;
        }
        onSelectTarget?.call(sessionId);
      case 'onSelectAgent':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          final agentId = args['agentId'] as String?;
          if (agentId != null && agentId.isNotEmpty) {
            onSelectAgent?.call(agentId);
          }
        }
      case 'onRespondPermission':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          final decision = QuickPromptPermissionDecision.fromJson(args);
          if (decision.sessionId.isNotEmpty) {
            onRespondPermission?.call(decision);
          }
        }
    }
    return null;
  }

  Future<bool> isSupported() async {
    try {
      return (await _channel.invokeMethod<bool>('isSupported')) ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<int?> getMainWindowHandle() async {
    try {
      return await _channel.invokeMethod<int>('getMainWindowHandle');
    } catch (_) {
      return null;
    }
  }

  Future<bool> prewarm() async {
    try {
      return (await _channel.invokeMethod<bool>('prewarm')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isVisible() async {
    try {
      return (await _channel.invokeMethod<bool>('isVisible')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> show({
    required QuickPromptStatePayload state,
    double width = QuickPromptStatePayload.defaultWidth,
    double? height,
    List<int>? anchorRect,
    List<String>? initialPaths,
  }) async {
    try {
      return (await _channel.invokeMethod<bool>('show', <String, Object?>{
            'width': width,
            'height': height ?? state.preferredHeight,
            'stateJson': state.encode(),
            if (anchorRect != null && anchorRect.length >= 4)
              'anchorRect': anchorRect.take(4).toList(growable: false),
            if (initialPaths != null && initialPaths.isNotEmpty)
              'initialPaths': initialPaths,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> hide() async {
    try {
      await _channel.invokeMethod<void>('hide');
    } catch (_) {}
  }

  Future<void> pushState(QuickPromptStatePayload state) async {
    try {
      await _channel.invokeMethod<void>('pushState', <String, Object?>{
        'stateJson': state.encode(),
      });
    } catch (_) {}
  }

  Future<void> resize({
    double width = QuickPromptStatePayload.defaultWidth,
    required double height,
  }) async {
    try {
      await _channel.invokeMethod<void>('resize', <String, Object?>{
        'width': width,
        'height': height,
      });
    } catch (_) {}
  }

  Future<void> focusMainWindow() async {
    try {
      await _channel.invokeMethod<void>('focusMainWindow');
    } catch (_) {}
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}

/// Secondary-isolate bridge used by the dedicated floating Quick-Prompt window
/// (`quickPromptMain`) over `polyglot/quick_prompt_panel`.
final class QuickPromptPanelBridge {
  QuickPromptPanelBridge({
    this.onState,
    this.onShown,
    this.onDroppedFiles,
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel('polyglot/quick_prompt_panel') {
    _channel.setMethodCallHandler(_handleIncoming);
  }

  final MethodChannel _channel;
  final void Function(QuickPromptStatePayload state)? onState;
  final VoidCallback? onShown;
  final void Function(List<String> paths)? onDroppedFiles;

  Future<Object?> _handleIncoming(MethodCall call) async {
    switch (call.method) {
      case 'onState':
        final raw = call.arguments;
        if (raw is String) {
          final parsed = QuickPromptStatePayload.tryDecode(raw);
          if (parsed != null) {
            onState?.call(parsed);
          }
        }
      case 'onShown':
        onShown?.call();
      case 'onDroppedFiles':
        final raw = call.arguments;
        if (raw is List<Object?>) {
          final paths = raw
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false);
          if (paths.isNotEmpty) {
            onDroppedFiles?.call(paths);
          }
        }
    }
    return null;
  }

  Future<void> notifyReady() async {
    try {
      await _channel.invokeMethod<void>('ready');
    } catch (_) {}
  }

  Future<void> submit(QuickPromptSubmitRequest request) async {
    try {
      await _channel.invokeMethod<void>('submit', request.toJson());
    } catch (_) {}
  }

  Future<void> expandToMain(String? sessionId) async {
    try {
      await _channel.invokeMethod<void>('expandToMain', <String, Object?>{
        'sessionId': sessionId,
      });
    } catch (_) {}
  }

  Future<void> dismiss() async {
    try {
      await _channel.invokeMethod<void>('dismiss');
    } catch (_) {}
  }

  Future<void> resize({
    double width = QuickPromptStatePayload.defaultWidth,
    required double height,
  }) async {
    try {
      await _channel.invokeMethod<void>('resize', <String, Object?>{
        'width': width,
        'height': height,
      });
    } catch (_) {}
  }

  Future<void> startDrag() async {
    try {
      await _channel.invokeMethod<void>('startDrag');
    } catch (_) {}
  }

  Future<void> selectTarget(String? sessionId) async {
    try {
      await _channel.invokeMethod<void>('selectTarget', <String, Object?>{
        'sessionId': sessionId,
      });
    } catch (_) {}
  }

  Future<void> selectAgent(String agentId) async {
    try {
      await _channel.invokeMethod<void>('selectAgent', <String, Object?>{
        'agentId': agentId,
      });
    } catch (_) {}
  }

  Future<void> respondPermission(QuickPromptPermissionDecision decision) async {
    try {
      await _channel.invokeMethod<void>('respondPermission', decision.toJson());
    } catch (_) {}
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}

/// Native window channel hosted inside the isolated Windows child process
/// (`polyglot/quick_prompt_panel_window`) for purely local Win32 operations.
final class QuickPromptPanelWindowBridge {
  QuickPromptPanelWindowBridge({
    this.onDroppedFiles,
    this.onHiddenByUser,
    MethodChannel? channel,
  }) : _channel =
           channel ??
           const MethodChannel('polyglot/quick_prompt_panel_window') {
    _channel.setMethodCallHandler(_handleIncoming);
  }

  final MethodChannel _channel;
  final void Function(List<String> paths)? onDroppedFiles;
  final VoidCallback? onHiddenByUser;

  Future<Object?> _handleIncoming(MethodCall call) async {
    switch (call.method) {
      case 'onDroppedFiles':
        final raw = call.arguments;
        if (raw is List<Object?>) {
          final paths = raw
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false);
          if (paths.isNotEmpty) {
            onDroppedFiles?.call(paths);
          }
        }
      case 'onHiddenByUser':
        onHiddenByUser?.call();
    }
    return null;
  }

  Future<void> show({
    double width = QuickPromptStatePayload.defaultWidth,
    required double height,
    List<int>? anchorRect,
  }) async {
    try {
      await _channel.invokeMethod<void>('show', <String, Object?>{
        'width': width,
        'height': height,
        if (anchorRect != null && anchorRect.length >= 4)
          'anchorRect': anchorRect.take(4).toList(growable: false),
      });
    } catch (_) {}
  }

  Future<void> hide() async {
    try {
      await _channel.invokeMethod<void>('hide');
    } catch (_) {}
  }

  Future<void> resize({
    double width = QuickPromptStatePayload.defaultWidth,
    required double height,
  }) async {
    try {
      await _channel.invokeMethod<void>('resize', <String, Object?>{
        'width': width,
        'height': height,
      });
    } catch (_) {}
  }

  Future<void> startDrag() async {
    try {
      await _channel.invokeMethod<void>('startDrag');
    } catch (_) {}
  }

  Future<void> focusMainWindow() async {
    try {
      await _channel.invokeMethod<void>('focusMainWindow');
    } catch (_) {}
  }

  Future<void> exitApp() async {
    try {
      await _channel.invokeMethod<void>('exitApp');
    } catch (_) {}
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}
