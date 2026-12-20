import 'package:meta/meta.dart';

import 'hub_protocol_types.dart';

/// Connection lifecycle state of `HubClientTransport` and desktop
/// `HubRelayService` (ADR 0011).
enum HubRelayConnectionState {
  disconnected,
  connecting,
  connected,
  error,
}

/// Paginated reverse-chronological slice of remote session transcript entries
/// returned by `session.entries.page`.
@immutable
final class RemoteSessionEntriesPage {
  const RemoteSessionEntriesPage({
    required this.entries,
    required this.rawEntries,
    required this.hasMoreBefore,
    this.oldestSeq,
    this.totalEntryCount,
  });

  final List<HubRemoteTranscriptEntry> entries;
  final List<Map<String, Object?>> rawEntries;
  final bool hasMoreBefore;
  final int? oldestSeq;
  final int? totalEntryCount;
}

/// Live client-side mirror of a subscribed session running on a remote peer Node.
@immutable
final class RemoteSessionMirror {
  const RemoteSessionMirror({
    required this.nodeId,
    required this.sessionId,
    this.header,
    this.entries = const <HubRemoteTranscriptEntry>[],
    this.configOptions = const <HubRemoteConfigOption>[],
    this.pendingApprovals = const <HubRemoteApprovalRequest>[],
    this.lastSeq = 0,
    this.isSubscribed = false,
    this.hasMoreBefore = false,
    this.oldestSeq,
    this.totalEntryCount,
    this.loadingMoreBefore = false,
    this.loadMoreError,
  });

  final String nodeId;
  final String sessionId;
  final HubRemoteSession? header;
  final List<HubRemoteTranscriptEntry> entries;
  final List<HubRemoteConfigOption> configOptions;
  final List<HubRemoteApprovalRequest> pendingApprovals;
  final int lastSeq;
  final bool isSubscribed;
  final bool hasMoreBefore;
  final int? oldestSeq;
  final int? totalEntryCount;
  final bool loadingMoreBefore;
  final String? loadMoreError;

  String get status => header?.status ?? 'idle';

  RemoteSessionMirror copyWith({
    HubRemoteSession? header,
    List<HubRemoteTranscriptEntry>? entries,
    List<HubRemoteConfigOption>? configOptions,
    List<HubRemoteApprovalRequest>? pendingApprovals,
    int? lastSeq,
    bool? isSubscribed,
    bool? hasMoreBefore,
    int? oldestSeq,
    bool clearOldestSeq = false,
    int? totalEntryCount,
    bool? loadingMoreBefore,
    String? loadMoreError,
    bool clearLoadMoreError = false,
  }) => RemoteSessionMirror(
    nodeId: nodeId,
    sessionId: sessionId,
    header: header ?? this.header,
    entries: entries ?? this.entries,
    configOptions: configOptions ?? this.configOptions,
    pendingApprovals: pendingApprovals ?? this.pendingApprovals,
    lastSeq: lastSeq ?? this.lastSeq,
    isSubscribed: isSubscribed ?? this.isSubscribed,
    hasMoreBefore: hasMoreBefore ?? this.hasMoreBefore,
    oldestSeq: clearOldestSeq ? null : (oldestSeq ?? this.oldestSeq),
    totalEntryCount: totalEntryCount ?? this.totalEntryCount,
    loadingMoreBefore: loadingMoreBefore ?? this.loadingMoreBefore,
    loadMoreError: clearLoadMoreError
        ? null
        : (loadMoreError ?? this.loadMoreError),
  );
}
