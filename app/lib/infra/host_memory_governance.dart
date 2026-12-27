import 'dart:collection';

import 'package:flutter/foundation.dart';

/// Bounded FIFO/LRU-ordered set for long-lived 7×24 host services (`ADR 0015`).
///
/// Enforces a hard [maxEntries] ceiling at construction time so host trackers
/// (e.g., correlation IDs, relayed session registries, deduplication sets)
/// cannot grow monotonically across multi-day uptime.
final class BoundedSet<E extends Object> {
  BoundedSet({required this.maxEntries}) : assert(maxEntries > 0);

  /// Hard upper bound on elements retained in this set.
  final int maxEntries;
  final LinkedHashSet<E> _items = LinkedHashSet<E>();
  int _evictionCount = 0;

  /// Current number of elements stored.
  int get length => _items.length;

  bool get isEmpty => _items.isEmpty;
  bool get isNotEmpty => _items.isNotEmpty;

  /// Total number of oldest elements evicted to preserve [maxEntries].
  int get evictionCount => _evictionCount;

  Iterable<E> get values => _items;

  bool contains(Object? value) => _items.contains(value);

  /// Inserts [value] at the recency tail, evicting the oldest element(s) if
  /// inserting exceeds [maxEntries]. Returns `true` if [value] was newly added.
  bool add(E value) {
    final existed = _items.remove(value);
    while (_items.length >= maxEntries) {
      _items.remove(_items.first);
      _evictionCount += 1;
    }
    _items.add(value);
    return !existed;
  }

  bool remove(Object? value) => _items.remove(value);

  void removeWhere(bool Function(E element) test) => _items.removeWhere(test);

  void clear() => _items.clear();
}

/// Bounded FIFO/LRU-ordered map for long-lived 7×24 host services (`ADR 0015`).
///
/// Enforces a hard [maxEntries] ceiling at construction time so long-lived
/// caches and session-scoped lookup tables remain strictly bounded.
final class BoundedMap<K extends Object, V> {
  BoundedMap({required this.maxEntries}) : assert(maxEntries > 0);

  /// Hard upper bound on entries retained in this map.
  final int maxEntries;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();
  int _evictionCount = 0;

  /// Current number of entries stored.
  int get length => _map.length;

  bool get isEmpty => _map.isEmpty;
  bool get isNotEmpty => _map.isNotEmpty;

  /// Total number of oldest entries evicted to preserve [maxEntries].
  int get evictionCount => _evictionCount;

  Iterable<K> get keys => _map.keys;
  Iterable<V> get values => _map.values;
  Iterable<MapEntry<K, V>> get entries => _map.entries;

  bool containsKey(Object? key) => _map.containsKey(key);

  V? operator [](Object? key) => _map[key];

  /// Inserts or refreshes [key] at the recency tail, evicting the oldest
  /// entry/entries if inserting exceeds [maxEntries].
  void operator []=(K key, V value) {
    _map.remove(key);
    while (_map.length >= maxEntries) {
      _map.remove(_map.keys.first);
      _evictionCount += 1;
    }
    _map[key] = value;
  }

  V? remove(Object? key) => _map.remove(key);

  void removeWhere(bool Function(K key, V value) test) =>
      _map.removeWhere(test);

  void clear() => _map.clear();
}

/// Single point-in-time memory or resource gauge reported by a
/// [HostMemoryParticipant] (`ADR 0015`).
///
/// When [maxAllowed] is non-null, [current] MUST stay `<= maxAllowed` under
/// steady-state 7×24 load; violations are surfaced both in `GET /v1/health`
/// and by full-host soak invariant tests.
@immutable
final class HostMemoryBudget {
  const HostMemoryBudget({
    required this.metric,
    required this.current,
    this.maxAllowed,
    this.evictions,
  });

  /// Stable machine-readable metric name within a participant.
  final String metric;

  /// Current live count (entries, listeners, sessions, cache items, etc.).
  final int current;

  /// Optional hard upper bound enforced by CI soak tests and health diagnostics.
  final int? maxAllowed;

  /// Optional cumulative eviction count for bounded caches/trackers.
  final int? evictions;

  bool get isWithinBudget => maxAllowed == null || current <= maxAllowed!;

  Map<String, Object?> toJson() => <String, Object?>{
    'current': current,
    if (maxAllowed != null) 'maxAllowed': maxAllowed,
    if (evictions != null) 'evictions': evictions,
    if (maxAllowed != null) 'withinBudget': isWithinBudget,
  };
}

/// Contract implemented by every long-lived 7×24 host service registered in
/// the Composition Root (`app.dart`) so memory & resource bounds are governed
/// uniformly by default rather than per-class allowlists (`ADR 0015`).
abstract interface class HostMemoryParticipant {
  /// Stable snake_case identifier for telemetry and diagnostics.
  String get memoryParticipantId;

  /// Returns current live gauges and hard ceilings for this participant.
  List<HostMemoryBudget> collectMemoryBudgets();
}

/// Central Composition-Root registry aggregating all [HostMemoryParticipant]
/// services for `GET /v1/health` telemetry and full-host soak assertions
/// (`ADR 0015`).
final class HostMemoryRegistry {
  final LinkedHashMap<String, HostMemoryParticipant> _participants =
      LinkedHashMap<String, HostMemoryParticipant>();

  /// Registered participants in registration order.
  List<HostMemoryParticipant> get participants =>
      List<HostMemoryParticipant>.unmodifiable(_participants.values);

  /// Registers [participant] under its [HostMemoryParticipant.memoryParticipantId].
  void register(HostMemoryParticipant participant) {
    _participants[participant.memoryParticipantId] = participant;
  }

  /// Unregisters [participant] by identity/ID.
  void unregister(HostMemoryParticipant participant) {
    _participants.remove(participant.memoryParticipantId);
  }

  /// Evaluates every registered participant and returns human-readable budget
  /// violation descriptions (empty when all host invariants hold).
  List<String> findBudgetViolations() {
    final violations = <String>[];
    for (final participant in _participants.values) {
      for (final gauge in participant.collectMemoryBudgets()) {
        if (!gauge.isWithinBudget) {
          violations.add(
            '${participant.memoryParticipantId}.${gauge.metric}: '
            '${gauge.current} > ${gauge.maxAllowed}',
          );
        }
      }
    }
    return List<String>.unmodifiable(violations);
  }

  /// Serializes all registered participants' current gauges and bounds for
  /// `GET /v1/health`.
  Map<String, Object?> toHealthJson() {
    final out = <String, Object?>{};
    for (final participant in _participants.values) {
      out[participant.memoryParticipantId] = <String, Object?>{
        for (final gauge in participant.collectMemoryBudgets())
          gauge.metric: gauge.toJson(),
      };
    }
    return out;
  }

  void clear() => _participants.clear();
}
