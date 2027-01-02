import 'package:flutter/foundation.dart';

enum ChatRole { user, assistant, system }

enum ChatSessionStatus {
  idle,
  opening,
  running,
  awaitingHook,
  interrupted,
  unknown,
  error,
}

enum YingzaoThemeMode { dark, light }

@immutable
final class ProviderOptionView {
  const ProviderOptionView({
    required this.id,
    required this.displayName,
    this.planBadge,
  });

  final String id;
  final String displayName;

  /// Optional real detected plan/subscription badge (null when not detected).
  final String? planBadge;
}

@immutable
final class ChatBlockView {
  const ChatBlockView({
    required this.id,
    required this.role,
    required this.text,
    required this.timestampMs,
    this.durationMs,
    this.providerId,
  });

  final String id;
  final ChatRole role;
  final String text;
  final int timestampMs;

  /// Measured elapsed duration of this assistant response when known.
  final int? durationMs;

  /// Provider identifier that produced this response when known.
  final String? providerId;
}

@immutable
final class HookOptionView {
  const HookOptionView({
    required this.optionId,
    required this.label,
    required this.kind,
  });

  /// Exact provider `optionId` that MUST be sent back verbatim on resolution.
  final String optionId;
  final String label;
  final String kind;
}

@immutable
final class PendingHookView {
  const PendingHookView({
    required this.hookId,
    required this.execId,
    required this.title,
    required this.detail,
    required this.options,
  });

  final String hookId;
  final String execId;
  final String title;
  final String detail;
  final List<HookOptionView> options;
}

@immutable
final class ChatSessionSummary {
  const ChatSessionSummary({
    required this.sessionId,
    required this.title,
    required this.providerId,
    required this.workspacePath,
    required this.workspaceShortName,
    required this.status,
    required this.lastActiveMs,
  });

  final String sessionId;
  final String title;
  final String providerId;
  final String workspacePath;
  final String workspaceShortName;
  final ChatSessionStatus status;
  final int lastActiveMs;
}

@immutable
final class WorkspaceBucketView {
  const WorkspaceBucketView({
    required this.workspacePath,
    required this.shortName,
    required this.sessions,
  });

  final String workspacePath;
  final String shortName;
  final List<ChatSessionSummary> sessions;
}

@immutable
final class SidebarSectionsView {
  const SidebarSectionsView({
    this.live = const <ChatSessionSummary>[],
    this.recent = const <ChatSessionSummary>[],
    this.workspaces = const <WorkspaceBucketView>[],
    this.archive = const <ChatSessionSummary>[],
  });

  final List<ChatSessionSummary> live;
  final List<ChatSessionSummary> recent;
  final List<WorkspaceBucketView> workspaces;
  final List<ChatSessionSummary> archive;
}

@immutable
final class ChatViewState {
  const ChatViewState({
    this.providers = const <ProviderOptionView>[],
    this.sessions = const <ChatSessionSummary>[],
    this.sidebar = const SidebarSectionsView(),
    this.hasMoreSessions = false,
    this.activeSessionId,
    this.activeTitle = 'Polyglot Yingzao',
    this.activeProviderId = 'agy',
    this.workspacePath = '',
    this.workspaceShortName = '',
    this.status = ChatSessionStatus.idle,
    this.completedBlocks = const <ChatBlockView>[],
    this.liveTailText = '',
    this.pendingHooks = const <PendingHookView>[],
    this.statusNotice,
    this.engineConnected = false,
    this.canCancel = false,
    this.themeMode = YingzaoThemeMode.dark,
    this.sidebarWidth = 256.0,
    this.sidebarCollapsed = false,
  });

  final List<ProviderOptionView> providers;
  final List<ChatSessionSummary> sessions;
  final SidebarSectionsView sidebar;
  final bool hasMoreSessions;
  final String? activeSessionId;
  final String activeTitle;
  final String activeProviderId;
  final String workspacePath;
  final String workspaceShortName;
  final ChatSessionStatus status;
  final List<ChatBlockView> completedBlocks;
  final String liveTailText;
  final List<PendingHookView> pendingHooks;
  final String? statusNotice;
  final bool engineConnected;
  final bool canCancel;
  final YingzaoThemeMode themeMode;
  final double sidebarWidth;
  final bool sidebarCollapsed;

  bool get isBlankDraft => activeSessionId == null;
}
