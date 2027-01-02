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

@immutable
final class ChatBlockView {
  const ChatBlockView({
    required this.id,
    required this.role,
    required this.text,
    required this.timestampMs,
  });

  final String id;
  final ChatRole role;
  final String text;
  final int timestampMs;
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
    required this.status,
    required this.lastActiveMs,
  });

  final String sessionId;
  final String title;
  final String providerId;
  final ChatSessionStatus status;
  final int lastActiveMs;
}

@immutable
final class ChatViewState {
  const ChatViewState({
    this.sessions = const <ChatSessionSummary>[],
    this.hasMoreSessions = false,
    this.activeSessionId,
    this.activeTitle = 'Polyglot Yingzao',
    this.activeProviderId = 'agy',
    this.workspacePath = '',
    this.status = ChatSessionStatus.idle,
    this.completedBlocks = const <ChatBlockView>[],
    this.liveTailText = '',
    this.pendingHooks = const <PendingHookView>[],
    this.statusNotice,
    this.engineConnected = false,
    this.canCancel = false,
  });

  final List<ChatSessionSummary> sessions;
  final bool hasMoreSessions;
  final String? activeSessionId;
  final String activeTitle;
  final String activeProviderId;
  final String workspacePath;
  final ChatSessionStatus status;
  final List<ChatBlockView> completedBlocks;
  final String liveTailText;
  final List<PendingHookView> pendingHooks;
  final String? statusNotice;
  final bool engineConnected;
  final bool canCancel;
}
