import 'dart:io';

import 'package:acp/acp.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart'
    show ChildCompletionStatus, HostTurnMeta, SubagentRecord;

import '../agents/agent_adapter.dart';
import '../agents/agent_error.dart';
import '../agents/composer_attachment.dart';
import 'agent_state_event.dart';
import 'remote_catalog_state.dart';
import 'user_question.dart';

export 'package:polyglot_core/polyglot_core.dart'
    show
        ChildCompletionStatus,
        HostTurnMeta,
        HostTurnPillMeta,
        SubagentRecord,
        SubagentStatus,
        TurnOrigin,
        TurnPresentation;

/// High-level lifecycle status of a chat session.
enum SessionStatus { idle, connecting, running, needsPermission, error }

/// Maximum number of parallel broadcast targets permitted per turn (ADR 0007 v2 #3).
const int kMaxBroadcastTargets = 10;

final RegExp _leadingDriveSlashRe = RegExp(r'^/[A-Za-z]:[/\\]');
final RegExp _trailingSlashRe = RegExp(r'/$');
final RegExp _lineBreakRe = RegExp(r'\r?\n');
final RegExp _driveLetterRe = RegExp(r'^[A-Za-z]:/');

/// Normalizes ACP file paths across platforms (strips leading `/C:/` drive
/// prefixes emitted by some Windows agents and normalizes separators).
String normalizeAcpPath(String raw) {
  var cleaned = raw.trim();
  if (cleaned.startsWith('file://')) {
    cleaned = Uri.tryParse(cleaned)?.toFilePath() ?? cleaned;
  }
  if (_leadingDriveSlashRe.hasMatch(cleaned)) {
    cleaned = cleaned.substring(1);
  }
  return cleaned.replaceAll('\\', '/');
}

/// Returns a canonical lookup key for [rawPath] normalized via
/// [normalizeAcpPath] and lowercased on Windows.
String canonicalFileKey(String rawPath) {
  final norm = normalizeAcpPath(rawPath);
  return Platform.isWindows ? norm.toLowerCase() : norm;
}

/// Computes a display path relative to [workspacePath] when possible.
String displayRelativePath(String rawPath, String workspacePath) {
  final normPath = normalizeAcpPath(rawPath);
  final normWs = normalizeAcpPath(workspacePath)
      .replaceFirst(_trailingSlashRe, '');
  final comparePath = Platform.isWindows ? normPath.toLowerCase() : normPath;
  final compareWs = Platform.isWindows ? normWs.toLowerCase() : normWs;
  if (compareWs.isNotEmpty && comparePath.startsWith('$compareWs/')) {
    return normPath.substring(normWs.length + 1);
  }
  return normPath;
}

/// Counts added and removed lines in a single-hunk diff replacement.
(int added, int removed) countDiffLineDelta(String? oldText, String newText) {
  final oldLines = (oldText == null || oldText.isEmpty)
      ? const <String>[]
      : oldText.split('\n');
  final newLines = newText.isEmpty ? const <String>[] : newText.split('\n');
  if (oldLines.isEmpty) return (newLines.length, 0);
  if (newLines.isEmpty) return (0, oldLines.length);

  var prefix = 0;
  while (prefix < oldLines.length &&
      prefix < newLines.length &&
      oldLines[prefix] == newLines[prefix]) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < oldLines.length - prefix &&
      suffix < newLines.length - prefix &&
      oldLines[oldLines.length - 1 - suffix] ==
          newLines[newLines.length - 1 - suffix]) {
    suffix++;
  }
  final removed = (oldLines.length - prefix - suffix).clamp(0, oldLines.length);
  final added = (newLines.length - prefix - suffix).clamp(0, newLines.length);
  return (added, removed);
}

/// Immutable document-style transcript item rendered in the session view.
sealed class TranscriptEntry {
  const TranscriptEntry({
    required this.id,
    required this.timestamp,
    this.branchId,
    this.detached = false,
    this.detachedAtEpoch,
    this.turnMeta,
  });

  final String id;
  final DateTime timestamp;

  /// Non-null when this entry belongs to an attached side branch (ADR 0007).
  final String? branchId;

  /// Non-null when this entry belongs to an in-provider subagent stream
  /// (`PLG-24` / `PLG-25`), keeping subagent traffic isolated from mainline.
  String? get subagentId => null;

  /// `true` when soft-detached by a `Reset Mainline` operation (tombstone).
  final bool detached;

  /// `mainlineEpoch` at which this entry was marked [detached].
  final int? detachedAtEpoch;

  /// Optional host-maintenance turn metadata (`ADR 0019`) propagated onto every
  /// entry of a tagged turn so UIs project contiguous entries by `hostTurnId`.
  final HostTurnMeta? turnMeta;

  /// Returns a copy of this entry with its detached tombstone state updated.
  TranscriptEntry withDetached(bool isDetached, {int? atEpoch});
}

/// Lightweight persisted metadata for an attachment sent with a user prompt.
final class PromptAttachmentSummary {
  const PromptAttachmentSummary({
    required this.kind,
    required this.displayName,
    this.path,
    this.sizeLabel,
    this.sourceSessionId,
    this.sourceEntryId,
    this.sourceEntryIds = const <String>[],
    this.sourceNodeId,
    this.sourceNodeName,
    this.turnIndex,
    this.endTurnIndex,
    this.quotedText,
    this.comment,
    this.projectName,
    this.workspacePath,
  });

  factory PromptAttachmentSummary.fromAttachment(ComposerAttachment att) =>
      PromptAttachmentSummary(
        kind: att.kind,
        displayName: att.displayName,
        path: att.path,
        sizeLabel: att.formattedSize,
        sourceSessionId: att.sourceSessionId,
        sourceEntryId: att.sourceEntryId,
        sourceEntryIds: att.sourceEntryIds,
        sourceNodeId: att.sourceNodeId,
        sourceNodeName: att.sourceNodeName,
        turnIndex: att.turnIndex,
        endTurnIndex: att.endTurnIndex,
        quotedText: att.quotedText,
        comment: att.comment,
        projectName: att.projectName,
        workspacePath: att.workspacePath,
      );

  factory PromptAttachmentSummary.fromJson(Map<String, Object?> json) {
    final rawTurn = json['turnIndex'];
    final rawEndTurn = json['endTurnIndex'];
    final rawEntryIds = json['sourceEntryIds'];
    final entryIds = rawEntryIds is List
        ? List<String>.unmodifiable(
            rawEntryIds.whereType<String>().where((s) => s.isNotEmpty),
          )
        : const <String>[];
    return PromptAttachmentSummary(
      kind: switch (json['kind']) {
        'folder' => ComposerAttachmentKind.folder,
        'image' => ComposerAttachmentKind.image,
        'session' => ComposerAttachmentKind.session,
        'quote' => ComposerAttachmentKind.quote,
        _ => ComposerAttachmentKind.file,
      },
      displayName: (json['displayName'] as String?) ?? 'attachment',
      path: json['path'] as String?,
      sizeLabel: json['sizeLabel'] as String?,
      sourceSessionId: json['sourceSessionId'] as String?,
      sourceEntryId: json['sourceEntryId'] as String?,
      sourceEntryIds: entryIds,
      sourceNodeId: json['sourceNodeId'] as String?,
      sourceNodeName: json['sourceNodeName'] as String?,
      turnIndex: rawTurn is num ? rawTurn.toInt() : null,
      endTurnIndex: rawEndTurn is num ? rawEndTurn.toInt() : null,
      quotedText: json['quotedText'] as String?,
      comment: json['comment'] as String?,
      projectName: json['projectName'] as String?,
      workspacePath: json['workspacePath'] as String?,
    );
  }

  final ComposerAttachmentKind kind;
  final String displayName;
  final String? path;
  final String? sizeLabel;
  final String? sourceSessionId;
  final String? sourceEntryId;
  final List<String> sourceEntryIds;
  final String? sourceNodeId;
  final String? sourceNodeName;
  final int? turnIndex;
  final int? endTurnIndex;
  final String? quotedText;
  final String? comment;
  final String? projectName;
  final String? workspacePath;

  String? get turnSpanLabel {
    final start = turnIndex;
    if (start == null || start <= 0) return null;
    final end = endTurnIndex;
    if (end != null && end > start) return 'Turn $start–$end';
    return 'Turn $start';
  }

  bool get isRemoteSession =>
      kind == ComposerAttachmentKind.session &&
      sourceNodeId != null &&
      sourceNodeId!.isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    'displayName': displayName,
    'path': ?path,
    'sizeLabel': ?sizeLabel,
    'sourceSessionId': ?sourceSessionId,
    'sourceEntryId': ?sourceEntryId,
    if (sourceEntryIds.length > 1) 'sourceEntryIds': sourceEntryIds,
    'sourceNodeId': ?sourceNodeId,
    'sourceNodeName': ?sourceNodeName,
    'turnIndex': ?turnIndex,
    'endTurnIndex': ?endTurnIndex,
    'quotedText': ?quotedText,
    'comment': ?comment,
    'projectName': ?projectName,
    'workspacePath': ?workspacePath,
  };
}

/// Prompt submitted by the user (or dispatched from a sibling session via
/// `polyglot_send_to_session` in M4.5 Phase 3).
final class UserPromptEntry extends TranscriptEntry {
  const UserPromptEntry({
    required super.id,
    required super.timestamp,
    required this.text,
    this.attachments = const [],
    this.invokedSkillLabel,
    this.compatNotice,
    this.isSteered = false,
    this.sourceSessionId,
    this.sourceSessionTitle,
    this.delegationDepth,
    this.senderDeviceName,
    super.branchId,
    super.detached = false,
    super.detachedAtEpoch,
    super.turnMeta,
  });

  final String text;
  final List<PromptAttachmentSummary> attachments;
  final String? invokedSkillLabel;
  final String? compatNotice;

  /// True when dispatched mid-turn via Instant Send / native steer.
  final bool isSteered;

  /// Originating sibling session ID when dispatched via `polyglot_send_to_session`.
  final String? sourceSessionId;

  /// Display title of the originating sibling session (or `'External API'`).
  final String? sourceSessionTitle;

  /// 1-based delegation hop count for cross-session dispatches.
  final int? delegationDepth;

  /// Originating device display name when submitted across Relay Hub devices.
  final String? senderDeviceName;

  /// Whether this turn was dispatched from another session or local control API.
  bool get isCrossSessionDispatched =>
      (sourceSessionId != null && sourceSessionId!.isNotEmpty) ||
      (sourceSessionTitle != null && sourceSessionTitle!.isNotEmpty);

  @override
  UserPromptEntry withDetached(bool isDetached, {int? atEpoch}) =>
      UserPromptEntry(
        id: id,
        timestamp: timestamp,
        text: text,
        attachments: attachments,
        invokedSkillLabel: invokedSkillLabel,
        compatNotice: compatNotice,
        isSteered: isSteered,
        sourceSessionId: sourceSessionId,
        sourceSessionTitle: sourceSessionTitle,
        delegationDepth: delegationDepth,
        senderDeviceName: senderDeviceName,
        branchId: branchId,
        detached: isDetached,
        detachedAtEpoch: isDetached ? atEpoch : null,
        turnMeta: turnMeta,
      );
}

/// Inline local shell command executed directly from the composer via `!cmd`
/// (shared with the agent on the next prompt) or `!!cmd` (private local-only,
/// hidden from the agent and cross-session readers).
final class LocalShellEntry extends TranscriptEntry {
  const LocalShellEntry({
    required super.id,
    required super.timestamp,
    required this.command,
    required this.workingDirectory,
    this.stdout = '',
    this.stderr = '',
    this.exitCode,
    this.isRunning = false,
    this.sharedWithAgent = true,
    this.contextDelivered = false,
    this.durationMs,
    super.branchId,
    super.detached = false,
    super.detachedAtEpoch,
  });

  final String command;
  final String workingDirectory;
  final String stdout;
  final String stderr;
  final int? exitCode;
  final bool isRunning;

  /// `true` for `!cmd` (agent-aware); `false` for `!!cmd` (local-only private).
  final bool sharedWithAgent;

  /// `true` once a `!cmd` entry's output has been attached to an outgoing prompt.
  final bool contextDelivered;
  final int? durationMs;

  bool get succeeded => exitCode == 0;

  String get combinedOutput {
    final out = stdout.trimRight();
    final err = stderr.trimRight();
    if (out.isNotEmpty && err.isNotEmpty) {
      return '$out\n$err';
    }
    return out.isNotEmpty ? out : err;
  }

  LocalShellEntry copyWith({
    String? stdout,
    String? stderr,
    int? exitCode,
    bool? isRunning,
    bool? sharedWithAgent,
    bool? contextDelivered,
    int? durationMs,
  }) => LocalShellEntry(
    id: id,
    timestamp: timestamp,
    command: command,
    workingDirectory: workingDirectory,
    stdout: stdout ?? this.stdout,
    stderr: stderr ?? this.stderr,
    exitCode: exitCode ?? this.exitCode,
    isRunning: isRunning ?? this.isRunning,
    sharedWithAgent: sharedWithAgent ?? this.sharedWithAgent,
    contextDelivered: contextDelivered ?? this.contextDelivered,
    durationMs: durationMs ?? this.durationMs,
    branchId: branchId,
    detached: detached,
    detachedAtEpoch: detachedAtEpoch,
  );

  @override
  LocalShellEntry withDetached(bool isDetached, {int? atEpoch}) =>
      LocalShellEntry(
        id: id,
        timestamp: timestamp,
        command: command,
        workingDirectory: workingDirectory,
        stdout: stdout,
        stderr: stderr,
        exitCode: exitCode,
        isRunning: isRunning,
        sharedWithAgent: sharedWithAgent,
        contextDelivered: contextDelivered,
        durationMs: durationMs,
        branchId: branchId,
        detached: isDetached,
        detachedAtEpoch: isDetached ? atEpoch : null,
      );

  static final RegExp _ansiOscPattern = RegExp(
    r'\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)',
  );
  static final RegExp _ansiCsiPattern = RegExp(
    r'\x1B\[[0-9;?<>!=:\x20-\x2F]*[@A-Za-z~`^]',
  );
  static final RegExp _ansiEscPattern = RegExp(
    r'\x1B(?:\([A-Za-z0-9]|\)[A-Za-z0-9]|[=>78DEHMc])',
  );

  static String _stripAnsi(String input) {
    if (!input.contains('\x1B') && !input.contains('\r')) return input;
    return input
        .replaceAll(_ansiOscPattern, '')
        .replaceAll(_ansiCsiPattern, '')
        .replaceAll(_ansiEscPattern, '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '');
  }

  /// Formats this command and its output into a bounded XML block for
  /// injection into the next prompt when [sharedWithAgent] is `true`.
  String formatForAgentContext({int maxOutputChars = 12000}) {
    final buf = StringBuffer()
      ..writeln(
        '<user_shell_command cwd="$workingDirectory" exit_code="${exitCode ?? -1}">',
      )
      ..writeln('<command>$command</command>');
    final out = _stripAnsi(stdout).trimRight();
    final err = _stripAnsi(stderr).trimRight();
    if (out.isNotEmpty) {
      final clipped = out.length > maxOutputChars
          ? '${out.substring(0, maxOutputChars)}\n... [truncated ${out.length - maxOutputChars} chars]'
          : out;
      buf.writeln('<stdout>\n$clipped\n</stdout>');
    }
    if (err.isNotEmpty) {
      final clipped = err.length > maxOutputChars
          ? '${err.substring(0, maxOutputChars)}\n... [truncated ${err.length - maxOutputChars} chars]'
          : err;
      buf.writeln('<stderr>\n$clipped\n</stderr>');
    }
    buf.write('</user_shell_command>');
    return buf.toString();
  }
}

/// Inline cross-provider handoff marker rendered when switching providers mid-thread.
final class ProviderHandoffEntry extends TranscriptEntry {
  const ProviderHandoffEntry({
    required super.id,
    required super.timestamp,
    required this.fromAgentId,
    required this.toAgentId,
    required this.toAgentName,
    this.toModelLabel,
    this.summaryNote,
    super.branchId,
    super.detached = false,
    super.detachedAtEpoch,
  });

  final String fromAgentId;
  final String toAgentId;
  final String toAgentName;
  final String? toModelLabel;
  final String? summaryNote;

  @override
  ProviderHandoffEntry withDetached(bool isDetached, {int? atEpoch}) =>
      ProviderHandoffEntry(
        id: id,
        timestamp: timestamp,
        fromAgentId: fromAgentId,
        toAgentId: toAgentId,
        toAgentName: toAgentName,
        toModelLabel: toModelLabel,
        summaryNote: summaryNote,
        branchId: branchId,
        detached: isDetached,
        detachedAtEpoch: isDetached ? atEpoch : null,
      );
}

/// Lifecycle status of a session compaction pass (`ADR 0004` / `ADR 0009`).
enum CompactionStatus {
  inProgress('in_progress'),
  completed('completed'),
  failed('failed'),
  cancelled('cancelled');

  const CompactionStatus(this.wireValue);
  final String wireValue;

  static CompactionStatus fromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'in_progress' ||
        'inprogress' ||
        'running' ||
        'started' => CompactionStatus.inProgress,
        'failed' || 'error' => CompactionStatus.failed,
        'cancelled' || 'canceled' => CompactionStatus.cancelled,
        _ => CompactionStatus.completed,
      };
}

/// Origin trigger of a session compaction pass (`ADR 0004` / `ADR 0009`).
enum CompactionTrigger {
  manual('manual'),
  auto('auto'),
  idle('idle'),
  unknown('unknown');

  const CompactionTrigger(this.wireValue);
  final String wireValue;

  static CompactionTrigger fromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'manual' || 'user' || 'command' => CompactionTrigger.manual,
        'auto' ||
        'automatic' ||
        'threshold' ||
        'post_turn' => CompactionTrigger.auto,
        'idle' || 'cache_expiry' => CompactionTrigger.idle,
        _ => CompactionTrigger.unknown,
      };
}

/// Inline session compaction boundary marker rendered in the mainline transcript.
final class CompactionEntry extends TranscriptEntry {
  const CompactionEntry({
    required super.id,
    required super.timestamp,
    required this.status,
    this.trigger = CompactionTrigger.unknown,
    this.summary,
    this.tokensBefore,
    this.tokensAfter,
    this.error,
    super.branchId,
    super.detached = false,
    super.detachedAtEpoch,
  });

  final CompactionStatus status;
  final CompactionTrigger trigger;
  final String? summary;
  final int? tokensBefore;
  final int? tokensAfter;
  final String? error;

  @override
  CompactionEntry withDetached(bool isDetached, {int? atEpoch}) =>
      CompactionEntry(
        id: id,
        timestamp: timestamp,
        status: status,
        trigger: trigger,
        summary: summary,
        tokensBefore: tokensBefore,
        tokensAfter: tokensAfter,
        error: error,
        branchId: branchId,
        detached: isDetached,
        detachedAtEpoch: isDetached ? atEpoch : null,
      );
}

/// Collapsible reasoning block (`Thought for Ns`).
final class ThoughtEntry extends TranscriptEntry {
  const ThoughtEntry({
    required super.id,
    required super.timestamp,
    required this.text,
    required this.startedAt,
    this.completedAt,
    this.agentId,
    this.modelId,
    this.modelLabel,
    super.branchId,
    this.subagentId,
    super.detached = false,
    super.detachedAtEpoch,
    super.turnMeta,
  });

  final String text;
  final DateTime startedAt;
  final DateTime? completedAt;
  final String? agentId;
  final String? modelId;
  final String? modelLabel;
  @override
  final String? subagentId;

  bool get isCompleted => completedAt != null;

  /// Elapsed thinking duration, frozen at [completedAt] once complete.
  Duration durationAt(DateTime now) {
    final end = completedAt ?? now;
    final diff = end.difference(startedAt);
    return diff.isNegative ? Duration.zero : diff;
  }

  ThoughtEntry copyWith({String? text, DateTime? completedAt}) => ThoughtEntry(
    id: id,
    timestamp: timestamp,
    text: text ?? this.text,
    startedAt: startedAt,
    completedAt: completedAt ?? this.completedAt,
    agentId: agentId,
    modelId: modelId,
    modelLabel: modelLabel,
    branchId: branchId,
    subagentId: subagentId,
    detached: detached,
    detachedAtEpoch: detachedAtEpoch,
    turnMeta: turnMeta,
  );

  @override
  ThoughtEntry withDetached(bool isDetached, {int? atEpoch}) => ThoughtEntry(
    id: id,
    timestamp: timestamp,
    text: text,
    startedAt: startedAt,
    completedAt: completedAt,
    agentId: agentId,
    modelId: modelId,
    modelLabel: modelLabel,
    branchId: branchId,
    subagentId: subagentId,
    detached: isDetached,
    detachedAtEpoch: isDetached ? atEpoch : null,
    turnMeta: turnMeta,
  );
}

/// Streamed or finalized markdown response from the agent.
final class AssistantMessageEntry extends TranscriptEntry {
  const AssistantMessageEntry({
    required super.id,
    required super.timestamp,
    required this.text,
    required this.isStreaming,
    this.messageId,
    this.agentId,
    this.modelId,
    this.modelLabel,
    this.turnUsage,
    this.turnDurationMs,
    this.summaryOfBranchId,
    this.landedBy,
    this.mergeGroupId,
    this.landedTrace = const <TranscriptEntry>[],
    super.branchId,
    this.subagentId,
    super.detached = false,
    super.detachedAtEpoch,
    super.turnMeta,
  });

  final String text;
  final bool isStreaming;
  final String? messageId;
  final String? agentId;
  final String? modelId;
  final String? modelLabel;
  final TokenUsage? turnUsage;
  final int? turnDurationMs;

  /// When non-null, this mainline message is a progressive-disclosure return
  /// entry pointing to the full side-branch transcript identified by this ID.
  final String? summaryOfBranchId;

  /// Actor that landed this mainline entry (`user`, `agent`, or `auto`).
  final BranchLandedBy? landedBy;

  /// Shared convergence group identifier linking 2+ sibling branch replies
  /// landed together onto canonical `main` (ADR 0007 v2 #1).
  final String? mergeGroupId;

  /// Self-contained immutable snapshot of executed [ThoughtEntry] and
  /// [ToolCallEntry] steps carried from the originating side branch at land
  /// time (ADR 0003 §2.3).
  final List<TranscriptEntry> landedTrace;

  @override
  final String? subagentId;

  AssistantMessageEntry copyWith({
    String? text,
    bool? isStreaming,
    TokenUsage? turnUsage,
    int? turnDurationMs,
    String? summaryOfBranchId,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool clearMergeGroupId = false,
    List<TranscriptEntry>? landedTrace,
  }) => AssistantMessageEntry(
    id: id,
    timestamp: timestamp,
    text: text ?? this.text,
    isStreaming: isStreaming ?? this.isStreaming,
    messageId: messageId,
    agentId: agentId,
    modelId: modelId,
    modelLabel: modelLabel,
    turnUsage: turnUsage ?? this.turnUsage,
    turnDurationMs: turnDurationMs ?? this.turnDurationMs,
    summaryOfBranchId: summaryOfBranchId ?? this.summaryOfBranchId,
    landedBy: landedBy ?? this.landedBy,
    mergeGroupId: clearMergeGroupId
        ? null
        : (mergeGroupId ?? this.mergeGroupId),
    landedTrace: landedTrace ?? this.landedTrace,
    branchId: branchId,
    subagentId: subagentId,
    detached: detached,
    detachedAtEpoch: detachedAtEpoch,
    turnMeta: turnMeta,
  );

  @override
  AssistantMessageEntry withDetached(bool isDetached, {int? atEpoch}) =>
      AssistantMessageEntry(
        id: id,
        timestamp: timestamp,
        text: text,
        isStreaming: isStreaming,
        messageId: messageId,
        agentId: agentId,
        modelId: modelId,
        modelLabel: modelLabel,
        turnUsage: turnUsage,
        turnDurationMs: turnDurationMs,
        summaryOfBranchId: summaryOfBranchId,
        landedBy: landedBy,
        mergeGroupId: mergeGroupId,
        landedTrace: landedTrace,
        branchId: branchId,
        subagentId: subagentId,
        detached: isDetached,
        detachedAtEpoch: isDetached ? atEpoch : null,
        turnMeta: turnMeta,
      );
}

/// Tool invocation row tracked in the transcript (expandable in M2).
final class ToolCallEntry extends TranscriptEntry {
  const ToolCallEntry({
    required super.id,
    required super.timestamp,
    required this.toolCallId,
    required this.title,
    required this.status,
    this.kind,
    this.locations = const [],
    this.content = const [],
    this.rawInput,
    this.rawOutput,
    this.agentId,
    super.branchId,
    this.subagentId,
    super.detached = false,
    super.detachedAtEpoch,
    super.turnMeta,
  });

  final String toolCallId;
  final String title;
  final String? kind;
  final ToolCallStatus status;
  final List<ToolCallLocation> locations;
  final List<ToolCallContent> content;
  final Object? rawInput;
  final Object? rawOutput;
  final String? agentId;
  @override
  final String? subagentId;

  /// All diff payloads attached to this tool call.
  List<ToolCallDiffContent> get diffs =>
      content.whereType<ToolCallDiffContent>().toList(growable: false);

  /// All terminal content payloads attached to this tool call.
  List<ToolCallTerminalContent> get terminals =>
      content.whereType<ToolCallTerminalContent>().toList(growable: false);

  bool get hasDiff => diffs.isNotEmpty;

  bool get isExecuteKind =>
      kind == 'execute' || terminals.isNotEmpty || commandPreview != null;

  bool get isDeleteKind {
    if (kind == 'delete') return true;
    if (kind == 'read' || kind == 'search' || kind == 'execute') return false;
    final lowerTitle = title.toLowerCase().trim();
    return RegExp(r'^(?:run\s+)?(?:delete|remove|unlink)(?:[\s_:-]|$)')
        .hasMatch(lowerTitle);
  }

  bool get isEditKind => kind == 'edit' || isDeleteKind || hasDiff;

  /// Extracts target file paths from [rawInput] when `locations` and `diffs`
  /// are omitted by the agent (for example `delete_file` tool calls).
  List<String> get rawInputFilePaths {
    final result = <String>[];
    void collect(Object? node) {
      if (node is! Map<Object?, Object?>) return;
      for (final key in const [
        'path',
        'filePath',
        'file_path',
        'TargetFile',
        'targetFile',
        'target_file',
        'AbsolutePath',
        'absolutePath',
      ]) {
        final v = node[key];
        if (v is String && v.trim().isNotEmpty) {
          result.add(normalizeAcpPath(v));
        }
      }
      for (final key in const ['paths', 'files']) {
        final v = node[key];
        if (v is List<Object?>) {
          for (final item in v) {
            if (item is String && item.trim().isNotEmpty) {
              result.add(normalizeAcpPath(item));
            }
          }
        }
      }
      if (node['arguments'] is Map<Object?, Object?>) {
        collect(node['arguments']);
      }
    }

    collect(rawInput);
    return result;
  }

  /// Total lines added / removed across all diffs on this tool call.
  (int added, int removed) get diffDelta {
    var added = 0;
    var removed = 0;
    for (final diff in diffs) {
      final (a, r) = countDiffLineDelta(diff.oldText, diff.newText);
      added += a;
      removed += r;
    }
    return (added, removed);
  }

  /// Extracts shell command text from [rawInput] or [terminals], if any.
  String? get commandPreview {
    for (final t in terminals) {
      if (t.command != null && t.command!.trim().isNotEmpty) {
        return t.command!.trim();
      }
    }
    final input = rawInput;
    if (input is Map<Object?, Object?>) {
      for (final key in const [
        'CommandLine',
        'commandLine',
        'command',
        'cmd',
        'script',
      ]) {
        final v = input[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
    return null;
  }

  /// Combined text or terminal output attached to this tool call.
  String? get outputText {
    final parts = <String>[];
    for (final item in content) {
      switch (item) {
        case ToolCallTerminalContent(:final output?) when output.isNotEmpty:
          parts.add(output);
        case ToolCallBlockContent(block: TextContent(:final text))
            when text.isNotEmpty:
          parts.add(text);
        default:
          break;
      }
    }
    if (parts.isNotEmpty) return parts.join('\n');
    final raw = rawOutput;
    if (raw is String && raw.trim().isNotEmpty) return raw;
    if (raw is Map<Object?, Object?>) {
      for (final key in const ['output', 'stdout', 'stderr', 'text']) {
        final v = raw[key];
        if (v is String && v.trim().isNotEmpty) return v;
      }
    }
    return null;
  }

  ToolCallEntry copyWith({
    String? title,
    String? kind,
    ToolCallStatus? status,
    List<ToolCallLocation>? locations,
    List<ToolCallContent>? content,
    Object? rawInput,
    bool updateRawInput = false,
    Object? rawOutput,
    bool updateRawOutput = false,
  }) => ToolCallEntry(
    id: id,
    timestamp: timestamp,
    toolCallId: toolCallId,
    title: title ?? this.title,
    kind: kind ?? this.kind,
    status: status ?? this.status,
    locations: locations ?? this.locations,
    content: content ?? this.content,
    rawInput: updateRawInput ? rawInput : this.rawInput,
    rawOutput: updateRawOutput ? rawOutput : this.rawOutput,
    agentId: agentId,
    branchId: branchId,
    subagentId: subagentId,
    detached: detached,
    detachedAtEpoch: detachedAtEpoch,
    turnMeta: turnMeta,
  );

  @override
  ToolCallEntry withDetached(bool isDetached, {int? atEpoch}) => ToolCallEntry(
    id: id,
    timestamp: timestamp,
    toolCallId: toolCallId,
    title: title,
    kind: kind,
    status: status,
    locations: locations,
    content: content,
    rawInput: rawInput,
    rawOutput: rawOutput,
    agentId: agentId,
    branchId: branchId,
    subagentId: subagentId,
    detached: isDetached,
    detachedAtEpoch: isDetached ? atEpoch : null,
    turnMeta: turnMeta,
  );
}

/// First-class structured asynchronous child-session completion record
/// persisted in the parent transcript (`TD-002a`, `type: "child_completion"`).
final class ChildCompletionEntry extends TranscriptEntry {
  const ChildCompletionEntry({
    required super.id,
    required super.timestamp,
    required this.childSessionId,
    this.childTitle,
    required this.sourceNodeId,
    required this.status,
    this.summary,
    this.error,
    super.branchId,
    super.detached = false,
    super.detachedAtEpoch,
  });

  final String childSessionId;
  final String? childTitle;
  final String sourceNodeId;
  final ChildCompletionStatus status;
  final String? summary;
  final String? error;

  /// Human-friendly display title preferring non-empty [childTitle] over
  /// [childSessionId].
  String get displayTitle {
    final trimmed = childTitle?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    return childSessionId;
  }

  @override
  ChildCompletionEntry withDetached(bool isDetached, {int? atEpoch}) =>
      ChildCompletionEntry(
        id: id,
        timestamp: timestamp,
        childSessionId: childSessionId,
        childTitle: childTitle,
        sourceNodeId: sourceNodeId,
        status: status,
        summary: summary,
        error: error,
        branchId: branchId,
        detached: isDetached,
        detachedAtEpoch: isDetached ? atEpoch : null,
      );
}

/// Diff entry surfaced in the Review tab and expandable tool rows.
final class SessionDiffEntry {
  const SessionDiffEntry({
    required this.id,
    required this.toolCallId,
    required this.path,
    required this.displayPath,
    required this.newText,
    required this.status,
    required this.addedLines,
    required this.removedLines,
    this.oldText,
    this.isDeleted = false,
    this.editCount = 1,
  });

  final String id;
  final String toolCallId;
  final String path;
  final String displayPath;
  final String? oldText;
  final String newText;
  final ToolCallStatus status;
  final int addedLines;
  final int removedLines;
  final bool isDeleted;
  final int editCount;

  bool get isPending =>
      status == ToolCallStatus.pending || status == ToolCallStatus.inProgress;

  String get fileName {
    final base = p.posix.basename(normalizeAcpPath(path));
    return base.isNotEmpty ? base : displayPath;
  }
}

/// Deduplicated file touched during a session (surfaced in the Changes tab).
final class SessionFileChange {
  const SessionFileChange({
    required this.path,
    required this.displayPath,
    required this.status,
    required this.kind,
    required this.addedLines,
    required this.removedLines,
    required this.hasDiff,
    this.latestToolCallId,
    this.isDeleted = false,
  });

  final String path;
  final String displayPath;
  final ToolCallStatus status;
  final String kind;
  final int addedLines;
  final int removedLines;
  final bool hasDiff;
  final String? latestToolCallId;
  final bool isDeleted;

  bool get isPending =>
      status == ToolCallStatus.pending || status == ToolCallStatus.inProgress;

  String get fileName {
    final base = p.posix.basename(normalizeAcpPath(path));
    return base.isNotEmpty ? base : displayPath;
  }
}

/// Aggregated plan step progress for the Title Bar pill and Plan tab.
final class PlanProgress {
  const PlanProgress({
    required this.completed,
    required this.inProgress,
    required this.total,
  });

  final int completed;
  final int inProgress;
  final int total;

  bool get isEmpty => total == 0;
  bool get isNotEmpty => total > 0;
  bool get hasActiveWork => inProgress > 0;
  double get fraction => total == 0 ? 0.0 : (completed / total).clamp(0.0, 1.0);
}

/// Pending permission request awaiting user approval/rejection.
final class PendingPermission {
  const PendingPermission({
    required this.request,
    required this.receivedAt,
    this.branchId,
    this.approvalId,
  });

  final PermissionRequest request;
  final DateTime receivedAt;
  final String? branchId;
  final String? approvalId;
}

/// Context window, compaction state, throughput, and cache-hit telemetry (`ADR 0004`, `ADR 0009`).
final class SessionUsage {
  const SessionUsage({
    this.contextUsed = 0,
    this.contextSize = 0,
    this.effectiveCompactLimit,
    this.costAmount,
    this.costCurrency,
    this.compactionInProgress = false,
    this.contextUsagePendingRefresh = false,
    this.lastTurnUsage,
    this.lastTurnTtftMs,
    this.lastTurnGenerationMs,
    this.liveTps,
    this.lastTurnTps,
    this.lastTurnCacheHitRatio,
    this.sessionCacheReadTokens = 0,
    this.sessionPromptTokens = 0,
    this.sessionCacheHitRatio,
  });

  final int contextUsed;
  final int contextSize;
  final int? effectiveCompactLimit;
  final double? costAmount;
  final String? costCurrency;
  final bool compactionInProgress;
  final bool contextUsagePendingRefresh;
  final TokenUsage? lastTurnUsage;
  final int? lastTurnTtftMs;
  final int? lastTurnGenerationMs;
  final double? liveTps;
  final double? lastTurnTps;
  final double? lastTurnCacheHitRatio;
  final int sessionCacheReadTokens;
  final int sessionPromptTokens;
  final double? sessionCacheHitRatio;

  /// Effective denominator for the context ring: prefers active compaction ceiling
  /// when configured/reported, falling back to raw model capacity.
  int get effectiveDenominator =>
      (effectiveCompactLimit != null && effectiveCompactLimit! > 0)
      ? effectiveCompactLimit!
      : contextSize;

  bool get hasEffectiveCompactLimit =>
      effectiveCompactLimit != null &&
      effectiveCompactLimit! > 0 &&
      (contextSize <= 0 || effectiveCompactLimit! < contextSize);

  bool get hasContextWindow => effectiveDenominator > 0;

  /// Normalized context utilization fraction (`0.0..1.0`), forced to `0.0`
  /// while awaiting fresh post-compaction occupancy (`ADR 0009 v2`).
  double get effectiveFraction =>
      (hasContextWindow && !contextUsagePendingRefresh)
      ? (contextUsed / effectiveDenominator).clamp(0.0, 1.0)
      : 0.0;

  /// Rounded percentage (`0..100`) paired with [effectiveFraction].
  int get effectivePercent => (effectiveFraction * 100).round();

  /// Unified short percentage badge (`"42%"` or `"--"` while pending refresh).
  String get formattedPercentLabel =>
      contextUsagePendingRefresh ? '--' : '$effectivePercent%';

  /// Active TPS to display: live streaming estimate when running, else settled last-turn TPS.
  double? get displayTps => liveTps ?? lastTurnTps;

  /// True when [displayTps] reflects an active live streaming estimate.
  bool get isLiveTpsEstimate => liveTps != null;

  /// Active cache hit ratio to display: prefers latest turn, falls back to cumulative session ratio.
  double? get displayCacheHitRatio =>
      lastTurnCacheHitRatio ?? sessionCacheHitRatio;

  Map<String, Object?> toJson() => <String, Object?>{
    'contextUsed': contextUsed,
    'contextSize': contextSize,
    if (effectiveCompactLimit != null)
      'effectiveCompactLimit': effectiveCompactLimit,
    if (costAmount != null) 'costAmount': costAmount,
    if (costCurrency != null) 'costCurrency': costCurrency,
    if (compactionInProgress) 'compactionInProgress': true,
    if (contextUsagePendingRefresh) 'contextUsagePendingRefresh': true,
    if (lastTurnUsage != null) 'lastTurnUsage': lastTurnUsage!.toJson(),
    if (lastTurnTtftMs != null) 'lastTurnTtftMs': lastTurnTtftMs,
    if (lastTurnGenerationMs != null)
      'lastTurnGenerationMs': lastTurnGenerationMs,
    if (liveTps != null) 'liveTps': liveTps,
    if (lastTurnTps != null) 'lastTurnTps': lastTurnTps,
    if (lastTurnCacheHitRatio != null)
      'lastTurnCacheHitRatio': lastTurnCacheHitRatio,
    if (sessionCacheReadTokens > 0)
      'sessionCacheReadTokens': sessionCacheReadTokens,
    if (sessionPromptTokens > 0) 'sessionPromptTokens': sessionPromptTokens,
    if (sessionCacheHitRatio != null)
      'sessionCacheHitRatio': sessionCacheHitRatio,
  };

  factory SessionUsage.fromJson(Map<String, Object?> json) {
    int? optInt(String k) => (json[k] as num?)?.toInt();
    double? optDouble(String k) => (json[k] as num?)?.toDouble();
    final lastRaw = json['lastTurnUsage'];
    return SessionUsage(
      contextUsed: optInt('contextUsed') ?? 0,
      contextSize: optInt('contextSize') ?? 0,
      effectiveCompactLimit: optInt('effectiveCompactLimit'),
      costAmount: optDouble('costAmount'),
      costCurrency: json['costCurrency'] as String?,
      compactionInProgress: json['compactionInProgress'] == true,
      contextUsagePendingRefresh: json['contextUsagePendingRefresh'] == true,
      lastTurnUsage: lastRaw is Map<Object?, Object?>
          ? TokenUsage.fromJson(lastRaw.cast<String, Object?>())
          : null,
      lastTurnTtftMs: optInt('lastTurnTtftMs'),
      lastTurnGenerationMs: optInt('lastTurnGenerationMs'),
      liveTps: optDouble('liveTps'),
      lastTurnTps: optDouble('lastTurnTps'),
      lastTurnCacheHitRatio: optDouble('lastTurnCacheHitRatio'),
      sessionCacheReadTokens: optInt('sessionCacheReadTokens') ?? 0,
      sessionPromptTokens: optInt('sessionPromptTokens') ?? 0,
      sessionCacheHitRatio: optDouble('sessionCacheHitRatio'),
    );
  }

  SessionUsage copyWith({
    int? contextUsed,
    int? contextSize,
    int? effectiveCompactLimit,
    bool clearEffectiveCompactLimit = false,
    double? costAmount,
    String? costCurrency,
    bool? compactionInProgress,
    bool? contextUsagePendingRefresh,
    TokenUsage? lastTurnUsage,
    int? lastTurnTtftMs,
    int? lastTurnGenerationMs,
    double? liveTps,
    bool clearLiveTps = false,
    double? lastTurnTps,
    double? lastTurnCacheHitRatio,
    int? sessionCacheReadTokens,
    int? sessionPromptTokens,
    double? sessionCacheHitRatio,
  }) => SessionUsage(
    contextUsed: contextUsed ?? this.contextUsed,
    contextSize: contextSize ?? this.contextSize,
    effectiveCompactLimit: clearEffectiveCompactLimit
        ? null
        : (effectiveCompactLimit ?? this.effectiveCompactLimit),
    costAmount: costAmount ?? this.costAmount,
    costCurrency: costCurrency ?? this.costCurrency,
    compactionInProgress: compactionInProgress ?? this.compactionInProgress,
    contextUsagePendingRefresh:
        contextUsagePendingRefresh ?? this.contextUsagePendingRefresh,
    lastTurnUsage: lastTurnUsage ?? this.lastTurnUsage,
    lastTurnTtftMs: lastTurnTtftMs ?? this.lastTurnTtftMs,
    lastTurnGenerationMs: lastTurnGenerationMs ?? this.lastTurnGenerationMs,
    liveTps: clearLiveTps ? null : (liveTps ?? this.liveTps),
    lastTurnTps: lastTurnTps ?? this.lastTurnTps,
    lastTurnCacheHitRatio: lastTurnCacheHitRatio ?? this.lastTurnCacheHitRatio,
    sessionCacheReadTokens:
        sessionCacheReadTokens ?? this.sessionCacheReadTokens,
    sessionPromptTokens: sessionPromptTokens ?? this.sessionPromptTokens,
    sessionCacheHitRatio: sessionCacheHitRatio ?? this.sessionCacheHitRatio,
  );
}

bool _stringListEquals(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Return / landing policy governing how a side branch merges back to `main` (ADR 0007).
enum BranchReturnPolicy {
  /// Single-turn direct auto-land onto canonical `main`.
  direct('direct'),

  /// Keep open as an isolated side branch for manual multi-branch comparison & adoption.
  manual('manual'),

  /// Agent works autonomously in the side branch and calls `polyglot_branch_return` when ready.
  agentDecided('agent_decided');

  const BranchReturnPolicy(this.wireValue);
  final String wireValue;

  static BranchReturnPolicy fromWire(
    String? raw, {
    BranchReturnPolicy fallback = BranchReturnPolicy.manual,
  }) => switch (raw?.trim().toLowerCase()) {
    'direct' => BranchReturnPolicy.direct,
    'manual' => BranchReturnPolicy.manual,
    'agent_decided' || 'agentdecided' => BranchReturnPolicy.agentDecided,
    _ => fallback,
  };

  static BranchReturnPolicy? tryFromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'direct' => BranchReturnPolicy.direct,
        'manual' => BranchReturnPolicy.manual,
        'agent_decided' || 'agentdecided' => BranchReturnPolicy.agentDecided,
        _ => null,
      };

  /// Normalized 2-mode UI policy (`direct` | `manual`), treating legacy
  /// `agentDecided` cleanly as `manual` (Side branches) while preserving
  /// wire enum backward compatibility (ADR 0007 v2 #9).
  BranchReturnPolicy get normalizedUiMode => this == BranchReturnPolicy.direct
      ? BranchReturnPolicy.direct
      : BranchReturnPolicy.manual;

  /// Whether this policy auto-lands single-turn replies directly onto `main`.
  bool get isDirectMode => this == BranchReturnPolicy.direct;

  /// Whether this policy keeps isolated side branches open (both `manual` and
  /// legacy `agentDecided`).
  bool get isSideBranchMode => !isDirectMode;
}

/// Actor that landed a side branch onto canonical `main` (ADR 0007).
enum BranchLandedBy {
  user('user'),
  agent('agent'),
  auto('auto');

  const BranchLandedBy(this.wireValue);
  final String wireValue;

  static BranchLandedBy? tryFromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'user' => BranchLandedBy.user,
        'agent' => BranchLandedBy.agent,
        'auto' => BranchLandedBy.auto,
        _ => null,
      };
}

/// Live turn execution status of a side branch (ADR 0007).
enum BranchTurnStatus {
  idle('idle'),
  running('running'),
  error('error');

  const BranchTurnStatus(this.wireValue);
  final String wireValue;

  static BranchTurnStatus? tryFromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'idle' => BranchTurnStatus.idle,
        'running' => BranchTurnStatus.running,
        'error' => BranchTurnStatus.error,
        _ => null,
      };
}

/// Lifecycle status of an attached side branch anchored to a mainline node (ADR 0007).
enum SideBranchStatus {
  active,
  landed,
  detached;

  static SideBranchStatus fromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'landed' => SideBranchStatus.landed,
        'detached' => SideBranchStatus.detached,
        _ => SideBranchStatus.active,
      };
}

/// Attached side branch anchored to a mainline entry (ADR 0007).
final class SideBranch {
  const SideBranch({
    required this.branchId,
    required this.anchorEntryId,
    required this.agentProfileId,
    this.status = SideBranchStatus.active,
    this.mainlineEpoch = 0,
    this.title,
    this.worktreePath,
    this.summaryEntryId,
    this.mergeGroupId,
    this.detachedAtEpoch,
    this.pinned = false,
    this.tags = const <String>[],
    this.returnPolicy,
    this.landedAt,
    this.landedBy,
    this.turnStatus,
    this.suppressedQuestionsCount = 0,
    this.hasUnlandedUpdates = false,
    required this.createdAt,
    this.updatedAt,
  });

  factory SideBranch.fromJson(Map<Object?, Object?> json) {
    final rawMergeGroup = (json['mergeGroupId'] as String?)?.trim();
    return SideBranch(
      branchId: (json['branchId'] as String?) ?? '',
      anchorEntryId: (json['anchorEntryId'] as String?) ?? '',
      agentProfileId: (json['agentProfileId'] as String?) ?? '',
      status: SideBranchStatus.fromWire(json['status'] as String?),
      mainlineEpoch: (json['mainlineEpoch'] as num?)?.toInt() ?? 0,
      title: json['title'] as String?,
      worktreePath: json['worktreePath'] as String?,
      summaryEntryId: json['summaryEntryId'] as String?,
      mergeGroupId: rawMergeGroup != null && rawMergeGroup.isNotEmpty
          ? rawMergeGroup
          : null,
      detachedAtEpoch: (json['detachedAtEpoch'] as num?)?.toInt(),
      pinned: json['pinned'] == true,
      tags: json['tags'] is List
          ? List<String>.unmodifiable(
              (json['tags']! as List).whereType<String>(),
            )
          : const <String>[],
      returnPolicy: BranchReturnPolicy.tryFromWire(
        json['returnPolicy'] as String?,
      ),
      landedAt: json['landedAt'] is String
          ? DateTime.tryParse(json['landedAt']! as String)
          : null,
      landedBy: BranchLandedBy.tryFromWire(json['landedBy'] as String?),
      turnStatus: BranchTurnStatus.tryFromWire(json['turnStatus'] as String?),
      suppressedQuestionsCount:
          (json['suppressedQuestionsCount'] as num?)?.toInt() ?? 0,
      hasUnlandedUpdates: json['hasUnlandedUpdates'] == true,
      createdAt:
          DateTime.tryParse((json['createdAt'] as String?) ?? '') ??
          DateTime.now().toUtc(),
      updatedAt: json['updatedAt'] is String
          ? DateTime.tryParse(json['updatedAt']! as String)
          : null,
    );
  }

  final String branchId;
  final String anchorEntryId;
  final String agentProfileId;
  final SideBranchStatus status;
  final int mainlineEpoch;
  final String? title;
  final String? worktreePath;
  final String? summaryEntryId;
  final String? mergeGroupId;
  final int? detachedAtEpoch;
  final bool pinned;
  final List<String> tags;
  final BranchReturnPolicy? returnPolicy;
  final DateTime? landedAt;
  final BranchLandedBy? landedBy;
  final BranchTurnStatus? turnStatus;
  final int suppressedQuestionsCount;
  final bool hasUnlandedUpdates;
  final DateTime createdAt;
  final DateTime? updatedAt;

  SideBranch copyWith({
    SideBranchStatus? status,
    int? mainlineEpoch,
    String? title,
    bool clearTitle = false,
    String? worktreePath,
    String? summaryEntryId,
    bool clearSummaryEntryId = false,
    String? mergeGroupId,
    bool clearMergeGroupId = false,
    int? detachedAtEpoch,
    bool clearDetachedAtEpoch = false,
    bool? pinned,
    List<String>? tags,
    BranchReturnPolicy? returnPolicy,
    DateTime? landedAt,
    bool clearLandedAt = false,
    BranchLandedBy? landedBy,
    bool clearLandedBy = false,
    BranchTurnStatus? turnStatus,
    int? suppressedQuestionsCount,
    bool? hasUnlandedUpdates,
    DateTime? updatedAt,
  }) => SideBranch(
    branchId: branchId,
    anchorEntryId: anchorEntryId,
    agentProfileId: agentProfileId,
    status: status ?? this.status,
    mainlineEpoch: mainlineEpoch ?? this.mainlineEpoch,
    title: clearTitle ? null : (title ?? this.title),
    worktreePath: worktreePath ?? this.worktreePath,
    summaryEntryId: clearSummaryEntryId
        ? null
        : (summaryEntryId ?? this.summaryEntryId),
    mergeGroupId: clearMergeGroupId
        ? null
        : (mergeGroupId ?? this.mergeGroupId),
    detachedAtEpoch: clearDetachedAtEpoch
        ? null
        : (detachedAtEpoch ?? this.detachedAtEpoch),
    pinned: pinned ?? this.pinned,
    tags: tags != null ? List<String>.unmodifiable(tags) : this.tags,
    returnPolicy: returnPolicy ?? this.returnPolicy,
    landedAt: clearLandedAt ? null : (landedAt ?? this.landedAt),
    landedBy: clearLandedBy ? null : (landedBy ?? this.landedBy),
    turnStatus: turnStatus ?? this.turnStatus,
    suppressedQuestionsCount:
        suppressedQuestionsCount ?? this.suppressedQuestionsCount,
    hasUnlandedUpdates: hasUnlandedUpdates ?? this.hasUnlandedUpdates,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'branchId': branchId,
    'anchorEntryId': anchorEntryId,
    'agentProfileId': agentProfileId,
    'status': status.name,
    'mainlineEpoch': mainlineEpoch,
    'title': ?title,
    'worktreePath': ?worktreePath,
    'summaryEntryId': ?summaryEntryId,
    if (mergeGroupId != null && mergeGroupId!.isNotEmpty)
      'mergeGroupId': mergeGroupId,
    'detachedAtEpoch': ?detachedAtEpoch,
    if (pinned) 'pinned': true,
    if (tags.isNotEmpty) 'tags': tags,
    if (returnPolicy != null) 'returnPolicy': returnPolicy!.wireValue,
    if (landedAt != null) 'landedAt': landedAt!.toUtc().toIso8601String(),
    if (landedBy != null) 'landedBy': landedBy!.wireValue,
    if (turnStatus != null) 'turnStatus': turnStatus!.wireValue,
    if (suppressedQuestionsCount > 0)
      'suppressedQuestionsCount': suppressedQuestionsCount,
    if (hasUnlandedUpdates) 'hasUnlandedUpdates': true,
    'createdAt': createdAt.toUtc().toIso8601String(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SideBranch &&
          branchId == other.branchId &&
          anchorEntryId == other.anchorEntryId &&
          agentProfileId == other.agentProfileId &&
          status == other.status &&
          mainlineEpoch == other.mainlineEpoch &&
          title == other.title &&
          worktreePath == other.worktreePath &&
          summaryEntryId == other.summaryEntryId &&
          mergeGroupId == other.mergeGroupId &&
          detachedAtEpoch == other.detachedAtEpoch &&
          pinned == other.pinned &&
          _stringListEquals(tags, other.tags) &&
          returnPolicy == other.returnPolicy &&
          landedAt == other.landedAt &&
          landedBy == other.landedBy &&
          turnStatus == other.turnStatus &&
          suppressedQuestionsCount == other.suppressedQuestionsCount &&
          hasUnlandedUpdates == other.hasUnlandedUpdates &&
          createdAt == other.createdAt &&
          updatedAt == other.updatedAt;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    branchId,
    anchorEntryId,
    agentProfileId,
    status,
    mainlineEpoch,
    title,
    worktreePath,
    summaryEntryId,
    mergeGroupId,
    detachedAtEpoch,
    pinned,
    Object.hashAll(tags),
    returnPolicy,
    landedAt,
    landedBy,
    turnStatus,
    suppressedQuestionsCount,
    hasUnlandedUpdates,
    createdAt,
    updatedAt,
  ]);
}

/// Lifecycle status of an epoch-scoped upstream ACP session handle (ADR 0007).
enum BranchHandleStatus {
  active,
  invalidated,
  disposed;

  static BranchHandleStatus fromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'invalidated' => BranchHandleStatus.invalidated,
        'disposed' => BranchHandleStatus.disposed,
        _ => BranchHandleStatus.active,
      };
}

/// Epoch-scoped upstream ACP handle bound to `(sessionId, branchId, agentProfileId, mainlineEpoch)`.
final class BranchHandle {
  const BranchHandle({
    required this.branchId,
    required this.agentProfileId,
    required this.acpSessionId,
    this.mainlineEpoch = 0,
    this.syncedEntryCount = 0,
    this.syncedUpToEntryId,
    this.status = BranchHandleStatus.active,
  });

  factory BranchHandle.fromJson(Map<Object?, Object?> json) => BranchHandle(
    branchId: (json['branchId'] as String?) ?? 'main',
    agentProfileId: (json['agentProfileId'] as String?) ?? '',
    mainlineEpoch: (json['mainlineEpoch'] as num?)?.toInt() ?? 0,
    acpSessionId: (json['acpSessionId'] as String?) ?? '',
    syncedEntryCount: (json['syncedEntryCount'] as num?)?.toInt() ?? 0,
    syncedUpToEntryId: json['syncedUpToEntryId'] as String?,
    status: BranchHandleStatus.fromWire(json['status'] as String?),
  );

  final String branchId;
  final String agentProfileId;
  final int mainlineEpoch;
  final String acpSessionId;
  final int syncedEntryCount;
  final String? syncedUpToEntryId;
  final BranchHandleStatus status;

  BranchHandle copyWith({
    int? syncedEntryCount,
    String? syncedUpToEntryId,
    BranchHandleStatus? status,
  }) => BranchHandle(
    branchId: branchId,
    agentProfileId: agentProfileId,
    mainlineEpoch: mainlineEpoch,
    acpSessionId: acpSessionId,
    syncedEntryCount: syncedEntryCount ?? this.syncedEntryCount,
    syncedUpToEntryId: syncedUpToEntryId ?? this.syncedUpToEntryId,
    status: status ?? this.status,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'branchId': branchId,
    'agentProfileId': agentProfileId,
    'mainlineEpoch': mainlineEpoch,
    'acpSessionId': acpSessionId,
    'syncedEntryCount': syncedEntryCount,
    'syncedUpToEntryId': ?syncedUpToEntryId,
    'status': status.name,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BranchHandle &&
          branchId == other.branchId &&
          agentProfileId == other.agentProfileId &&
          mainlineEpoch == other.mainlineEpoch &&
          acpSessionId == other.acpSessionId &&
          syncedEntryCount == other.syncedEntryCount &&
          syncedUpToEntryId == other.syncedUpToEntryId &&
          status == other.status;

  @override
  int get hashCode => Object.hash(
    branchId,
    agentProfileId,
    mainlineEpoch,
    acpSessionId,
    syncedEntryCount,
    syncedUpToEntryId,
    status,
  );
}

/// Reason a side branch entered terminal disposal (`session.branch.dispose`).
enum BranchDisposalReason {
  landed('landed'),
  pruned('pruned'),
  detached('detached'),
  summaryComplete('summary_complete');

  const BranchDisposalReason(this.wireValue);
  final String wireValue;
}

/// Result of upstream terminal disposal (`session/close` + `session/delete`).
enum BranchDisposalOutcome {
  deleted('deleted'),
  closedOnly('closed_only'),
  skippedUnsupported('skipped_unsupported'),
  failed('failed');

  const BranchDisposalOutcome(this.wireValue);
  final String wireValue;

  static BranchDisposalOutcome fromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'deleted' => BranchDisposalOutcome.deleted,
        'closed_only' => BranchDisposalOutcome.closedOnly,
        'failed' => BranchDisposalOutcome.failed,
        _ => BranchDisposalOutcome.skippedUnsupported,
      };
}

/// Target specification for spawning a side branch in `session.branch.broadcast` (ADR 0007 M2).
final class BranchTargetSpec {
  const BranchTargetSpec({
    required this.agentProfileId,
    this.title,
    this.worktreePath,
    this.bypassPermissions = false,
    this.configOverrides,
  });

  final String agentProfileId;
  final String? title;
  final String? worktreePath;
  final bool bypassPermissions;
  final Map<String, String>? configOverrides;

  Map<String, Object?> toJson() => <String, Object?>{
    'agentProfileId': agentProfileId,
    'title': ?title,
    'worktreePath': ?worktreePath,
    if (bypassPermissions) 'bypassPermissions': true,
    if (configOverrides != null && configOverrides!.isNotEmpty)
      'configOverrides': configOverrides,
  };
}

/// Compact summary index entry returned by `session.branch.peek` (ADR 0007 M2).
final class SideBranchSummaryIndex {
  const SideBranchSummaryIndex({
    required this.branchId,
    required this.agentProfileId,
    required this.status,
    required this.anchorEntryId,
    this.summaryEntryId,
    this.summaryPreview,
    this.turnStatus,
    this.messageCount,
  });

  factory SideBranchSummaryIndex.fromJson(Map<Object?, Object?> json) =>
      SideBranchSummaryIndex(
        branchId: (json['branchId'] as String?) ?? '',
        agentProfileId: (json['agentProfileId'] as String?) ?? '',
        status: SideBranchStatus.fromWire(json['status'] as String?),
        anchorEntryId: (json['anchorEntryId'] as String?) ?? '',
        summaryEntryId: json['summaryEntryId'] as String?,
        summaryPreview: json['summaryPreview'] as String?,
        turnStatus: BranchTurnStatus.tryFromWire(json['turnStatus'] as String?),
        messageCount: (json['messageCount'] as num?)?.toInt(),
      );

  final String branchId;
  final String agentProfileId;
  final SideBranchStatus status;
  final String anchorEntryId;
  final String? summaryEntryId;
  final String? summaryPreview;
  final BranchTurnStatus? turnStatus;
  final int? messageCount;

  Map<String, Object?> toJson() => <String, Object?>{
    'branchId': branchId,
    'agentProfileId': agentProfileId,
    'status': status.name,
    'anchorEntryId': anchorEntryId,
    'summaryEntryId': ?summaryEntryId,
    'summaryPreview': ?summaryPreview,
    if (turnStatus != null) 'turnStatus': turnStatus!.wireValue,
    if (messageCount != null) 'messageCount': messageCount,
  };
}

/// Result returned by `SessionController.landBranch` (ADR 0007 M2).
final class BranchLandOutcome {
  const BranchLandOutcome({
    required this.branchId,
    required this.summaryEntryId,
    required this.directInserted,
    required this.disposedUpstream,
    this.disposalDeferred = false,
    this.replacedExisting = false,
    this.mainlineEpoch,
    this.mergeGroupId,
    this.summarized = false,
  });

  final String branchId;
  final String summaryEntryId;
  final bool directInserted;
  final bool disposedUpstream;
  final bool disposalDeferred;
  final bool replacedExisting;
  final int? mainlineEpoch;
  final String? mergeGroupId;
  final bool summarized;
}

/// Result returned by `SessionController.landBranches` (`session.branch.land_batch`).
final class BranchLandBatchOutcome {
  const BranchLandBatchOutcome({
    required this.mainlineEpoch,
    required this.items,
    this.mergeGroupId,
  });

  final int mainlineEpoch;
  final List<BranchLandOutcome> items;
  final String? mergeGroupId;
}

/// Pull-on-demand mainline delta, sibling summary index, and optional sibling
/// peer-awareness transcript entries (`session.branch.peek`).
final class BranchPeekResult {
  const BranchPeekResult({
    required this.mainlineEpoch,
    required this.mainlineDelta,
    required this.siblingSummaries,
    this.peerEntries = const <TranscriptEntry>[],
  });

  final int mainlineEpoch;
  final List<TranscriptEntry> mainlineDelta;
  final List<SideBranchSummaryIndex> siblingSummaries;
  final List<TranscriptEntry> peerEntries;
}

/// Per-provider native ACP session affinity remembered within one Polyglot
/// thread so switching back and forth between providers (e.g. Antigravity ↔
/// Codex) natively resumes each provider's own ACP session and replays only
/// delta updates made by other providers in between.
final class ProviderSessionAffinity {
  const ProviderSessionAffinity({
    required this.acpSessionId,
    this.syncedEntryCount = 0,
    this.branchId,
    this.mainlineEpoch = 0,
    this.syncedUpToEntryId,
    this.invalidated = false,
  });

  final String acpSessionId;

  /// Number of entries in [SessionSnapshot.entries] that this provider's native
  /// ACP session has already seen.
  final int syncedEntryCount;
  final String? branchId;
  final int mainlineEpoch;
  final String? syncedUpToEntryId;
  final bool invalidated;

  /// Returns `true` when this affinity can safely resume on [currentEpoch].
  bool isValidForEpoch(int currentEpoch) =>
      !invalidated && mainlineEpoch == currentEpoch;

  ProviderSessionAffinity copyWith({
    String? acpSessionId,
    int? syncedEntryCount,
    String? branchId,
    int? mainlineEpoch,
    String? syncedUpToEntryId,
    bool? invalidated,
  }) => ProviderSessionAffinity(
    acpSessionId: acpSessionId ?? this.acpSessionId,
    syncedEntryCount: syncedEntryCount ?? this.syncedEntryCount,
    branchId: branchId ?? this.branchId,
    mainlineEpoch: mainlineEpoch ?? this.mainlineEpoch,
    syncedUpToEntryId: syncedUpToEntryId ?? this.syncedUpToEntryId,
    invalidated: invalidated ?? this.invalidated,
  );
}

/// Why a session's FIFO prompt queue is currently paused rather than auto-draining.
enum PromptQueuePauseReason {
  none,
  cancelled,
  error,
  pendingPermission,
  pendingQuestion,
  restored,
  manual;

  String get displayLabel => switch (this) {
    PromptQueuePauseReason.none => '',
    PromptQueuePauseReason.cancelled => 'Turn cancelled',
    PromptQueuePauseReason.error => 'Turn failed',
    PromptQueuePauseReason.pendingPermission => 'Awaiting approval',
    PromptQueuePauseReason.pendingQuestion => 'Awaiting answer',
    PromptQueuePauseReason.restored => 'Restored',
    PromptQueuePauseReason.manual => 'Paused',
  };
}

/// Mid-turn steering phase synchronized from Rust `AcpdEngine` (ADR-0002).
enum SteerPhase {
  idle,
  awaitingToolBoundary,
  cancelling;

  static SteerPhase fromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'awaiting_tool_boundary' ||
        'awaitingtoolboundary' => SteerPhase.awaitingToolBoundary,
        'cancelling' => SteerPhase.cancelling,
        _ => SteerPhase.idle,
      };
}

/// Detached background / scheduled / monitoring task kind tracked outside
/// foreground turn settlement (ADR-0002).
enum BackgroundTaskKind {
  timer,
  cron,
  daemon,
  monitor,
  subagent,
  terminal,
  toolCall,
  other;

  static BackgroundTaskKind fromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'timer' => BackgroundTaskKind.timer,
        'cron' => BackgroundTaskKind.cron,
        'daemon' => BackgroundTaskKind.daemon,
        'monitor' => BackgroundTaskKind.monitor,
        'subagent' => BackgroundTaskKind.subagent,
        'terminal' => BackgroundTaskKind.terminal,
        'tool_call' || 'toolcall' => BackgroundTaskKind.toolCall,
        _ => BackgroundTaskKind.other,
      };
}

/// Detached background / scheduled / monitoring task projected from `acpd-core`.
final class BackgroundTaskItem {
  const BackgroundTaskItem({
    required this.id,
    required this.title,
    this.toolCallId,
    this.kind = BackgroundTaskKind.other,
    this.status = 'running',
    this.startedAt,
    this.detail,
  });

  final String id;
  final String? toolCallId;
  final String title;
  final BackgroundTaskKind kind;
  final String status;
  final DateTime? startedAt;
  final String? detail;

  bool get isRunning => status == 'running';
}

/// Immutable prompt staged in a session's non-blocking FIFO queue while an
/// active turn is running (M4-I / ADR-0002).
final class QueuedPromptItem {
  const QueuedPromptItem({
    required this.id,
    required this.text,
    required this.createdAt,
    this.attachments = const [],
    this.workflowModeName,
    this.sourceSessionId,
    this.sourceSessionTitle,
    this.delegationChain = const [],
    this.isChildCompletionNotification = false,
    this.configOverrides = const <String, String>{},
    this.restoreConfigAfterTurn = const <String, String>{},
    this.turnMeta,
  });

  factory QueuedPromptItem.fromJson(Map<String, Object?> json) {
    final rawAtts = json['attachments'];
    final attachments = rawAtts is List<Object?>
        ? rawAtts
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => ComposerAttachment.fromJson(m.cast<String, Object?>()),
              )
              .toList(growable: false)
        : const <ComposerAttachment>[];
    final createdMs = json['createdAtMs'];
    final createdIso = json['createdAt'];
    final parsedCreated = createdMs is int
        ? DateTime.fromMillisecondsSinceEpoch(createdMs)
        : (createdIso is String ? DateTime.tryParse(createdIso) : null) ??
              DateTime.now();
    final wf = (json['workflowModeName'] as String?)?.trim();
    final srcId = (json['sourceSessionId'] as String?)?.trim();
    final srcTitle = (json['sourceSessionTitle'] as String?)?.trim();
    final rawChain = json['delegationChain'];
    final chain = rawChain is List<Object?>
        ? rawChain
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    final configOverrides = _parseStringMap(json['configOverrides']);
    final restoreConfig = _parseStringMap(json['restoreConfigAfterTurn']);
    return QueuedPromptItem(
      id:
          (json['id'] as String?) ??
          'q-${DateTime.now().microsecondsSinceEpoch}',
      text: (json['text'] as String?) ?? '',
      createdAt: parsedCreated,
      attachments: List<ComposerAttachment>.unmodifiable(attachments),
      workflowModeName: wf != null && wf.isNotEmpty ? wf : null,
      sourceSessionId: srcId != null && srcId.isNotEmpty ? srcId : null,
      sourceSessionTitle: srcTitle != null && srcTitle.isNotEmpty
          ? srcTitle
          : null,
      delegationChain: List<String>.unmodifiable(chain),
      isChildCompletionNotification:
          json['isChildCompletionNotification'] == true,
      configOverrides: Map<String, String>.unmodifiable(configOverrides),
      restoreConfigAfterTurn: Map<String, String>.unmodifiable(restoreConfig),
      turnMeta: HostTurnMeta.tryFromJson(json['turnMeta']),
    );
  }

  static Map<String, String> _parseStringMap(Object? raw) {
    if (raw is! Map) return const <String, String>{};
    final out = <String, String>{};
    for (final entry in raw.entries) {
      final k = entry.key?.toString().trim() ?? '';
      final v = entry.value?.toString() ?? '';
      if (k.isNotEmpty && v.isNotEmpty) {
        out[k] = v;
      }
    }
    return out;
  }

  final String id;
  final String text;
  final List<ComposerAttachment> attachments;

  /// Optional composer workflow mode pill name (e.g. `goal`, `plan`, `browser`).
  final String? workflowModeName;
  final DateTime createdAt;
  final String? sourceSessionId;
  final String? sourceSessionTitle;
  final List<String> delegationChain;

  /// `true` when engine-enqueued as a synthetic child-session completion wakeup
  /// so cold hydration preserves `suppress_user_entry` and anti-loop guards.
  final bool isChildCompletionNotification;

  /// Per-prompt ACP config snapshot (`model`, `thought_level`, `mode`, etc.)
  /// captured at submit time and applied cleanly at turn boundaries (ADR-0002).
  final Map<String, String> configOverrides;

  /// Optional config values restored after this single turn finishes (e.g. `/plan`).
  final Map<String, String> restoreConfigAfterTurn;

  /// Optional ADR 0019 host maintenance turn metadata carried with this queued prompt.
  final HostTurnMeta? turnMeta;

  bool get isCrossSessionDispatched =>
      (sourceSessionId != null && sourceSessionId!.isNotEmpty) ||
      (sourceSessionTitle != null && sourceSessionTitle!.isNotEmpty);

  /// Full prompt string dispatched to `SessionController.sendPrompt`.
  String get effectiveWireText {
    final trimmed = text.trim();
    final mode = workflowModeName?.trim();
    if (mode == null || mode.isEmpty) return trimmed;
    final prefix = '/$mode';
    if (trimmed.toLowerCase() == prefix ||
        trimmed.toLowerCase().startsWith('$prefix ')) {
      return trimmed;
    }
    return trimmed.isEmpty ? prefix : '$prefix $trimmed';
  }

  QueuedPromptItem copyWith({
    String? text,
    List<ComposerAttachment>? attachments,
    String? workflowModeName,
    bool clearWorkflowMode = false,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String>? delegationChain,
    bool? isChildCompletionNotification,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    HostTurnMeta? turnMeta,
    bool clearTurnMeta = false,
  }) => QueuedPromptItem(
    id: id,
    text: text ?? this.text,
    createdAt: createdAt,
    attachments: attachments ?? this.attachments,
    workflowModeName: clearWorkflowMode
        ? null
        : (workflowModeName ?? this.workflowModeName),
    sourceSessionId: sourceSessionId ?? this.sourceSessionId,
    sourceSessionTitle: sourceSessionTitle ?? this.sourceSessionTitle,
    delegationChain: delegationChain ?? this.delegationChain,
    isChildCompletionNotification:
        isChildCompletionNotification ?? this.isChildCompletionNotification,
    configOverrides: configOverrides ?? this.configOverrides,
    restoreConfigAfterTurn:
        restoreConfigAfterTurn ?? this.restoreConfigAfterTurn,
    turnMeta: clearTurnMeta ? null : (turnMeta ?? this.turnMeta),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'text': text,
    'attachments': attachments.map((a) => a.toJson()).toList(growable: false),
    'workflowModeName': ?workflowModeName,
    'sourceSessionId': ?sourceSessionId,
    'sourceSessionTitle': ?sourceSessionTitle,
    if (delegationChain.isNotEmpty) 'delegationChain': delegationChain,
    if (isChildCompletionNotification) 'isChildCompletionNotification': true,
    if (configOverrides.isNotEmpty) 'configOverrides': configOverrides,
    if (restoreConfigAfterTurn.isNotEmpty)
      'restoreConfigAfterTurn': restoreConfigAfterTurn,
    if (turnMeta != null) 'turnMeta': turnMeta!.toJson(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'createdAtMs': createdAt.millisecondsSinceEpoch,
  };
}

/// Complete immutable snapshot of one Polyglot session.
final class SessionSnapshot {
  const SessionSnapshot({
    required this.id,
    required this.agentProfileId,
    required this.workspacePath,
    this.acpSessionId,
    this.providerSessions = const <String, ProviderSessionAffinity>{},
    this.mainlineEpoch = 0,
    this.sideBranches = const <SideBranch>[],
    this.branchHandles = const <BranchHandle>[],
    this.subagents = const <SubagentRecord>[],
    this.title,
    this.isTitleCustom = false,
    this.status = SessionStatus.idle,
    this.activityState = AgentActivityState.idle,
    this.entries = const [],
    this.models,
    this.modes,
    this.bypassPermissions = false,
    this.configOptions = const [],
    this.availableCommands = const [],
    this.plan = const [],
    this.activeGoal,
    this.usage = const SessionUsage(),
    this.pendingPermission,
    this.pendingQuestion,
    this.lastStopReason,
    this.error,
    this.recoveryNotice,
    this.isColdRestored = false,
    this.entriesLoaded = true,
    this.persistedEntryCount = 0,
    this.hasMoreBefore = false,
    this.oldestLoadedSeq,
    this.totalEntryCount,
    this.loadingMoreBefore = false,
    this.loadMoreError,
    this.pinned = false,
    this.parentSessionId,
    this.participatingAgentIds = const [],
    this.activeTierLabel,
    this.deletedFilePaths = const <String>{},
    this.queuedPrompts = const [],
    this.isQueuePaused = false,
    this.queuePauseReason = PromptQueuePauseReason.none,
    this.steerPhase = SteerPhase.idle,
    this.steerBuffer = const [],
    this.backgroundTasks = const [],
    this.remoteCatalog,
    this.createdAt,
    this.updatedAt,
  });

  /// Universal Polyglot client-side approval level that auto-approves all
  /// incoming ACP `session/request_permission` requests (edits, shell commands,
  /// MCP / Computer Use actions) while keeping Polyglot's OS kill-switch,
  /// mouse-move auto-pause, and protected-apps boundary active.
  static const String bypassPermissionsModeId = 'bypass-permissions';
  static const String bypassPermissionsModeLabel = 'Bypass permissions';

  final String id;
  final String agentProfileId;
  final String workspacePath;

  /// Whether this session is attached to a project folder (`false` for folderless chat).
  bool get hasWorkspace => workspacePath.trim().isNotEmpty;
  final String? acpSessionId;
  final Map<String, ProviderSessionAffinity> providerSessions;
  final int mainlineEpoch;
  final List<SideBranch> sideBranches;
  final List<BranchHandle> branchHandles;

  /// In-provider subagents tracked for this session (`PLG-24` / `PLG-25`).
  final List<SubagentRecord> subagents;
  final String? title;

  /// Active non-detached mainline entries (excluding side-branch, subagent,
  /// and reset-detached entries).
  List<TranscriptEntry> get activeMainlineEntries => entries
      .where((e) => !e.detached && e.branchId == null && e.subagentId == null)
      .toList(growable: false);

  /// Active non-detached entries belonging to [subagentId].
  List<TranscriptEntry> entriesForSubagent(String subagentId) => entries
      .where((e) => !e.detached && e.subagentId == subagentId)
      .toList(growable: false);

  /// Currently running subagents in this session.
  List<SubagentRecord> get activeSubagents =>
      subagents.where((s) => s.status.isRunning).toList(growable: false);

  /// `true` only when [title] was explicitly chosen by the user (manual rename
  /// or explicit non-placeholder `initialTitle`), `false` for Agent-generated
  /// auto-titles (`title_update`) so hydration never locks out future updates.
  final bool isTitleCustom;

  /// Canonical cross-client placeholder title check matching `acpd-core` and
  /// `polyglot-web`.
  static bool isPlaceholderTitle(String? title) {
    final trimmed = title?.trim() ?? '';
    if (trimmed.isEmpty) return true;
    final lower = trimmed.toLowerCase();
    return lower == 'new session' ||
        lower == 'new desktop session' ||
        lower == 'new conversation' ||
        lower == 'untitled' ||
        lower == 'untitled session' ||
        lower == 'session' ||
        lower == '新建会话';
  }

  /// Derives a clean single-line fallback title from a user prompt body.
  static String? deriveFallbackTitle(String text) {
    for (final rawLine in text.split(_lineBreakRe)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final lower = line.toLowerCase();
      if (lower.contains('<polyglot_') ||
          lower.contains('previous conversation summary') ||
          lower.contains('updates since your last turn') ||
          isPlaceholderTitle(line)) {
        return null;
      }
      return line.length <= 72 ? line : '${line.substring(0, 72)}…';
    }
    return null;
  }

  final SessionStatus status;
  final AgentActivityState activityState;
  final List<TranscriptEntry> entries;
  final SessionModels? models;
  final SessionModes? modes;
  final bool bypassPermissions;
  final List<ConfigOption> configOptions;
  final List<AvailableCommand> availableCommands;
  final List<PlanEntry> plan;
  final GoalSnapshot? activeGoal;
  final SessionUsage usage;
  final PendingPermission? pendingPermission;
  final PendingQuestionPrompt? pendingQuestion;
  final StopReason? lastStopReason;
  final AgentError? error;

  /// Transient calm status banner shown during automatic crash recovery.
  final String? recoveryNotice;
  final bool isColdRestored;

  /// Whether [entries] have been hydrated from SQLite (`false` for cold
  /// header-only summaries loaded at startup until first opened).
  final bool entriesLoaded;

  /// Persisted entry count reported by SQLite when [entriesLoaded] is `false`.
  final int persistedEntryCount;

  /// Whether older transcript entries exist before `entries.first` (either in
  /// local SQLite or on the remote Host node) and can be loaded via pagination.
  final bool hasMoreBefore;

  /// Sequence cursor of the oldest currently loaded entry (`beforeSeq` for the
  /// next `loadOlderEntries()` page request).
  final int? oldestLoadedSeq;

  /// Total entry count known across the entire conversation (loaded + unloaded).
  final int? totalEntryCount;

  /// Whether an older history page request is currently in flight.
  final bool loadingMoreBefore;

  /// Non-null error message if the last `loadOlderEntries()` request failed.
  final String? loadMoreError;
  final bool pinned;
  final String? parentSessionId;
  final List<String> participatingAgentIds;
  final String? activeTierLabel;
  final Set<String> deletedFilePaths;
  final List<QueuedPromptItem> queuedPrompts;
  final bool isQueuePaused;
  final PromptQueuePauseReason queuePauseReason;
  final SteerPhase steerPhase;
  final List<QueuedPromptItem> steerBuffer;
  final List<BackgroundTaskItem> backgroundTasks;
  final RemoteSessionCatalogOverlay? remoteCatalog;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get hasQueuedPrompts => queuedPrompts.isNotEmpty;
  int get queuedPromptCount => queuedPrompts.length;
  bool get hasPendingSteer =>
      steerPhase != SteerPhase.idle || steerBuffer.isNotEmpty;
  List<BackgroundTaskItem> get activeBackgroundTasks =>
      backgroundTasks.where((t) => t.isRunning).toList(growable: false);

  /// Ordered unique provider IDs that have participated in this thread.
  List<String> get effectiveParticipatingAgentIds {
    final result = <String>[];
    for (final aid in participatingAgentIds) {
      if (aid.isNotEmpty && !result.contains(aid)) result.add(aid);
    }
    if (agentProfileId.isNotEmpty && !result.contains(agentProfileId)) {
      result.add(agentProfileId);
    }
    return List<String>.unmodifiable(result);
  }

  bool get isConnected => acpSessionId != null && !isColdRestored;
  bool get isBusy =>
      status == SessionStatus.connecting ||
      status == SessionStatus.running ||
      status == SessionStatus.needsPermission;

  /// Returns the modern ACP `model` config option if offered by the agent.
  ConfigOption? get modelConfigOption =>
      AgentAdapter.findOptionForSlot(configOptions, AgentConfigSlot.model);

  /// Returns the modern ACP `thought_level` config option if offered.
  ConfigOption? get thoughtLevelConfigOption => AgentAdapter.findOptionForSlot(
    configOptions,
    AgentConfigSlot.thoughtLevel,
  );

  /// Returns the ACP `speed` (`fast-mode`) config option if offered (Codex).
  ConfigOption? get speedConfigOption =>
      AgentAdapter.findOptionForSlot(configOptions, AgentConfigSlot.speed);

  /// Returns the modern ACP `mode` config option if offered.
  ConfigOption? get modeConfigOption =>
      AgentAdapter.findOptionForSlot(configOptions, AgentConfigSlot.mode);

  /// Returns the ACP `collaboration_mode` option if offered (Codex Plan mode).
  ConfigOption? get collaborationModeConfigOption =>
      AgentAdapter.findOptionForSlot(
        configOptions,
        AgentConfigSlot.collaborationMode,
      );

  /// Whether fast/priority speed mode is currently active (e.g. Codex `fast-mode`).
  bool get isFastModeEnabled {
    final opt = speedConfigOption;
    if (opt == null) return false;
    final val = opt.currentValue.toLowerCase().trim();
    return val == 'on' || val == 'true' || val == 'fast' || val == 'enabled';
  }

  /// Whether Codex's separate `collaboration_mode` is switched to `Plan`.
  bool get isCollaborationPlanEnabled {
    final opt = collaborationModeConfigOption;
    if (opt == null) return false;
    return opt.currentValue.toLowerCase().contains('plan');
  }

  static final Expando<String> _displayTitleMemo = Expando<String>(
    'SessionSnapshot.displayTitle',
  );
  static final Expando<List<SessionDiffEntry>> _allDiffsMemo =
      Expando<List<SessionDiffEntry>>('SessionSnapshot.allDiffs');
  static final Expando<List<SessionFileChange>> _touchedFilesMemo =
      Expando<List<SessionFileChange>>('SessionSnapshot.touchedFiles');
  static final Expando<List<SessionDiffEntry>> _consolidatedDiffsMemo =
      Expando<List<SessionDiffEntry>>('SessionSnapshot.consolidatedDiffs');
  static final Expando<bool> _isMultiModelThreadMemo = Expando<bool>(
    'SessionSnapshot.isMultiModelThread',
  );

  /// Whether this session contains contributions from more than one provider
  /// or model (memoized per snapshot so `TranscriptView` never rescans 10k
  /// entries on scroll).
  bool get isMultiModelThread {
    final cached = _isMultiModelThreadMemo[this];
    if (cached != null) return cached;
    String? firstAgentId;
    String? firstModelId;
    var multi = false;
    for (final entry in activeMainlineEntries) {
      if (entry is ProviderHandoffEntry) {
        multi = true;
        break;
      }
      if (entry is AssistantMessageEntry && entry.agentId != null) {
        if (firstAgentId == null) {
          firstAgentId = entry.agentId;
          firstModelId = entry.modelId;
        } else if (entry.agentId != firstAgentId ||
            (entry.modelId != null &&
                firstModelId != null &&
                entry.modelId != firstModelId)) {
          multi = true;
          break;
        }
      }
    }
    return _isMultiModelThreadMemo[this] = multi;
  }

  /// Clean display title for lists, search hits, and Markdown exports.
  String get displayTitle {
    final cached = _displayTitleMemo[this];
    if (cached != null) return cached;
    final trimmed = title?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      return _displayTitleMemo[this] = trimmed;
    }
    for (final entry in activeMainlineEntries) {
      if (entry is UserPromptEntry && entry.turnMeta?.isHost != true) {
        final firstLine = entry.text.trim().split(_lineBreakRe).first.trim();
        if (firstLine.isNotEmpty) {
          final computed = firstLine.length <= 72
              ? firstLine
              : '${firstLine.substring(0, 72)}…';
          return _displayTitleMemo[this] = computed;
        }
      }
    }
    return _displayTitleMemo[this] = 'Untitled session';
  }

  /// Active model value ID if known.
  String? get currentModelId {
    final opt = modelConfigOption;
    if (opt != null && opt.currentValue.isNotEmpty) return opt.currentValue;
    return models?.currentModelId;
  }

  /// Builds a concise structured handoff prompt for cross-provider relay,
  /// `Fork & Review`, or Tier-3 cold restart fallback when native ACP resume is
  /// unavailable or expired.
  ///
  /// When [fromEntryIndex] > 0 (`isDelta: true`), only turns and diffs added
  /// after that watermark are included so a natively resumed provider receives
  /// strictly the updates made while another provider was active.
  String buildHandoffContext({
    bool includeSummary = true,
    bool includeDiffs = true,
    bool includeTerminalOutput = false,
    int maxTurns = 12,
    int fromEntryIndex = 0,
    bool isDelta = false,
  }) {
    final start = fromEntryIndex.clamp(0, entries.length);
    final scopedEntries = start > 0 ? entries.sublist(start) : entries;
    final buf = StringBuffer();
    if (includeSummary) {
      // Collect dialogue entries separately from tool summaries so verbose tool
      // activity can never evict prior user/assistant conversation turns.
      final chronological = <({bool isDialogue, String line})>[];
      for (final entry in scopedEntries) {
        if (entry.detached || entry.branchId != null || entry.subagentId != null) {
          continue;
        }
        switch (entry) {
          case UserPromptEntry(:final text):
            chronological.add((
              isDialogue: true,
              line: 'User: ${_truncateText(text, 1200)}',
            ));
          case AssistantMessageEntry(:final text, :final modelLabel):
            final who = modelLabel != null && modelLabel.isNotEmpty
                ? 'Assistant ($modelLabel)'
                : 'Assistant';
            chronological.add((
              isDialogue: true,
              line: '$who: ${_truncateText(text, 1600)}',
            ));
          case ToolCallEntry(:final title, :final status, :final outputText):
            final toolBuf = StringBuffer('Tool [${status.wireValue}]: $title');
            if (includeTerminalOutput &&
                outputText != null &&
                outputText.trim().isNotEmpty) {
              toolBuf.write('\n  Output: ${_truncateText(outputText, 240)}');
            }
            chronological.add((isDialogue: false, line: toolBuf.toString()));
          case LocalShellEntry(
            :final command,
            :final exitCode,
            :final sharedWithAgent,
            :final combinedOutput,
          ):
            if (!sharedWithAgent) break;
            final shBuf = StringBuffer(
              'User shell [exit ${exitCode ?? '?'}]: \$ $command',
            );
            if (includeTerminalOutput && combinedOutput.isNotEmpty) {
              shBuf.write('\n  Output: ${_truncateText(combinedOutput, 240)}');
            }
            chronological.add((isDialogue: false, line: shBuf.toString()));
          case ChildCompletionEntry(
            :final childSessionId,
            :final childTitle,
            :final sourceNodeId,
            :final status,
            :final summary,
            :final error,
          ):
            final label = (childTitle != null && childTitle.trim().isNotEmpty)
                ? childTitle.trim()
                : childSessionId;
            final ccBuf = StringBuffer(
              'Child session [$label ($sourceNodeId) ${status.wireValue}]',
            );
            final detail = (error != null && error.trim().isNotEmpty)
                ? error.trim()
                : (summary?.trim() ?? '');
            if (detail.isNotEmpty) {
              ccBuf.write('\n  ${_truncateText(detail, 240)}');
            }
            chronological.add((isDialogue: false, line: ccBuf.toString()));
          case ThoughtEntry() || ProviderHandoffEntry() || CompactionEntry():
            break;
        }
      }

      final dialogueQuota = maxTurns * 2;
      const toolQuota = 8;
      var dialogueKept = 0;
      var toolKept = 0;
      final keptReversed = <String>[];
      for (var i = chronological.length - 1; i >= 0; i--) {
        final item = chronological[i];
        if (item.isDialogue) {
          if (dialogueKept < dialogueQuota) {
            keptReversed.add(item.line);
            dialogueKept++;
          }
        } else if (toolKept < toolQuota) {
          keptReversed.add(item.line);
          toolKept++;
        }
      }
      final recent = keptReversed.reversed.toList(growable: false);
      if (recent.isNotEmpty) {
        buf.writeln(
          isDelta
              ? '## Updates Since Your Last Turn (via Other Provider)'
              : '## Previous Conversation Summary',
        );
        for (final line in recent) {
          buf.writeln('- $line');
        }
        buf.writeln();
      }
    }

    if (includeDiffs) {
      final diffs = start > 0 ? diffsSince(start) : allDiffs;
      if (diffs.isNotEmpty) {
        buf.writeln('## Modified Files & Diffs (${diffs.length})');
        for (final diff in diffs.take(8)) {
          buf.writeln(
            '### ${diff.displayPath} (+${diff.addedLines} -${diff.removedLines})',
          );
          if (diff.oldText != null && diff.oldText!.isNotEmpty) {
            buf.writeln(
              'Before:\n```\n${_truncateText(diff.oldText!, 600)}\n```',
            );
          }
          buf.writeln('After:\n```\n${_truncateText(diff.newText, 800)}\n```');
        }
        buf.writeln();
      }
    }
    return buf.toString().trim();
  }

  /// Diffs introduced at or after [fromEntryIndex] in active mainline [entries].
  List<SessionDiffEntry> diffsSince(int fromEntryIndex) {
    final start = fromEntryIndex.clamp(0, entries.length);
    final result = <SessionDiffEntry>[];
    for (var idx = start; idx < entries.length; idx++) {
      final entry = entries[idx];
      if (entry.detached || entry.branchId != null) continue;
      if (entry is! ToolCallEntry || entry.diffs.isEmpty) continue;
      for (var i = 0; i < entry.diffs.length; i++) {
        final d = entry.diffs[i];
        final norm = normalizeAcpPath(d.path);
        final (added, removed) = countDiffLineDelta(d.oldText, d.newText);
        result.add(
          SessionDiffEntry(
            id: '${entry.toolCallId}-diff-$i',
            toolCallId: entry.toolCallId,
            path: norm,
            displayPath: displayRelativePath(norm, workspacePath),
            oldText: d.oldText,
            newText: d.newText,
            status: entry.status,
            addedLines: added,
            removedLines: removed,
          ),
        );
      }
    }
    return List<SessionDiffEntry>.unmodifiable(result);
  }

  static String _truncateText(String input, int maxChars) {
    final clean = input.trim();
    if (clean.length <= maxChars) return clean;
    return '${clean.substring(0, maxChars)}…';
  }

  /// Display label for the currently active model (for the composer chip).
  String? get currentModelLabel {
    final opt = modelConfigOption;
    if (opt != null && opt.currentValue.isNotEmpty) {
      return opt.currentLabel;
    }
    final legacyModels = models;
    if (legacyModels != null) {
      for (final model in legacyModels.availableModels) {
        if (model.modelId == legacyModels.currentModelId) {
          return model.name;
        }
      }
      return legacyModels.currentModelId;
    }
    return null;
  }

  /// Display label for the active thinking effort level, if offered.
  String? get currentThoughtLevelLabel {
    final opt = thoughtLevelConfigOption;
    if (opt == null || opt.options.isEmpty) return null;
    return opt.currentLabel;
  }

  /// Active execution mode ID (`default`, `plan`, `auto`, `accept-edits`,
  /// `bypass-permissions`, ...).
  String? get currentModeId {
    if (bypassPermissions) return bypassPermissionsModeId;
    final opt = modeConfigOption;
    if (opt != null && opt.currentValue.isNotEmpty) {
      return opt.currentValue;
    }
    return modes?.currentModeId;
  }

  /// Display label for the active execution mode, if offered.
  String? get currentModeLabel {
    if (bypassPermissions) return bypassPermissionsModeLabel;
    final opt = modeConfigOption;
    if (opt != null && opt.currentValue.isNotEmpty) {
      return opt.currentLabel;
    }
    final legacy = modes;
    if (legacy != null) {
      for (final mode in legacy.availableModes) {
        if (mode.id == legacy.currentModeId) return mode.name;
      }
      return legacy.currentModeId;
    }
    return null;
  }

  /// Unified selectable modes list (modern `configOptions` preferred over legacy).
  List<ModeInfo> get availableModes {
    final opt = modeConfigOption;
    if (opt != null && opt.options.isNotEmpty) {
      return [
        for (final choice in opt.options)
          ModeInfo(
            id: choice.value,
            name: choice.name,
            description: choice.description,
          ),
      ];
    }
    return modes?.availableModes ?? const [];
  }

  /// Summary progress of [plan] entries for the Title Bar pill & Plan tab.
  PlanProgress get planProgress {
    var completed = 0;
    var inProgress = 0;
    for (final entry in plan) {
      if (entry.status == 'completed' || entry.status == 'done') {
        completed++;
      } else if (entry.status == 'in_progress') {
        inProgress++;
      }
    }
    return PlanProgress(
      completed: completed,
      inProgress: inProgress,
      total: plan.length,
    );
  }

  /// All file diffs across tool calls and any pending permission request.
  List<SessionDiffEntry> get allDiffs {
    final cached = _allDiffsMemo[this];
    if (cached != null) return cached;
    final result = <SessionDiffEntry>[];
    final seenToolCalls = <String>{};
    for (final entry in entries) {
      if (entry.detached || entry.branchId != null) continue;
      if (entry is! ToolCallEntry) continue;
      final diffs = entry.diffs;
      if (diffs.isEmpty) continue;
      seenToolCalls.add(entry.toolCallId);
      for (var i = 0; i < diffs.length; i++) {
        final d = diffs[i];
        final norm = normalizeAcpPath(d.path);
        final (added, removed) = countDiffLineDelta(d.oldText, d.newText);
        result.add(
          SessionDiffEntry(
            id: '${entry.toolCallId}-diff-$i',
            toolCallId: entry.toolCallId,
            path: norm,
            displayPath: displayRelativePath(norm, workspacePath),
            oldText: d.oldText,
            newText: d.newText,
            status: entry.status,
            addedLines: added,
            removedLines: removed,
          ),
        );
      }
    }

    // Also include pending permission diffs if not yet present in tool calls.
    final pending = pendingPermission?.request;
    if (pending != null) {
      final tcId = pending.toolCallId ?? 'pending-permission';
      if (!seenToolCalls.contains(tcId)) {
        final pDiffs = pending.diffs;
        for (var i = 0; i < pDiffs.length; i++) {
          final d = pDiffs[i];
          final norm = normalizeAcpPath(d.path);
          final (added, removed) = countDiffLineDelta(d.oldText, d.newText);
          result.add(
            SessionDiffEntry(
              id: '$tcId-diff-$i',
              toolCallId: tcId,
              path: norm,
              displayPath: displayRelativePath(norm, workspacePath),
              oldText: d.oldText,
              newText: d.newText,
              status: ToolCallStatus.pending,
              addedLines: added,
              removedLines: removed,
            ),
          );
        }
      }
    }
    return _allDiffsMemo[this] = List<SessionDiffEntry>.unmodifiable(result);
  }

  static bool _isAbsoluteAcpPath(String normPath) =>
      normPath.startsWith('/') || _driveLetterRe.hasMatch(normPath);

  String _resolveToWorkspace(String rawPath) {
    final norm = normalizeAcpPath(rawPath);
    if (norm.isEmpty) return '';
    if (hasWorkspace && !_isAbsoluteAcpPath(norm)) {
      final ws = normalizeAcpPath(workspacePath)
          .replaceFirst(_trailingSlashRe, '');
      if (ws.isNotEmpty) {
        final rel = norm.startsWith('./') ? norm.substring(2) : norm;
        return '$ws/$rel';
      }
    }
    return norm;
  }

  bool _isPathDeleted(String rawPath) {
    if (deletedFilePaths.isEmpty) return false;
    final norm = normalizeAcpPath(rawPath);
    if (norm.isEmpty) return false;
    if (deletedFilePaths.contains(canonicalFileKey(norm))) return true;
    final resolved = _resolveToWorkspace(norm);
    if (resolved != norm &&
        deletedFilePaths.contains(canonicalFileKey(resolved))) {
      return true;
    }
    final rel = displayRelativePath(norm, workspacePath);
    if (rel != norm && deletedFilePaths.contains(canonicalFileKey(rel))) {
      return true;
    }
    return false;
  }

  /// Deduplicated per-file diffs combining the earliest `oldText` and latest
  /// `newText` across edits, with live deletion status from [deletedFilePaths]
  /// and `delete` tool calls.
  List<SessionDiffEntry> get consolidatedDiffs {
    final remoteDiffs = remoteCatalog?.remoteConsolidatedDiffs;
    if (remoteDiffs != null) return remoteDiffs;
    final cached = _consolidatedDiffsMemo[this];
    if (cached != null) return cached;
    final touchedByKey = <String, SessionFileChange>{
      for (final file in touchedFiles)
        canonicalFileKey(_resolveToWorkspace(file.path)): file,
    };

    final byKey = <String, _ConsolidatedDiffAcc>{};
    for (final diff in allDiffs) {
      final resolved = _resolveToWorkspace(diff.path);
      final key = canonicalFileKey(resolved);
      if (key.isEmpty) continue;
      final existing = byKey[key];
      if (existing == null) {
        byKey[key] = _ConsolidatedDiffAcc(
          key: key,
          path: diff.path,
          displayPath: diff.displayPath,
          firstOldText: diff.oldText,
          latestNewText: diff.newText,
          latestToolCallId: diff.toolCallId,
          latestStatus: diff.status,
          editCount: 1,
        );
      } else {
        existing.latestNewText = diff.newText;
        existing.latestToolCallId = diff.toolCallId;
        existing.latestStatus = diff.status;
        existing.editCount += 1;
      }
    }

    final result = <SessionDiffEntry>[];
    for (final acc in byKey.values) {
      final touched = touchedByKey[acc.key];
      final deleted = _isPathDeleted(acc.path) || (touched?.isDeleted ?? false);
      final isPendingFromPermission =
          pendingPermission?.request.toolCallId == acc.latestToolCallId &&
          acc.latestStatus == ToolCallStatus.pending;
      final toolCallId =
          deleted &&
              !isPendingFromPermission &&
              touched != null &&
              touched.kind == 'delete' &&
              touched.latestToolCallId != null
          ? touched.latestToolCallId!
          : acc.latestToolCallId;
      final status =
          deleted &&
              !isPendingFromPermission &&
              touched != null &&
              touched.kind == 'delete'
          ? touched.status
          : acc.latestStatus;

      if (deleted) {
        final baseline =
            (acc.firstOldText != null && acc.firstOldText!.isNotEmpty)
            ? acc.firstOldText!
            : acc.latestNewText;
        final (_, removed) = countDiffLineDelta(baseline, '');
        result.add(
          SessionDiffEntry(
            id: 'consolidated-${acc.key}',
            toolCallId: toolCallId,
            path: acc.path,
            displayPath: acc.displayPath,
            oldText: baseline,
            newText: '',
            status: status,
            addedLines: 0,
            removedLines: removed,
            isDeleted: true,
            editCount: acc.editCount,
          ),
        );
      } else {
        final (added, removed) = countDiffLineDelta(
          acc.firstOldText,
          acc.latestNewText,
        );
        result.add(
          SessionDiffEntry(
            id: 'consolidated-${acc.key}',
            toolCallId: toolCallId,
            path: acc.path,
            displayPath: acc.displayPath,
            oldText: acc.firstOldText,
            newText: acc.latestNewText,
            status: status,
            addedLines: added,
            removedLines: removed,
            isDeleted: false,
            editCount: acc.editCount,
          ),
        );
      }
    }

    // Also include deleted files from touchedFiles that had prior content
    // recorded in tool rawInput (even if no ACP ToolCallDiffContent was sent).
    for (final MapEntry(:key, value: file) in touchedByKey.entries) {
      if (byKey.containsKey(key) || !file.isDeleted) continue;
      final priorContent = _findPriorRawContentForKey(key);
      if (priorContent == null || priorContent.isEmpty) continue;
      final (_, removed) = countDiffLineDelta(priorContent, '');
      result.add(
        SessionDiffEntry(
          id: 'consolidated-$key',
          toolCallId: file.latestToolCallId ?? 'deleted-$key',
          path: file.path,
          displayPath: file.displayPath,
          oldText: priorContent,
          newText: '',
          status: file.status,
          addedLines: 0,
          removedLines: removed,
          isDeleted: true,
          editCount: 1,
        ),
      );
    }

    return _consolidatedDiffsMemo[this] = List<SessionDiffEntry>.unmodifiable(
      result,
    );
  }

  String? _findPriorRawContentForKey(String targetKey) {
    String? found;
    for (final entry in entries) {
      if (entry.detached || entry.branchId != null) continue;
      if (entry is! ToolCallEntry || !entry.isEditKind) continue;
      final paths = <String>{
        for (final d in entry.diffs) normalizeAcpPath(d.path),
        for (final loc in entry.locations) normalizeAcpPath(loc.path),
      };
      if (paths.isEmpty) {
        paths.addAll(entry.rawInputFilePaths);
      }
      final matches = paths.any(
        (raw) => canonicalFileKey(_resolveToWorkspace(raw)) == targetKey,
      );
      if (!matches) continue;
      final raw = entry.rawInput;
      if (raw is Map<Object?, Object?>) {
        final node = raw['arguments'] is Map<Object?, Object?>
            ? raw['arguments']! as Map<Object?, Object?>
            : raw;
        for (final field in const [
          'oldText',
          'content',
          'CodeContent',
          'text',
        ]) {
          final v = node[field];
          if (v is String && v.isNotEmpty) {
            found = v;
            break;
          }
        }
      }
    }
    return found;
  }

  /// Deduplicated files modified or targeted by edit/delete tool calls in this session.
  List<SessionFileChange> get touchedFiles {
    final catFiles = remoteCatalog?.catalogTouchedFiles;
    if (catFiles != null && catFiles.isNotEmpty) {
      return remoteCatalog!.toSessionFileChanges(workspacePath);
    }
    final cached = _touchedFilesMemo[this];
    if (cached != null) return cached;
    final byKey = <String, _MutableFileChange>{};
    for (var entryIdx = 0; entryIdx < entries.length; entryIdx++) {
      final entry = entries[entryIdx];
      if (entry.detached || entry.branchId != null) continue;
      if (entry is! ToolCallEntry || !entry.isEditKind) continue;
      final paths = <String>{
        for (final d in entry.diffs) normalizeAcpPath(d.path),
        for (final loc in entry.locations) normalizeAcpPath(loc.path),
      };
      if (paths.isEmpty) {
        paths.addAll(entry.rawInputFilePaths);
      }
      final isDeleteEntry = entry.isDeleteKind;
      for (final path in paths) {
        if (path.isEmpty) continue;
        final resolved = _resolveToWorkspace(path);
        final key = canonicalFileKey(resolved);
        final acc = byKey.putIfAbsent(
          key,
          () => _MutableFileChange(
            path: path,
            displayPath: displayRelativePath(resolved, workspacePath),
            kind: isDeleteEntry ? 'delete' : (entry.kind ?? 'edit'),
          ),
        );
        if (!_isAbsoluteAcpPath(acc.path) && _isAbsoluteAcpPath(path)) {
          acc.path = path;
        }
        acc.kind = isDeleteEntry
            ? 'delete'
            : (entry.kind ?? (entry.hasDiff ? 'edit' : acc.kind));
        acc.status = entry.status;
        acc.latestToolCallId = entry.toolCallId;
        if (isDeleteEntry) {
          if (entry.status != ToolCallStatus.failed) {
            acc.deletedAtEntryIndex = entryIdx;
            acc.latestEntryIndex = entryIdx;
          }
        } else {
          acc.latestEntryIndex = entryIdx;
        }
        for (final d in entry.diffs) {
          if (canonicalFileKey(_resolveToWorkspace(d.path)) == key) {
            if (!acc.hasDiff) {
              acc.firstOldText = d.oldText;
              acc.hasDiff = true;
            }
            acc.latestNewText = d.newText;
          }
        }
      }
    }
    return _touchedFilesMemo[this] = List<SessionFileChange>.unmodifiable(
      byKey.entries.map((mapEntry) {
        final item = mapEntry.value;
        final deletedOnDisk = _isPathDeleted(item.path);
        final restoredAfterDelete =
            item.deletedAtEntryIndex != null &&
            item.latestEntryIndex > item.deletedAtEntryIndex!;
        final deletedByTool =
            item.kind == 'delete' &&
            !restoredAfterDelete &&
            item.status != ToolCallStatus.failed;
        final isDeleted = deletedOnDisk || deletedByTool;
        var added = 0;
        var removed = 0;
        if (item.hasDiff) {
          if (isDeleted) {
            final baseline =
                (item.firstOldText != null && item.firstOldText!.isNotEmpty)
                ? item.firstOldText!
                : item.latestNewText;
            (_, removed) = countDiffLineDelta(baseline, '');
          } else {
            (added, removed) = countDiffLineDelta(
              item.firstOldText,
              item.latestNewText,
            );
          }
        }
        return SessionFileChange(
          path: item.path,
          displayPath: item.displayPath,
          status: item.status,
          kind: item.kind,
          addedLines: added,
          removedLines: removed,
          hasDiff: item.hasDiff,
          latestToolCallId: item.latestToolCallId,
          isDeleted: isDeleted,
        );
      }),
    );
  }

  SessionSnapshot copyWith({
    String? agentProfileId,
    String? workspacePath,
    String? acpSessionId,
    bool clearAcpSessionId = false,
    Map<String, ProviderSessionAffinity>? providerSessions,
    int? mainlineEpoch,
    List<SideBranch>? sideBranches,
    List<BranchHandle>? branchHandles,
    List<SubagentRecord>? subagents,
    String? title,
    bool clearTitle = false,
    bool? isTitleCustom,
    SessionStatus? status,
    AgentActivityState? activityState,
    List<TranscriptEntry>? entries,
    SessionModels? models,
    bool clearModels = false,
    SessionModes? modes,
    bool clearModes = false,
    bool? bypassPermissions,
    List<ConfigOption>? configOptions,
    List<AvailableCommand>? availableCommands,
    List<PlanEntry>? plan,
    GoalSnapshot? activeGoal,
    bool clearActiveGoal = false,
    SessionUsage? usage,
    PendingPermission? pendingPermission,
    bool clearPendingPermission = false,
    PendingQuestionPrompt? pendingQuestion,
    bool clearPendingQuestion = false,
    StopReason? lastStopReason,
    AgentError? error,
    bool clearError = false,
    String? recoveryNotice,
    bool clearRecoveryNotice = false,
    bool? isColdRestored,
    bool? entriesLoaded,
    int? persistedEntryCount,
    bool? hasMoreBefore,
    int? oldestLoadedSeq,
    bool clearOldestLoadedSeq = false,
    int? totalEntryCount,
    bool? loadingMoreBefore,
    String? loadMoreError,
    bool clearLoadMoreError = false,
    bool? pinned,
    String? parentSessionId,
    List<String>? participatingAgentIds,
    String? activeTierLabel,
    bool clearActiveTierLabel = false,
    Set<String>? deletedFilePaths,
    List<QueuedPromptItem>? queuedPrompts,
    bool? isQueuePaused,
    PromptQueuePauseReason? queuePauseReason,
    SteerPhase? steerPhase,
    List<QueuedPromptItem>? steerBuffer,
    List<BackgroundTaskItem>? backgroundTasks,
    RemoteSessionCatalogOverlay? remoteCatalog,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool preserveDiffCaches = false,
  }) {
    final next = SessionSnapshot(
      id: id,
      agentProfileId: agentProfileId ?? this.agentProfileId,
      workspacePath: workspacePath ?? this.workspacePath,
      acpSessionId: clearAcpSessionId
          ? null
          : (acpSessionId ?? this.acpSessionId),
      providerSessions: providerSessions ?? this.providerSessions,
      mainlineEpoch: mainlineEpoch ?? this.mainlineEpoch,
      sideBranches: sideBranches ?? this.sideBranches,
      branchHandles: branchHandles ?? this.branchHandles,
      subagents: subagents ?? this.subagents,
      title: clearTitle ? null : (title ?? this.title),
      isTitleCustom: clearTitle ? false : (isTitleCustom ?? this.isTitleCustom),
      status: status ?? this.status,
      activityState: activityState ?? this.activityState,
      entries: entries ?? this.entries,
      models: clearModels ? null : (models ?? this.models),
      modes: clearModes ? null : (modes ?? this.modes),
      bypassPermissions: bypassPermissions ?? this.bypassPermissions,
      configOptions: configOptions ?? this.configOptions,
      availableCommands: availableCommands ?? this.availableCommands,
      plan: plan ?? this.plan,
      activeGoal: clearActiveGoal ? null : (activeGoal ?? this.activeGoal),
      usage: usage ?? this.usage,
      pendingPermission: clearPendingPermission
          ? null
          : (pendingPermission ?? this.pendingPermission),
      pendingQuestion: clearPendingQuestion
          ? null
          : (pendingQuestion ?? this.pendingQuestion),
      lastStopReason: lastStopReason ?? this.lastStopReason,
      error: clearError ? null : (error ?? this.error),
      recoveryNotice: clearRecoveryNotice
          ? null
          : (recoveryNotice ?? this.recoveryNotice),
      isColdRestored: isColdRestored ?? this.isColdRestored,
      entriesLoaded: entriesLoaded ?? this.entriesLoaded,
      persistedEntryCount: persistedEntryCount ?? this.persistedEntryCount,
      hasMoreBefore: hasMoreBefore ?? this.hasMoreBefore,
      oldestLoadedSeq: clearOldestLoadedSeq
          ? null
          : (oldestLoadedSeq ?? this.oldestLoadedSeq),
      totalEntryCount: totalEntryCount ?? this.totalEntryCount,
      loadingMoreBefore: loadingMoreBefore ?? this.loadingMoreBefore,
      loadMoreError: clearLoadMoreError
          ? null
          : (loadMoreError ?? this.loadMoreError),
      pinned: pinned ?? this.pinned,
      parentSessionId: parentSessionId ?? this.parentSessionId,
      participatingAgentIds:
          participatingAgentIds ?? this.participatingAgentIds,
      activeTierLabel: clearActiveTierLabel
          ? null
          : (activeTierLabel ?? this.activeTierLabel),
      deletedFilePaths: deletedFilePaths ?? this.deletedFilePaths,
      queuedPrompts: queuedPrompts ?? this.queuedPrompts,
      isQueuePaused: isQueuePaused ?? this.isQueuePaused,
      queuePauseReason: queuePauseReason ?? this.queuePauseReason,
      steerPhase: steerPhase ?? this.steerPhase,
      steerBuffer: steerBuffer ?? this.steerBuffer,
      backgroundTasks: backgroundTasks ?? this.backgroundTasks,
      remoteCatalog: remoteCatalog ?? this.remoteCatalog,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );

    final diffInputsUnchanged =
        (entries == null ||
            identical(entries, this.entries) ||
            preserveDiffCaches) &&
        !clearPendingPermission &&
        pendingPermission == null &&
        deletedFilePaths == null;
    if (diffInputsUnchanged) {
      final cachedAll = _allDiffsMemo[this];
      if (cachedAll != null) _allDiffsMemo[next] = cachedAll;
      final cachedTouched = _touchedFilesMemo[this];
      if (cachedTouched != null) _touchedFilesMemo[next] = cachedTouched;
      final cachedConsolidated = _consolidatedDiffsMemo[this];
      if (cachedConsolidated != null) {
        _consolidatedDiffsMemo[next] = cachedConsolidated;
      }
    }
    if (title == null && (entries == null || preserveDiffCaches)) {
      final cachedTitle = _displayTitleMemo[this];
      if (cachedTitle != null) _displayTitleMemo[next] = cachedTitle;
    }
    if (entries == null ||
        identical(entries, this.entries) ||
        preserveDiffCaches) {
      final cachedMulti = _isMultiModelThreadMemo[this];
      if (cachedMulti != null) _isMultiModelThreadMemo[next] = cachedMulti;
    }
    return next;
  }
}

final class _ConsolidatedDiffAcc {
  _ConsolidatedDiffAcc({
    required this.key,
    required this.path,
    required this.displayPath,
    required this.firstOldText,
    required this.latestNewText,
    required this.latestToolCallId,
    required this.latestStatus,
    required this.editCount,
  });

  final String key;
  final String path;
  final String displayPath;
  final String? firstOldText;
  String latestNewText;
  String latestToolCallId;
  ToolCallStatus latestStatus;
  int editCount;
}

final class _MutableFileChange {
  _MutableFileChange({
    required this.path,
    required this.displayPath,
    required this.kind,
  });

  String path;
  final String displayPath;
  String kind;
  ToolCallStatus status = ToolCallStatus.pending;
  String? firstOldText;
  String latestNewText = '';
  bool hasDiff = false;
  String? latestToolCallId;
  int latestEntryIndex = -1;
  int? deletedAtEntryIndex;
}
