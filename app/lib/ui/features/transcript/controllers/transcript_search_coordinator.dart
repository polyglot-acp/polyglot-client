import 'package:flutter/foundation.dart';

import '../../../../session/transcript_models.dart';
import '../transcript_search_bar.dart';

/// UI-local interaction coordinator managing in-thread transcript search match
/// computation and active-match cursor cycling.
///
/// Origin: ADR 0010 (Phase 2a) — extracted from `_TranscriptViewState` as a
/// widget-free `ChangeNotifier` state machine unit-testable in isolation.
final class TranscriptSearchCoordinator extends ChangeNotifier {
  List<InThreadMatch> _matches = const <InThreadMatch>[];
  int _activeMatchIndex = 0;

  /// Current ordered list of in-thread search hits for the active query.
  List<InThreadMatch> get matches => _matches;

  /// Zero-based index of the highlighted match within [matches] (`0` when empty).
  int get activeMatchIndex => _activeMatchIndex;

  /// Total number of current matches.
  int get matchCount => _matches.length;

  /// Whether at least one match is active.
  bool get hasMatches => _matches.isNotEmpty;

  /// Currently focused match, or `null` when [matches] is empty.
  InThreadMatch? get activeMatch =>
      _matches.isNotEmpty ? _matches[_activeMatchIndex] : null;

  /// Entry ID of [activeMatch], or `null` when empty.
  String? get activeMatchedEntryId => activeMatch?.entryId;

  /// Distinct entry IDs containing at least one match.
  Set<String> get matchedEntryIds => _matches.isEmpty
      ? const <String>{}
      : _matches.map((m) => m.entryId).toSet();

  /// Recomputes matches against [entries] for [query].
  ///
  /// When [preferredEntryId] matches an entry in the new result set, focuses
  /// that hit; when [resetIndex] is `true`, resets to `0`; otherwise clamps the
  /// existing cursor within the new bounds. Returns the newly focused match (or
  /// `null` if empty).
  InThreadMatch? recompute({
    required List<TranscriptEntry> entries,
    required String query,
    String? preferredEntryId,
    bool resetIndex = false,
  }) {
    final nextMatches = computeInThreadMatches(entries, query);
    var nextIndex = 0;
    if (nextMatches.isNotEmpty) {
      if (preferredEntryId != null) {
        final idx = nextMatches.indexWhere(
          (m) => m.entryId == preferredEntryId,
        );
        nextIndex = idx >= 0 ? idx : 0;
      } else if (!resetIndex) {
        nextIndex = _activeMatchIndex.clamp(0, nextMatches.length - 1);
      }
    }
    _matches = nextMatches;
    _activeMatchIndex = nextIndex;
    notifyListeners();
    return activeMatch;
  }

  /// Advances to the next match (wrapping around) and returns it, or `null`.
  InThreadMatch? next() {
    if (_matches.isEmpty) return null;
    _activeMatchIndex = (_activeMatchIndex + 1) % _matches.length;
    notifyListeners();
    return _matches[_activeMatchIndex];
  }

  /// Moves to the previous match (wrapping around) and returns it, or `null`.
  InThreadMatch? previous() {
    if (_matches.isEmpty) return null;
    _activeMatchIndex =
        (_activeMatchIndex - 1 + _matches.length) % _matches.length;
    notifyListeners();
    return _matches[_activeMatchIndex];
  }

  /// Clears all active matches and resets the cursor to `0`.
  void clear() {
    if (_matches.isEmpty && _activeMatchIndex == 0) return;
    _matches = const <InThreadMatch>[];
    _activeMatchIndex = 0;
    notifyListeners();
  }
}
