import 'package:flutter/services.dart';

import '../../../../services/composer_history_service.dart';
import '../../../../session/slash_command_catalog.dart';
import 'composer_popover_coordinator.dart';

/// Result produced by [ComposerHistoryCoordinator.navigate] when `↑` or `↓`
/// recalls a recorded prompt/shell entry or restores the unsent draft.
typedef ComposerHistoryRecallResult = ({
  String text,
  ComposerShellMode? shellMode,
  ComposerWorkflowMode? workflowMode,
  bool isHistoryRecall,
});

/// Coordinates terminal-style `↑` / `↓` input history recall across normal
/// prompts and inline `!` / `!!` shell commands, preserving any unsent draft.
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar`.
final class ComposerHistoryCoordinator {
  ComposerHistoryCoordinator({this._historyProvider});

  final ComposerHistoryService? Function()? _historyProvider;
  ComposerHistoryService? _fallbackInputHistory;

  int _historyIndex = -1;
  String _historyDraftText = '';
  ComposerShellMode? _historyDraftShellMode;
  ComposerWorkflowMode? _historyDraftWorkflowMode;
  List<ComposerHistoryEntry> _historySnapshot = const <ComposerHistoryEntry>[];
  String? _historyLastRecalledText;

  /// Guard flag set while applying a recalled history entry to the text
  /// controller so `_onTextChange` does not immediately discard browsing state.
  bool suppressResetOnTextChange = false;

  /// Active history cursor (`-1` when editing a fresh draft).
  int get historyIndex => _historyIndex;

  /// Effective backing history store (shared app service or isolated fallback).
  ComposerHistoryService get effectiveHistory =>
      _historyProvider?.call() ??
      (_fallbackInputHistory ??= ComposerHistoryService(
        loadOsShellHistory: false,
      ));

  /// Records a submitted normal prompt into input history.
  void recordPrompt(String rawText, {String? workflowModeName}) {
    if (rawText.isEmpty) return;
    effectiveHistory.record(
      rawText,
      kind: ComposerHistoryKind.prompt,
      workflowModeName: workflowModeName,
    );
  }

  /// Records a submitted `!` or `!!` shell command into input history.
  void recordShellCommand(String command, {required ComposerShellMode mode}) {
    if (command.isEmpty) return;
    effectiveHistory.record(
      command,
      kind: mode == ComposerShellMode.localOnly
          ? ComposerHistoryKind.shellLocalOnly
          : ComposerHistoryKind.shellAgentAware,
    );
  }

  /// Drops active history browsing state if the user edits text away from the
  /// currently recalled entry.
  void handleTextChanged(String currentText) {
    if (!suppressResetOnTextChange &&
        _historyIndex >= 0 &&
        currentText != _historyLastRecalledText) {
      reset();
    }
  }

  /// Resets all in-progress history browsing cursors and draft snapshots.
  void reset() {
    _historyIndex = -1;
    _historyDraftText = '';
    _historyDraftShellMode = null;
    _historyDraftWorkflowMode = null;
    _historySnapshot = const <ComposerHistoryEntry>[];
    _historyLastRecalledText = null;
  }

  /// Marks [text] as the most recently applied recall string so subsequent
  /// `↑`/`↓` keypresses recognize the recall boundary.
  void markRecalledText(String text) {
    _historyLastRecalledText = text;
  }

  /// Evaluates a plain `↑` (`up: true`) or `↓` (`up: false`) arrow press.
  ///
  /// Returns `(handled: true, recall: ...)` when the keypress was consumed
  /// (including boundary-clamp at the oldest entry where `recall == null`), or
  /// `(handled: false, recall: null)` when normal caret navigation should run.
  ({bool handled, ComposerHistoryRecallResult? recall}) navigate({
    required bool up,
    required String text,
    required TextSelection selection,
    required ComposerShellMode? currentShellMode,
    required ComposerWorkflowMode? currentWorkflowMode,
    required bool canRunShellCommand,
  }) {
    if (selection.isValid && !selection.isCollapsed) {
      return (handled: false, recall: null);
    }
    final cursor = selection.isValid && selection.baseOffset >= 0
        ? selection.baseOffset.clamp(0, text.length)
        : text.length;
    final beforeCursor = text.substring(0, cursor);
    final afterCursor = text.substring(cursor);
    final atRecallBoundary =
        _historyIndex >= 0 &&
        text == _historyLastRecalledText &&
        cursor == text.length;

    if (up) {
      final onFirstLine = !beforeCursor.contains('\n');
      if (!onFirstLine && !atRecallBoundary) {
        return (handled: false, recall: null);
      }

      if (_historyIndex == -1) {
        final shellOnly = currentShellMode != null;
        final snapshot = effectiveHistory.entriesForNavigation(
          shellOnly: shellOnly,
          defaultShellKind: currentShellMode == ComposerShellMode.localOnly
              ? ComposerHistoryKind.shellLocalOnly
              : ComposerHistoryKind.shellAgentAware,
        );
        if (snapshot.isEmpty) {
          return (handled: false, recall: null);
        }
        _historyDraftText = text;
        _historyDraftShellMode = currentShellMode;
        _historyDraftWorkflowMode = currentWorkflowMode;
        _historySnapshot = snapshot;
        _historyIndex = 0;
      } else {
        if (_historyIndex + 1 >= _historySnapshot.length) {
          return (handled: true, recall: null);
        }
        _historyIndex++;
      }

      return (
        handled: true,
        recall: _entryToRecall(
          _historySnapshot[_historyIndex],
          canRunShellCommand: canRunShellCommand,
        ),
      );
    }

    // ArrowDown: only active while browsing history.
    if (_historyIndex < 0) {
      return (handled: false, recall: null);
    }
    final onLastLine = !afterCursor.contains('\n');
    if (!onLastLine && !atRecallBoundary) {
      return (handled: false, recall: null);
    }

    if (_historyIndex == 0) {
      final draftText = _historyDraftText;
      final draftShell = _historyDraftShellMode;
      final draftWorkflow = _historyDraftWorkflowMode;
      reset();
      return (
        handled: true,
        recall: (
          text: draftText,
          shellMode: draftShell,
          workflowMode: draftWorkflow,
          isHistoryRecall: false,
        ),
      );
    }

    _historyIndex--;
    return (
      handled: true,
      recall: _entryToRecall(
        _historySnapshot[_historyIndex],
        canRunShellCommand: canRunShellCommand,
      ),
    );
  }

  ComposerHistoryRecallResult _entryToRecall(
    ComposerHistoryEntry entry, {
    required bool canRunShellCommand,
  }) {
    final nextShellMode = switch (entry.kind) {
      ComposerHistoryKind.shellAgentAware =>
        canRunShellCommand ? ComposerShellMode.agentAware : null,
      ComposerHistoryKind.shellLocalOnly =>
        canRunShellCommand ? ComposerShellMode.localOnly : null,
      ComposerHistoryKind.prompt => null,
    };
    final nextWorkflow = entry.workflowModeName != null
        ? ComposerWorkflowMode.fromCommandName(entry.workflowModeName!)
        : null;
    return (
      text: entry.text,
      shellMode: nextShellMode,
      workflowMode: nextWorkflow,
      isHistoryRecall: true,
    );
  }

  /// Disposes any fallback local history instance owned by this coordinator.
  void dispose() {
    _fallbackInputHistory?.dispose();
    _fallbackInputHistory = null;
  }
}
