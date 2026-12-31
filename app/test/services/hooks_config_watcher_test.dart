import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/services/hooks_config_service.dart';
import 'package:polyglot/services/hooks_config_watcher.dart';
import 'package:polyglot/session/hooks/hook_config_models.dart';
import 'package:polyglot/session/hooks/session_hook_pipeline.dart';

String _hooksJson({
  required String id,
  String command = 'echo',
  List<String> args = const <String>['{}'],
}) => jsonEncode(<String, Object?>{
  'schemaVersion': 1,
  'hooks': <Object?>[
    <String, Object?>{
      'id': id,
      'name': 'Rule $id',
      'type': 'command',
      'events': <String>['before_prompt'],
      'command': command,
      'args': args,
    },
  ],
});

Future<void> _waitForCondition(
  HooksConfigService service,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
  required String reason,
}) async {
  if (predicate()) return;
  final done = Completer<void>();
  void listener() {
    if (!done.isCompleted && predicate()) {
      done.complete();
    }
  }

  service.addListener(listener);
  try {
    if (predicate()) return;
    await done.future.timeout(
      timeout,
      onTimeout: () => throw TimeoutException('Timed out waiting for $reason'),
    );
  } finally {
    service.removeListener(listener);
  }
}

final class _WatchFaultHarness {
  final Map<String, List<StreamController<HooksWatchEvent>>> _controllers =
      <String, List<StreamController<HooksWatchEvent>>>{};
  final Map<String, int> activeWatchers = <String, int>{};
  final Map<String, int> watchCalls = <String, int>{};
  final Map<String, Object> syncWatchErrors = <String, Object>{};
  final Map<String, FileSystemException> existsErrors =
      <String, FileSystemException>{};
  final Map<String, int> readAsStringFailuresRemaining = <String, int>{};
  final Map<String, int> readAsStringCalls = <String, int>{};
  final Map<String, Completer<void>> _nextReadSignals =
      <String, Completer<void>>{};
  final Map<String, Completer<void>> _readGates = <String, Completer<void>>{};
  FileSystemException readFailureException = const FileSystemException(
    'Sharing violation',
    '',
    OSError('The process cannot access the file', 32),
  );

  String _key(String path) {
    final norm = p.normalize(path);
    return Platform.isWindows ? norm.toLowerCase() : norm;
  }

  int activeCount(String dirPath) => activeWatchers[_key(dirPath)] ?? 0;
  int callCount(String dirPath) => watchCalls[_key(dirPath)] ?? 0;
  int readCallsFor(String filePath) => readAsStringCalls[_key(filePath)] ?? 0;

  void setSyncWatchError(String dirPath, Object? error) {
    final k = _key(dirPath);
    if (error == null) {
      syncWatchErrors.remove(k);
    } else {
      syncWatchErrors[k] = error;
    }
  }

  void setExistsError(String dirPath, FileSystemException? error) {
    final k = _key(dirPath);
    if (error == null) {
      existsErrors.remove(k);
    } else {
      existsErrors[k] = error;
    }
  }

  void failReadAsString(String filePath, int count) {
    readAsStringFailuresRemaining[_key(filePath)] = count;
  }

  /// Returns a [Completer] completed when the next [readFileAsString] call for
  /// [filePath] begins.
  Completer<void> armNextReadSignal(String filePath) {
    final c = Completer<void>();
    _nextReadSignals[_key(filePath)] = c;
    return c;
  }

  /// Suspends the next [readFileAsString] call for [filePath] until the
  /// returned gate [Completer] is completed.
  Completer<void> gateNextRead(String filePath) {
    final gate = Completer<void>();
    _readGates[_key(filePath)] = gate;
    return gate;
  }

  bool directoryExistsSync(String dirPath) {
    final err = existsErrors[_key(dirPath)];
    if (err != null) throw err;
    return Directory(dirPath).existsSync();
  }

  Future<String> readFileAsString(File file) async {
    final k = _key(file.path);
    readAsStringCalls[k] = (readAsStringCalls[k] ?? 0) + 1;
    final signal = _nextReadSignals.remove(k);
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    final gate = _readGates.remove(k);
    if (gate != null) {
      await gate.future;
    }
    final remaining = readAsStringFailuresRemaining[k] ?? 0;
    if (remaining > 0) {
      readAsStringFailuresRemaining[k] = remaining - 1;
      throw readFailureException;
    }
    return file.readAsString();
  }

  Stream<HooksWatchEvent> watchDir(String dirPath) {
    final k = _key(dirPath);
    watchCalls[k] = (watchCalls[k] ?? 0) + 1;
    final syncErr = syncWatchErrors[k];
    if (syncErr != null) {
      throw syncErr;
    }
    late final StreamController<HooksWatchEvent> controller;
    controller = StreamController<HooksWatchEvent>(
      onListen: () {
        activeWatchers[k] = (activeWatchers[k] ?? 0) + 1;
      },
      onCancel: () {
        activeWatchers[k] = (activeWatchers[k] ?? 1) - 1;
      },
    );
    _controllers
        .putIfAbsent(k, () => <StreamController<HooksWatchEvent>>[])
        .add(controller);
    return controller.stream;
  }

  StreamController<HooksWatchEvent> controllerAt(String dirPath, int index) =>
      _controllers[_key(dirPath)]![index];

  void emitEvent(String dirPath, HooksWatchEvent event) {
    final list = _controllers[_key(dirPath)];
    if (list == null) return;
    for (final c in List<StreamController<HooksWatchEvent>>.of(list)) {
      if (!c.isClosed && c.hasListener) {
        c.add(event);
      }
    }
  }

  void emitError(String dirPath, Object error) {
    final list = _controllers[_key(dirPath)];
    if (list == null) return;
    for (final c in List<StreamController<HooksWatchEvent>>.of(list)) {
      if (!c.isClosed && c.hasListener) {
        c.addError(error);
      }
    }
  }

  void emitToAllControllers(String dirPath, HooksWatchEvent event) {
    final list = _controllers[_key(dirPath)];
    if (list == null) return;
    for (final c in List<StreamController<HooksWatchEvent>>.of(list)) {
      if (!c.isClosed) {
        c.add(event);
      }
    }
  }

  void dispose() {
    for (final list in _controllers.values) {
      for (final c in list) {
        unawaited(c.close());
      }
    }
    _controllers.clear();
  }
}

void main() {
  group('HooksConfigFileWatcher (deterministic FakeAsync + fault injection)', () {
    late Directory tmpDir;
    late _WatchFaultHarness harness;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('polyglot_hooks_watch_u_');
      harness = _WatchFaultHarness();
    });

    tearDown(() {
      harness.dispose();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('coalesces atomic-save burst into a single debounced callback and ignores siblings', () {
      fakeAsync((async) {
        var changes = 0;
        final targetFile = p.join(tmpDir.path, 'hooks.json');
        final watcher = HooksConfigFileWatcher(
          filePath: targetFile,
          onChange: () => changes++,
          debounce: const Duration(milliseconds: 180),
          watchDirectory: harness.watchDir,
          directoryExistsSync: harness.directoryExistsSync,
        )..start();
        addTearDown(watcher.dispose);

        expect(watcher.isWatchingTargetDir, isTrue);
        expect(harness.activeCount(tmpDir.path), 1);

        // Unrelated sibling files must never schedule reloads.
        harness.emitEvent(
          tmpDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.modify,
            path: p.join(tmpDir.path, 'settings.json'),
          ),
        );
        harness.emitEvent(
          tmpDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.modify,
            path: p.join(tmpDir.path, 'hook_trust.json'),
          ),
        );
        harness.emitEvent(
          tmpDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.create,
            path: p.join(tmpDir.path, 'hooks.json.tmp'),
          ),
        );
        async.elapse(const Duration(milliseconds: 400));
        expect(changes, 0);

        // Atomic-save burst: delete target -> rename tmp->target -> modify target.
        harness.emitEvent(
          tmpDir.path,
          HooksWatchEvent(kind: HooksWatchEventKind.delete, path: targetFile),
        );
        async.elapse(const Duration(milliseconds: 40));
        harness.emitEvent(
          tmpDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.move,
            path: p.join(tmpDir.path, 'hooks.json.tmp'),
            destination: targetFile,
          ),
        );
        async.elapse(const Duration(milliseconds: 40));
        harness.emitEvent(
          tmpDir.path,
          HooksWatchEvent(kind: HooksWatchEventKind.modify, path: targetFile),
        );

        // Debounce resets on each matching event: not fired yet at 179ms.
        async.elapse(const Duration(milliseconds: 179));
        expect(changes, 0);

        async.elapse(const Duration(milliseconds: 1));
        expect(changes, 1);
      });
    });

    test('honors case-insensitive filename matching on Windows and case-sensitive on POSIX', () {
      expect(
        HooksConfigFileWatcher.matchesFileName(
          p.join(tmpDir.path, 'HOOKS.JSON'),
          'hooks.json',
          caseInsensitive: true,
        ),
        isTrue,
      );
      expect(
        HooksConfigFileWatcher.matchesFileName(
          p.join(tmpDir.path, 'HOOKS.JSON'),
          'hooks.json',
          caseInsensitive: false,
        ),
        isFalse,
      );
      expect(
        HooksConfigFileWatcher.matchesFileName(
          p.join(tmpDir.path, 'hooks.json'),
          'hooks.json',
          caseInsensitive: false,
        ),
        isTrue,
      );

      fakeAsync((async) {
        var changes = 0;
        final watcher = HooksConfigFileWatcher(
          filePath: p.join(tmpDir.path, 'hooks.json'),
          onChange: () => changes++,
          debounce: const Duration(milliseconds: 50),
          caseInsensitiveMatch: true,
          watchDirectory: harness.watchDir,
          directoryExistsSync: harness.directoryExistsSync,
        )..start();
        addTearDown(watcher.dispose);

        harness.emitEvent(
          tmpDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.move,
            path: p.join(tmpDir.path, 'tmp.json'),
            destination: p.join(tmpDir.path, 'HOOKS.JSON'),
          ),
        );
        async.elapse(const Duration(milliseconds: 50));
        expect(changes, 1);
      });
    });

    test('tracks missing .polyglot directory creation, directory replacement, mtime noise, and delete', () {
      fakeAsync((async) {
        final wsDir = Directory(p.join(tmpDir.path, 'ws'))..createSync();
        final polyglotDir = Directory(p.join(wsDir.path, '.polyglot'));
        var changes = 0;

        late final HooksConfigFileWatcher watcher;
        watcher = HooksConfigFileWatcher(
          filePath: p.join(polyglotDir.path, 'hooks.json'),
          onChange: () {
            changes++;
            watcher.reconcile();
          },
          debounce: const Duration(milliseconds: 50),
          keepAncestorWatchWhenTargetExists: true,
          watchDirectory: harness.watchDir,
          directoryExistsSync: harness.directoryExistsSync,
        )..start();
        addTearDown(watcher.dispose);

        // Initially .polyglot does not exist: watches workspace root only.
        expect(watcher.isWatchingAncestorDir, isTrue);
        expect(watcher.isWatchingTargetDir, isFalse);
        expect(harness.activeCount(wsDir.path), 1);
        expect(harness.activeCount(polyglotDir.path), 0);

        // Create .polyglot -> ancestor event attaches child watcher & triggers reload.
        polyglotDir.createSync();
        harness.emitEvent(
          wsDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.create,
            path: polyglotDir.path,
          ),
        );
        async.elapse(const Duration(milliseconds: 50));
        expect(watcher.isWatchingTargetDir, isTrue);
        expect(harness.activeCount(polyglotDir.path), 1);
        expect(changes, 1);

        // Directory mtime modify on .polyglot while child is already watched
        // must NOT trigger spurious reloads.
        harness.emitEvent(
          wsDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.modify,
            path: polyglotDir.path,
          ),
        );
        async.elapse(const Duration(milliseconds: 200));
        expect(changes, 1);

        // In-place directory replacement (move .polyglot.new -> .polyglot)
        // followed by late onDone/onError on the replaced handle must attach
        // a fresh watcher and stay alive (R1 regression guard).
        final oldTargetController = harness.controllerAt(polyglotDir.path, 0);
        harness.emitEvent(
          wsDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.move,
            path: p.join(wsDir.path, '.polyglot.new'),
            destination: polyglotDir.path,
          ),
        );
        async.flushMicrotasks();
        expect(harness.callCount(polyglotDir.path), 2);
        expect(watcher.isWatchingTargetDir, isTrue);

        // Stale close on old handle after replacement must not poison new handle.
        unawaited(oldTargetController.close());
        async.elapse(const Duration(milliseconds: 100));
        expect(watcher.isWatchingTargetDir, isTrue);
        expect(harness.activeCount(polyglotDir.path), 1);
        expect(changes, 2);

        // Deleting .polyglot immediately detaches child handle so Windows
        // deletion can complete cleanly, then schedules a reload.
        harness.emitEvent(
          wsDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.delete,
            path: polyglotDir.path,
          ),
        );
        async.flushMicrotasks();
        expect(watcher.isWatchingTargetDir, isFalse);
        expect(harness.activeCount(polyglotDir.path), 0);
        async.elapse(const Duration(milliseconds: 50));
        expect(changes, 3);
      });
    });

    test('latches Win32 errno 5 watch errors once, reports degradation, and prevents spin loops', () {
      fakeAsync((async) {
        final wsDir = Directory(p.join(tmpDir.path, 'ws_eacces'))..createSync();
        final polyglotDir = Directory(p.join(wsDir.path, '.polyglot'))
          ..createSync();
        var changes = 0;
        final reportedErrors = <(String, Object)>[];

        late final HooksConfigFileWatcher watcher;
        watcher = HooksConfigFileWatcher(
          filePath: p.join(polyglotDir.path, 'hooks.json'),
          onChange: () {
            changes++;
            // Automatic reload calls reconcile() without resetFailureLatch.
            watcher.reconcile();
          },
          debounce: const Duration(milliseconds: 50),
          keepAncestorWatchWhenTargetExists: true,
          onWatchError: (dirPath, err) => reportedErrors.add((dirPath, err)),
          watchDirectory: harness.watchDir,
          directoryExistsSync: harness.directoryExistsSync,
        )..start();
        addTearDown(watcher.dispose);

        expect(harness.callCount(polyglotDir.path), 1);
        expect(harness.activeCount(polyglotDir.path), 1);

        // Simulate persistent Win32 STATUS_DELETE_PENDING / EACCES (errno 5)
        // stream failure while directory still exists.
        const eacces = FileSystemException(
          'Directory listing failed',
          '',
          OSError('Access is denied', 5),
        );
        harness.setSyncWatchError(polyglotDir.path, eacces);
        harness.emitError(polyglotDir.path, eacces);
        async.flushMicrotasks();

        // Handle must be released immediately and error reported exactly once.
        expect(watcher.isWatchingTargetDir, isFalse);
        expect(harness.activeCount(polyglotDir.path), 0);
        expect(reportedErrors, hasLength(1));

        // Debounced onChange runs once; reconcile() must honor the failure
        // latch and NOT re-attempt Directory.watch() in a loop.
        async.elapse(const Duration(milliseconds: 500));
        expect(changes, 1);
        expect(harness.callCount(polyglotDir.path), 1);
        expect(reportedErrors, hasLength(1));

        // Directory mtime noise must NOT break the latch either.
        harness.emitEvent(
          wsDir.path,
          HooksWatchEvent(
            kind: HooksWatchEventKind.modify,
            path: polyglotDir.path,
          ),
        );
        async.elapse(const Duration(milliseconds: 200));
        expect(harness.callCount(polyglotDir.path), 1);

        // Explicit user action (resetFailureLatch: true) refills the budget
        // and re-attaches once the fault clears.
        harness.setSyncWatchError(polyglotDir.path, null);
        watcher.reconcile(resetFailureLatch: true);
        expect(harness.callCount(polyglotDir.path), 2);
        expect(watcher.isWatchingTargetDir, isTrue);
      });
    });

    test('handles synchronous EACCES on existsSync/watch without throwing or leaking', () {
      fakeAsync((async) {
        final polyglotDir = Directory(p.join(tmpDir.path, '.polyglot'))
          ..createSync();
        const eacces = FileSystemException(
          'Access is denied',
          '',
          OSError('Access is denied', 5),
        );
        harness.setExistsError(polyglotDir.path, eacces);

        var changes = 0;
        final reportedErrors = <Object>[];
        final watcher = HooksConfigFileWatcher(
          filePath: p.join(polyglotDir.path, 'hooks.json'),
          onChange: () => changes++,
          debounce: const Duration(milliseconds: 50),
          onWatchError: (_, err) => reportedErrors.add(err),
          watchDirectory: harness.watchDir,
          directoryExistsSync: harness.directoryExistsSync,
        )..start();
        addTearDown(watcher.dispose);

        expect(watcher.isWatchingTargetDir, isFalse);
        expect(watcher.isWatchingAncestorDir, isTrue);
        expect(changes, 0);

        // Clear existsSync error, inject sync watch() error -> latched cleanly.
        harness.setExistsError(polyglotDir.path, null);
        harness.setSyncWatchError(polyglotDir.path, eacces);
        watcher.reconcile(resetFailureLatch: true);
        expect(watcher.isWatchingTargetDir, isFalse);
        expect(harness.callCount(polyglotDir.path), 1);
        expect(reportedErrors, hasLength(1));

        // Subsequent automatic reconcile does NOT re-call watch() or re-log.
        watcher.reconcile();
        expect(harness.callCount(polyglotDir.path), 1);
        expect(reportedErrors, hasLength(1));
      });
    });

    test('dispose cancels pending debounce timer and ignores late async events/errors', () {
      fakeAsync((async) {
        var changes = 0;
        final targetFile = p.join(tmpDir.path, 'hooks.json');
        final watcher = HooksConfigFileWatcher(
          filePath: targetFile,
          onChange: () => changes++,
          debounce: const Duration(milliseconds: 100),
          watchDirectory: harness.watchDir,
          directoryExistsSync: harness.directoryExistsSync,
        )..start();

        harness.emitEvent(
          tmpDir.path,
          HooksWatchEvent(kind: HooksWatchEventKind.modify, path: targetFile),
        );
        async.elapse(const Duration(milliseconds: 50));
        expect(changes, 0);

        // Dispose mid-debounce: timer cancelled, OS subscription detached.
        watcher.dispose();
        expect(watcher.isDisposed, isTrue);
        expect(watcher.isWatching, isFalse);
        expect(harness.activeCount(tmpDir.path), 0);

        // Late events after dispose must be completely ignored.
        harness.emitToAllControllers(
          tmpDir.path,
          HooksWatchEvent(kind: HooksWatchEventKind.modify, path: targetFile),
        );
        async.elapse(const Duration(seconds: 1));
        expect(changes, 0);
      });
    });
  });

  group('HooksConfigService hot-watch fault & race determinism', () {
    late Directory tmpDir;
    late _WatchFaultHarness harness;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('polyglot_hooks_svc_f_');
      harness = _WatchFaultHarness();
    });

    tearDown(() {
      harness.dispose();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('retries once on transient Win32 sharing violation, stops on persistent fault, and logs watch degradation', () async {
      final userFile = File(p.join(tmpDir.path, 'hooks.json'));
      userFile.writeAsStringSync(_hooksJson(id: 'retry-ok'));
      final logBuffer = LogBuffer();
      final pipeline = SessionHookPipeline();
      final service = HooksConfigService(
        userConfigFilePath: userFile.path,
        trustStoreFilePath: p.join(tmpDir.path, 'hook_trust.json'),
        pipeline: pipeline,
        logBuffer: logBuffer,
        watchDebounce: Duration.zero,
        readRetryDelay: Duration.zero,
        watchDirectoryFactory: harness.watchDir,
        readFileAsString: harness.readFileAsString,
      );
      addTearDown(service.dispose);

      // Fail first readAsString (attempt 0), succeed on retry (attempt 1).
      harness.failReadAsString(userFile.path, 1);
      await service.load();
      expect(service.userRules.map((r) => r.id), equals(<String>['retry-ok']));
      expect(service.userWarnings, isEmpty);
      expect(harness.readCallsFor(userFile.path), 2);

      // Persistent fault (fails more than 1 + maxHooksConfigReadRetries):
      // must stop cleanly after 2 attempts and surface warning.
      harness.failReadAsString(userFile.path, 10);
      await service.reload();
      expect(service.userRules, isEmpty);
      expect(service.userWarnings, isNotEmpty);
      expect(service.userWarnings.first, contains('Failed to read hooks.json'));
      expect(
        harness.readCallsFor(userFile.path),
        2 + 1 + maxHooksConfigReadRetries,
      );

      // Watcher exhaustion error must be recorded once in LogBuffer so users
      // know auto-reload degraded and manual Reload re-arms it.
      const eacces = FileSystemException(
        'Access is denied',
        '',
        OSError('Access is denied', 5),
      );
      harness.setSyncWatchError(tmpDir.path, eacces);
      harness.emitError(tmpDir.path, eacces);
      await Future<void>.microtask(() {});
      final degradedLogs = logBuffer.entries
          .where((e) => e.tag == 'hook' && e.message.contains('hot-watch paused'))
          .toList();
      expect(degradedLogs, hasLength(1));
      expect(degradedLogs.first.message, contains('manual Reload'));
    });

    test('suppresses redundant pipeline sync when watcher echoes self-written hooks.json', () async {
      var syncCount = 0;
      final userFile = File(p.join(tmpDir.path, 'hooks.json'));
      final pipeline = SessionHookPipeline();
      final service = HooksConfigService(
        userConfigFilePath: userFile.path,
        trustStoreFilePath: p.join(tmpDir.path, 'hook_trust.json'),
        pipeline: pipeline,
        onPipelineSynced: () => syncCount++,
        watchDebounce: Duration.zero,
        readRetryDelay: Duration.zero,
        watchDirectoryFactory: harness.watchDir,
        readFileAsString: harness.readFileAsString,
      );
      addTearDown(service.dispose);

      await service.load();
      await service.upsertUserRule(
        const HookRuleConfig(
          id: 'self-write-rule',
          name: 'Self Write',
          type: HookRuleType.http,
          events: <HookEventKind>[HookEventKind.afterTurn],
          url: 'https://hooks.example.com/self',
        ),
      );
      final countAfterSelfWrite = syncCount;
      final readsBeforeEcho = harness.readCallsFor(userFile.path);
      final watchReadStarted = harness.armNextReadSignal(userFile.path);

      // Simulate OS watcher echoing our own atomic rename for hooks.json.
      harness.emitEvent(
        tmpDir.path,
        HooksWatchEvent(
          kind: HooksWatchEventKind.move,
          path: p.join(tmpDir.path, 'hooks.json.1.tmp'),
          destination: userFile.path,
        ),
      );

      // Deterministically wait until the watcher-triggered reload actually
      // reads hooks.json, then enqueue a no-op barrier behind it in _ioChain.
      await watchReadStarted.future.timeout(const Duration(seconds: 5));
      await service.setActiveWorkspace(null);

      expect(harness.readCallsFor(userFile.path), readsBeforeEcho + 1);
      expect(syncCount, countAfterSelfWrite);
      expect(
        service.userRules.map((r) => r.id),
        equals(<String>['self-write-rule']),
      );
    });

    test('switching workspaces disposes old watcher and drops in-flight stale reloads cleanly', () async {
      final wsA = Directory(p.join(tmpDir.path, 'ws_a'))..createSync();
      final wsB = Directory(p.join(tmpDir.path, 'ws_b'))..createSync();
      final wsAHooks = File(p.join(wsA.path, '.polyglot', 'hooks.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(_hooksJson(id: 'rule-a'));
      final wsBHooks = File(p.join(wsB.path, '.polyglot', 'hooks.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(_hooksJson(id: 'rule-b'));

      final pipeline = SessionHookPipeline();
      final service = HooksConfigService(
        userConfigFilePath: p.join(tmpDir.path, 'hooks.json'),
        trustStoreFilePath: p.join(tmpDir.path, 'hook_trust.json'),
        pipeline: pipeline,
        watchDebounce: Duration.zero,
        readRetryDelay: Duration.zero,
        watchDirectoryFactory: harness.watchDir,
        readFileAsString: harness.readFileAsString,
      );
      addTearDown(service.dispose);

      await service.load(workspacePath: wsA.path);
      expect(service.workspaceSnapshot!.rules.first.id, 'rule-a');
      expect(harness.activeCount(wsAHooks.parent.path), 1);

      // Gate the in-flight wsA hot-reload read, switch to wsB while it is
      // suspended, then release the gate and verify wsB remains authoritative.
      wsAHooks.writeAsStringSync(_hooksJson(id: 'rule-a-stale'));
      final staleReadStarted = harness.armNextReadSignal(wsAHooks.path);
      final staleReadGate = harness.gateNextRead(wsAHooks.path);
      harness.emitEvent(
        wsAHooks.parent.path,
        HooksWatchEvent(kind: HooksWatchEventKind.modify, path: wsAHooks.path),
      );
      await staleReadStarted.future.timeout(const Duration(seconds: 5));

      final switchFuture = service.setActiveWorkspace(wsB.path);
      staleReadGate.complete();
      await switchFuture;

      expect(harness.activeCount(wsAHooks.parent.path), 0);
      expect(harness.activeCount(wsA.path), 0);
      expect(harness.activeCount(wsBHooks.parent.path), 1);
      expect(p.equals(service.workspaceSnapshot!.workspacePath, wsB.path), isTrue);
      expect(service.workspaceSnapshot!.rules.first.id, 'rule-b');
    });
  });

  group('HooksConfigService real OS hot-watch integration', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('polyglot_hooks_os_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('auto-reloads user hooks.json on atomic rename replacement and deletion without manual reload()', () async {
      var syncCount = 0;
      final logBuffer = LogBuffer();
      final pipeline = SessionHookPipeline();
      final userHooksPath = p.join(tmpDir.path, 'user_hooks.json');
      final service = HooksConfigService(
        userConfigFilePath: userHooksPath,
        trustStoreFilePath: p.join(tmpDir.path, 'user_trust.json'),
        pipeline: pipeline,
        logBuffer: logBuffer,
        onPipelineSynced: () => syncCount++,
        watchDebounce: const Duration(milliseconds: 60),
        readRetryDelay: const Duration(milliseconds: 25),
      );
      addTearDown(service.dispose);

      await service.load();
      expect(service.userRules, isEmpty);
      expect(service.isWatchingUserConfig, isTrue);
      final syncAfterLoad = syncCount;

      // Simulate atomic save (write temp file -> rename over hooks.json).
      final tmpFile = File(p.join(tmpDir.path, 'user_hooks.json.editor.tmp'));
      tmpFile.writeAsStringSync(_hooksJson(id: 'atomic-user-hook'));
      tmpFile.renameSync(userHooksPath);

      await _waitForCondition(
        service,
        () => service.userRules.any((r) => r.id == 'atomic-user-hook'),
        reason: 'atomic rename hot-reload of user hooks.json',
      );
      expect(syncCount, greaterThan(syncAfterLoad));
      expect(pipeline.collectProtocolSubscriptions(), hasLength(1));
      expect(
        logBuffer.entries.any(
          (e) =>
              e.tag == 'hook' &&
              e.message.contains('Hot-reloaded user hooks.json'),
        ),
        isTrue,
      );

      // Delete user hooks.json -> rules clear automatically.
      File(userHooksPath).deleteSync();
      await _waitForCondition(
        service,
        () => service.userRules.isEmpty,
        reason: 'hot-reload clearing user rules after deletion',
      );
      expect(pipeline.collectProtocolSubscriptions(), isEmpty);
    });

    test('auto-discovers newly created .polyglot/hooks.json, revokes trust on edit, and clears on delete', () async {
      final wsDir = Directory(p.join(tmpDir.path, 'workspace'))..createSync();
      final logBuffer = LogBuffer();
      final pipeline = SessionHookPipeline();
      final service = HooksConfigService(
        userConfigFilePath: p.join(tmpDir.path, 'hooks.json'),
        trustStoreFilePath: p.join(tmpDir.path, 'hook_trust.json'),
        pipeline: pipeline,
        logBuffer: logBuffer,
        watchDebounce: const Duration(milliseconds: 60),
        readRetryDelay: const Duration(milliseconds: 25),
      );
      addTearDown(service.dispose);

      await service.load(workspacePath: wsDir.path);
      expect(service.workspaceSnapshot, isNull);
      expect(service.isWatchingWorkspaceConfig, isTrue);

      // Workspace initially had no .polyglot directory -> create it and write hooks.json.
      final polyglotDir = Directory(p.join(wsDir.path, '.polyglot'))
        ..createSync(recursive: true);
      final wsHooksFile = File(p.join(polyglotDir.path, 'hooks.json'));
      wsHooksFile.writeAsStringSync(_hooksJson(id: 'ws-auto-1'));

      await _waitForCondition(
        service,
        () =>
            service.workspaceSnapshot != null &&
            service.workspaceSnapshot!.rules.any((r) => r.id == 'ws-auto-1'),
        reason: 'auto-discovery of newly created .polyglot/hooks.json',
      );
      expect(service.workspaceSnapshot!.isTrusted, isFalse);
      expect(service.hasPendingWorkspaceTrust, isTrue);

      // Trust current hash, then atomically replace file -> trust must auto-revoke.
      await service.trustActiveWorkspaceHooks();
      expect(service.workspaceSnapshot!.isTrusted, isTrue);

      final tmpWsFile = File(p.join(polyglotDir.path, 'hooks.json.tmp'));
      tmpWsFile.writeAsStringSync(
        _hooksJson(id: 'ws-auto-2', args: const <String>['{"action":"reject"}']),
      );
      tmpWsFile.renameSync(wsHooksFile.path);

      await _waitForCondition(
        service,
        () =>
            service.workspaceSnapshot != null &&
            service.workspaceSnapshot!.rules.any((r) => r.id == 'ws-auto-2') &&
            !service.workspaceSnapshot!.isTrusted,
        reason: 'auto-reload and SHA-256 trust invalidation on workspace edit',
      );
      expect(service.hasPendingWorkspaceTrust, isTrue);
      expect(
        logBuffer.entries.any(
          (e) =>
              e.tag == 'hook' &&
              e.message.contains('Hot-reloaded workspace .polyglot/hooks.json'),
        ),
        isTrue,
      );

      // Delete .polyglot/hooks.json -> snapshot clears automatically.
      wsHooksFile.deleteSync();
      await _waitForCondition(
        service,
        () => service.workspaceSnapshot == null,
        reason: 'clearing workspace snapshot when .polyglot/hooks.json deleted',
      );
    });
  });
}
