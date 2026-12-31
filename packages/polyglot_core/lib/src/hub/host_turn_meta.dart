import 'package:meta/meta.dart';

/// Origin classification of a prompt turn (`ADR 0019`).
///
/// Origin: Hub Protocol v1 (`spec/hub-protocol-v1.schema.json`, `ADR 0019`).
/// Invariant: Domain-agnostic — distinguishes human conversational turns from
/// host-initiated maintenance turns without enumerating specific features.
enum TurnOrigin {
  user('user'),
  host('host');

  const TurnOrigin(this.wireValue);

  final String wireValue;

  static TurnOrigin? tryFromWire(Object? raw) {
    if (raw is! String) return null;
    return switch (raw.trim().toLowerCase()) {
      'user' => TurnOrigin.user,
      'host' => TurnOrigin.host,
      _ => null,
    };
  }

  static TurnOrigin fromWire(Object? raw) =>
      tryFromWire(raw) ?? TurnOrigin.user;
}

/// Client presentation mode for entries belonging to a turn (`ADR 0019`).
///
/// Origin: Hub Protocol v1 (`spec/hub-protocol-v1.schema.json`, `ADR 0019`).
enum TurnPresentation {
  bubble('bubble'),
  pill('pill'),
  hidden('hidden');

  const TurnPresentation(this.wireValue);

  final String wireValue;

  static TurnPresentation? tryFromWire(Object? raw) {
    if (raw is! String) return null;
    return switch (raw.trim().toLowerCase()) {
      'bubble' => TurnPresentation.bubble,
      'pill' => TurnPresentation.pill,
      'hidden' => TurnPresentation.hidden,
      _ => null,
    };
  }
}

/// Host-supplied collapsed pill display and rollback metadata (`ADR 0019`).
///
/// Origin: Hub Protocol v1 (`spec/hub-protocol-v1.schema.json`, `ADR 0019`).
/// Invariant: Clients treat `icon` and `undoToken` as opaque tokens (mapping
/// unknown icons to a neutral fallback) and never hardcode business-specific
/// schemas into the pill renderer.
@immutable
final class HostTurnPillMeta {
  const HostTurnPillMeta({
    required this.label,
    this.icon,
    this.undoToken,
  });

  /// Short human-readable summary label rendered on the collapsed capsule.
  final String label;

  /// Optional semantic icon token (e.g. `sparkle`, `tag`, `sync`).
  final String? icon;

  /// Optional opaque host-side rollback token echoed back on undo.
  final String? undoToken;

  static HostTurnPillMeta? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final labelRaw = raw['label'];
    if (labelRaw is! String) return null;
    final label = labelRaw.trim();
    if (label.isEmpty) return null;
    final iconRaw = raw['icon'];
    final icon = iconRaw is String && iconRaw.trim().isNotEmpty
        ? iconRaw.trim()
        : null;
    final undoRaw = raw['undoToken'];
    final undoToken = undoRaw is String && undoRaw.trim().isNotEmpty
        ? undoRaw.trim()
        : null;
    return HostTurnPillMeta(
      label: label,
      icon: icon,
      undoToken: undoToken,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'label': label,
    if (icon != null && icon!.isNotEmpty) 'icon': icon,
    if (undoToken != null && undoToken!.isNotEmpty) 'undoToken': undoToken,
  };

  @override
  bool operator ==(Object other) =>
      other is HostTurnPillMeta &&
      other.label == label &&
      other.icon == icon &&
      other.undoToken == undoToken;

  @override
  int get hashCode => Object.hash(label, icon, undoToken);
}

/// Orthogonal, domain-agnostic metadata attached to host-initiated maintenance
/// turns (`ADR 0019`).
///
/// Origin: Hub Protocol v1 (`spec/hub-protocol-v1.schema.json`, `ADR 0019`).
/// Invariant: Propagated identically from `prompt.send` onto every entry emitted
/// during the turn (`UserPrompt`, `Thought`, `AssistantMessage`, `ToolCall`) so
/// clients can project all entries sharing [hostTurnId] into one compact pill.
@immutable
final class HostTurnMeta {
  const HostTurnMeta({
    this.origin = TurnOrigin.user,
    this.presentation,
    this.touchActivityTimestamp,
    this.hostTurnId,
    this.pillMeta,
  });

  /// Convenience factory for standard non-intrusive host maintenance turns.
  factory HostTurnMeta.hostPill({
    required String label,
    String? icon,
    String? undoToken,
    String? hostTurnId,
    bool touchActivityTimestamp = false,
  }) => HostTurnMeta(
    origin: TurnOrigin.host,
    presentation: TurnPresentation.pill,
    touchActivityTimestamp: touchActivityTimestamp,
    hostTurnId: hostTurnId,
    pillMeta: HostTurnPillMeta(label: label, icon: icon, undoToken: undoToken),
  );

  final TurnOrigin origin;
  final TurnPresentation? presentation;
  final bool? touchActivityTimestamp;
  final String? hostTurnId;
  final HostTurnPillMeta? pillMeta;

  bool get isHost => origin == TurnOrigin.host;

  TurnPresentation get effectivePresentation =>
      presentation ?? (isHost ? TurnPresentation.pill : TurnPresentation.bubble);

  bool get shouldTouchActivityTimestamp => touchActivityTimestamp ?? !isHost;

  static HostTurnMeta? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final origin = TurnOrigin.fromWire(raw['origin']);
    final presentation = TurnPresentation.tryFromWire(raw['presentation']);
    final touchRaw = raw['touchActivityTimestamp'];
    final touch = touchRaw is bool ? touchRaw : null;
    final idRaw = raw['hostTurnId'];
    final hostTurnId = idRaw is String && idRaw.trim().isNotEmpty
        ? idRaw.trim()
        : null;
    final pillMeta = HostTurnPillMeta.tryFromJson(raw['pillMeta']);
    return HostTurnMeta(
      origin: origin,
      presentation: presentation,
      touchActivityTimestamp: touch,
      hostTurnId: hostTurnId,
      pillMeta: pillMeta,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'origin': origin.wireValue,
    if (presentation != null) 'presentation': presentation!.wireValue,
    if (touchActivityTimestamp != null)
      'touchActivityTimestamp': touchActivityTimestamp,
    if (hostTurnId != null && hostTurnId!.isNotEmpty) 'hostTurnId': hostTurnId,
    if (pillMeta != null) 'pillMeta': pillMeta!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is HostTurnMeta &&
      other.origin == origin &&
      other.presentation == presentation &&
      other.touchActivityTimestamp == touchActivityTimestamp &&
      other.hostTurnId == hostTurnId &&
      other.pillMeta == pillMeta;

  @override
  int get hashCode => Object.hash(
    origin,
    presentation,
    touchActivityTimestamp,
    hostTurnId,
    pillMeta,
  );
}

/// Pure-Dart timeline projection item grouping contiguous entries of a host
/// maintenance turn (`ADR 0019 §3`).
///
/// Shared identically by Desktop (`polyglot`) and Mobile (`polyglot-mobile`)
/// so pill grouping and hidden-turn filtering remain single-source-of-truth.
@immutable
sealed class HostTurnProjectionItem<T> {
  const HostTurnProjectionItem();
}

/// Unwrapped regular timeline entry (user turns or `presentation == bubble`).
@immutable
final class SingleHostTurnItem<T> extends HostTurnProjectionItem<T> {
  const SingleHostTurnItem({required this.entry, required this.index});

  final T entry;
  final int index;
}

/// Contiguous run of entries belonging to one `hostTurnId` with
/// `effectivePresentation == TurnPresentation.pill`.
@immutable
final class CollapsedHostTurnPillItem<T> extends HostTurnProjectionItem<T> {
  const CollapsedHostTurnPillItem({
    required this.hostTurnId,
    required this.turnMeta,
    required this.entries,
    required this.firstIndex,
  });

  final String hostTurnId;
  final HostTurnMeta turnMeta;
  final List<T> entries;
  final int firstIndex;
}

/// Projects [entries] according to `ADR 0019 §3`:
/// - Entries with `effectivePresentation == TurnPresentation.hidden` are
///   omitted unless [includeHidden] is `true`.
/// - Contiguous entries sharing a `hostTurnId` (or falling back to [idOf])
///   whose `effectivePresentation == TurnPresentation.pill` are collapsed into
///   one [CollapsedHostTurnPillItem].
/// - All other entries pass through as [SingleHostTurnItem].
List<HostTurnProjectionItem<T>> projectHostTurnTimeline<T>(
  List<T> entries, {
  required HostTurnMeta? Function(T entry) turnMetaOf,
  required String Function(T entry) idOf,
  bool includeHidden = false,
}) {
  final out = <HostTurnProjectionItem<T>>[];
  var i = 0;
  while (i < entries.length) {
    final entry = entries[i];
    final meta = turnMetaOf(entry);
    if (meta == null) {
      out.add(SingleHostTurnItem<T>(entry: entry, index: i));
      i++;
      continue;
    }
    final presentation = meta.effectivePresentation;
    if (presentation == TurnPresentation.hidden && !includeHidden) {
      i++;
      continue;
    }
    if (presentation == TurnPresentation.pill) {
      final groupKey =
          (meta.hostTurnId != null && meta.hostTurnId!.trim().isNotEmpty)
          ? meta.hostTurnId!.trim()
          : idOf(entry);
      final grouped = <T>[entry];
      var resolvedMeta = meta;
      var j = i + 1;
      while (j < entries.length) {
        final next = entries[j];
        final nextMeta = turnMetaOf(next);
        if (nextMeta == null ||
            nextMeta.effectivePresentation != TurnPresentation.pill) {
          break;
        }
        final nextKey =
            (nextMeta.hostTurnId != null &&
                nextMeta.hostTurnId!.trim().isNotEmpty)
            ? nextMeta.hostTurnId!.trim()
            : idOf(next);
        if (nextKey != groupKey) break;
        grouped.add(next);
        if (resolvedMeta.pillMeta == null && nextMeta.pillMeta != null) {
          resolvedMeta = nextMeta;
        }
        j++;
      }
      out.add(
        CollapsedHostTurnPillItem<T>(
          hostTurnId: groupKey,
          turnMeta: resolvedMeta,
          entries: List<T>.unmodifiable(grouped),
          firstIndex: i,
        ),
      );
      i = j;
      continue;
    }
    out.add(SingleHostTurnItem<T>(entry: entry, index: i));
    i++;
  }
  return out;
}
