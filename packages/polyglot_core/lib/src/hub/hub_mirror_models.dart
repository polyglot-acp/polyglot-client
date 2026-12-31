import 'package:meta/meta.dart';

import 'hub_catalog_types.dart';
import 'hub_protocol_types.dart';

/// Connection lifecycle state of `HubClientTransport` and desktop
/// `HubRelayService` (ADR 0011).
enum HubRelayConnectionState {
  disconnected,
  connecting,
  connected,
  error,
}

/// Live client-side mirror of a subscribed session running on a remote peer Node.
@immutable
final class RemoteSessionMirror {
  const RemoteSessionMirror({
    required this.nodeId,
    required this.sessionId,
    this.header,
    this.entries = const <HubRemoteTranscriptEntry>[],
    this.subagents = const <SubagentRecord>[],
    this.configOptions = const <HubRemoteConfigOption>[],
    this.pendingApprovals = const <HubRemoteApprovalRequest>[],
    this.lastSeq = 0,
    this.isSubscribed = false,
    this.hasMoreBefore = false,
    this.nextBeforeCursor,
    this.totalEntryCount,
    this.loadingMoreBefore = false,
    this.loadMoreError,
    this.subscribeError,
  });

  final String nodeId;
  final String sessionId;
  final HubRemoteSession? header;
  final List<HubRemoteTranscriptEntry> entries;
  final List<SubagentRecord> subagents;
  final List<HubRemoteConfigOption> configOptions;
  final List<HubRemoteApprovalRequest> pendingApprovals;
  final int lastSeq;
  final bool isSubscribed;
  final bool hasMoreBefore;
  final CatalogPageCursor? nextBeforeCursor;
  final int? totalEntryCount;
  final bool loadingMoreBefore;
  final String? loadMoreError;
  final String? subscribeError;

  String get status => header?.status ?? 'idle';

  RemoteSessionMirror copyWith({
    HubRemoteSession? header,
    List<HubRemoteTranscriptEntry>? entries,
    List<SubagentRecord>? subagents,
    List<HubRemoteConfigOption>? configOptions,
    List<HubRemoteApprovalRequest>? pendingApprovals,
    int? lastSeq,
    bool? isSubscribed,
    bool? hasMoreBefore,
    CatalogPageCursor? nextBeforeCursor,
    bool clearNextBeforeCursor = false,
    int? totalEntryCount,
    bool? loadingMoreBefore,
    String? loadMoreError,
    bool clearLoadMoreError = false,
    String? subscribeError,
    bool clearSubscribeError = false,
  }) => RemoteSessionMirror(
    nodeId: nodeId,
    sessionId: sessionId,
    header: header ?? this.header,
    entries: entries ?? this.entries,
    subagents: subagents ?? this.subagents,
    configOptions: configOptions ?? this.configOptions,
    pendingApprovals: pendingApprovals ?? this.pendingApprovals,
    lastSeq: lastSeq ?? this.lastSeq,
    isSubscribed: isSubscribed ?? this.isSubscribed,
    hasMoreBefore: hasMoreBefore ?? this.hasMoreBefore,
    nextBeforeCursor: clearNextBeforeCursor
        ? null
        : (nextBeforeCursor ?? this.nextBeforeCursor),
    totalEntryCount: totalEntryCount ?? this.totalEntryCount,
    loadingMoreBefore: loadingMoreBefore ?? this.loadingMoreBefore,
    loadMoreError: clearLoadMoreError
        ? null
        : (loadMoreError ?? this.loadMoreError),
    subscribeError: clearSubscribeError
        ? null
        : (subscribeError ?? this.subscribeError),
  );
}
