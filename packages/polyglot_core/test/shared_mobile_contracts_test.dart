import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('StreamingDeltaCoalescer', () {
    test('exports canonical 20ms default coalescing window', () {
      expect(
        kDefaultStreamingCoalesceWindow,
        const Duration(milliseconds: 20),
      );
    });

    test('classifies streaming-only vs structural delta ops accurately', () {
      expect(
        StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(const <Object?>[
          <String, Object?>{'op': 'text_append', 'delta': 'hello'},
          <String, Object?>{'op': 'thought_append', 'delta': 'thinking'},
          <String, Object?>{'op': 'tool_output_append', 'delta': 'ok'},
          <String, Object?>{'op': 'usage_update', 'usage': <String, Object?>{}},
          <String, Object?>{
            'op': 'tool_call_patch',
            'id': 'tc-1',
            'terminalOutputDelta': 'line 1\n',
          },
        ]),
        isTrue,
      );

      // tool_call_patch with any structural field must flush immediately.
      expect(
        StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(const <Object?>[
          <String, Object?>{
            'op': 'tool_call_patch',
            'id': 'tc-1',
            'terminalOutputDelta': 'done\n',
            'status': 'completed',
          },
        ]),
        isFalse,
      );

      // Mixed streaming + structural ops must be classified as structural.
      expect(
        StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(const <Object?>[
          <String, Object?>{'op': 'text_append', 'delta': 'hello'},
          <String, Object?>{'op': 'plan_update', 'steps': <Object?>[]},
        ]),
        isFalse,
      );

      // Empty or malformed op lists are never classified as streaming-only.
      expect(
        StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(const <Object?>[]),
        isFalse,
      );
      expect(
        StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(const <Object?>[
          'not-a-map',
          <String, Object?>{'op': '   '},
        ]),
        isFalse,
      );
    });

    test('coalesces streaming notifications within 20ms without starving', () {
      fakeAsync((async) {
        final events = <HubMirrorChangeEvent>[];
        final coalescer = StreamingDeltaCoalescer(onFlush: events.add);

        coalescer.scheduleStreaming('node-1', 'sess-a');
        async.elapse(const Duration(milliseconds: 10));
        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.scheduleStreaming('node-1', 'sess-b');

        async.elapse(const Duration(milliseconds: 9));
        expect(events, isEmpty);

        // Leading-edge 20ms timer for (node-1, sess-a) fires at t=20ms.
        async.elapse(const Duration(milliseconds: 1));
        expect(events, hasLength(1));
        expect(events.single.nodeId, 'node-1');
        expect(events.single.sessionId, 'sess-a');
        expect(events.single.isStructural, isFalse);

        // Independent (node-1, sess-b) timer fires at t=30ms.
        async.elapse(const Duration(milliseconds: 10));
        expect(events, hasLength(2));
        expect(events.last.nodeId, 'node-1');
        expect(events.last.sessionId, 'sess-b');
        expect(events.last.isStructural, isFalse);

        // Subsequent streaming chunk schedules a fresh window cleanly.
        coalescer.scheduleStreaming('node-1', 'sess-a');
        async.elapse(const Duration(milliseconds: 20));
        expect(events, hasLength(3));
        expect(events.last.sessionId, 'sess-a');

        coalescer.dispose();
      });
    });

    test('flushes immediately when window is Duration.zero', () {
      final events = <HubMirrorChangeEvent>[];
      final coalescer = StreamingDeltaCoalescer(
        window: Duration.zero,
        onFlush: events.add,
      );

      coalescer.scheduleStreaming('node-1', 'sess-a');
      expect(events, hasLength(1));
      expect(events.single.nodeId, 'node-1');
      expect(events.single.sessionId, 'sess-a');
      expect(events.single.isStructural, isFalse);

      coalescer.dispose();
    });

    test('flushStructural cancels covered pending timers and emits immediately', () {
      fakeAsync((async) {
        final events = <HubMirrorChangeEvent>[];
        final coalescer = StreamingDeltaCoalescer(onFlush: events.add);

        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.scheduleStreaming('node-1', 'sess-b');
        coalescer.scheduleStreaming('node-2', 'sess-c');

        // Scoped structural flush cancels only (node-1, sess-a).
        coalescer.flushStructural(nodeId: 'node-1', sessionId: 'sess-a');
        expect(events, hasLength(1));
        expect(events.single.nodeId, 'node-1');
        expect(events.single.sessionId, 'sess-a');
        expect(events.single.isStructural, isTrue);

        // Node-wide structural flush cancels remaining node-1 timers, not node-2.
        coalescer.flushStructural(nodeId: 'node-1');
        expect(events, hasLength(2));
        expect(events.last.nodeId, 'node-1');
        expect(events.last.sessionId, isNull);
        expect(events.last.isStructural, isTrue);

        // Only (node-2, sess-c) should remain pending and fire at 20ms.
        async.elapse(const Duration(milliseconds: 20));
        expect(events, hasLength(3));
        expect(events.last.nodeId, 'node-2');
        expect(events.last.sessionId, 'sess-c');
        expect(events.last.isStructural, isFalse);

        // preserveNodeId keeps timers on the preserved node while cancelling others.
        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.scheduleStreaming('node-2', 'sess-c');
        coalescer.flushStructural(preserveNodeId: 'node-1');
        expect(events, hasLength(4));
        expect(events.last.isStructural, isTrue);

        async.elapse(const Duration(milliseconds: 20));
        expect(events, hasLength(5));
        expect(events.last.nodeId, 'node-1');
        expect(events.last.sessionId, 'sess-a');
        expect(events.last.isStructural, isFalse);

        // Global structural flush cancels everything.
        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.flushStructural();
        expect(events, hasLength(6));
        expect(events.last.nodeId, isNull);
        expect(events.last.sessionId, isNull);
        expect(events.last.isStructural, isTrue);

        async.elapse(const Duration(milliseconds: 50));
        expect(events, hasLength(6));

        coalescer.dispose();
      });
    });

    test('dispose cancels pending timers and ignores subsequent calls', () {
      fakeAsync((async) {
        final events = <HubMirrorChangeEvent>[];
        final coalescer = StreamingDeltaCoalescer(onFlush: events.add);

        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.dispose();

        async.elapse(const Duration(milliseconds: 100));
        expect(events, isEmpty);

        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.flushStructural(nodeId: 'node-1', sessionId: 'sess-a');
        async.elapse(const Duration(milliseconds: 100));
        expect(events, isEmpty);
      });
    });

    test('parsePlanSteps normalizes entries/steps/plan, empty clears, and non-list nulls', () {
      final entriesOp = <String, Object?>{
        'entries': <Object?>[
          <Object?, Object?>{'content': 'Inspect repo', 'status': 'completed'},
          'ignored-non-map',
        ],
      };
      final stepsOp = <String, Object?>{
        'steps': <Object?>[
          <String, Object?>{'title': 'Write tests', 'status': 'in_progress'},
        ],
      };
      final planOp = <String, Object?>{
        'plan': <Object?>[
          <String, Object?>{'step': 'Verify CI', 'status': 'pending'},
        ],
      };

      final parsedEntries = StreamingDeltaCoalescer.parsePlanSteps(
        entriesOp['entries'] ?? entriesOp['steps'] ?? entriesOp['plan'],
      );
      expect(parsedEntries, isNotNull);
      expect(parsedEntries, hasLength(1));
      expect(parsedEntries!.single['content'], 'Inspect repo');
      expect(() => parsedEntries.add(<String, Object?>{}), throwsUnsupportedError);
      expect(
        () => parsedEntries.single['status'] = 'mutated',
        throwsUnsupportedError,
      );

      final parsedSteps = StreamingDeltaCoalescer.parsePlanSteps(
        stepsOp['entries'] ?? stepsOp['steps'] ?? stepsOp['plan'],
      );
      expect(parsedSteps, hasLength(1));
      expect(parsedSteps!.single['title'], 'Write tests');

      final parsedPlan = StreamingDeltaCoalescer.parsePlanSteps(
        planOp['entries'] ?? planOp['steps'] ?? planOp['plan'],
      );
      expect(parsedPlan, hasLength(1));
      expect(parsedPlan!.single['step'], 'Verify CI');

      final cleared = StreamingDeltaCoalescer.parsePlanSteps(const <Object?>[]);
      expect(cleared, isNotNull);
      expect(cleared, isEmpty);

      expect(StreamingDeltaCoalescer.parsePlanSteps(null), isNull);
      expect(StreamingDeltaCoalescer.parsePlanSteps('not-a-list'), isNull);
      expect(
        StreamingDeltaCoalescer.parsePlanSteps(const <String, Object?>{}),
        isNull,
      );
      expect(StreamingDeltaCoalescer.parsePlanSteps(42), isNull);
    });
  });

  group('WorkspacePathGuard', () {
    late Directory sandboxDir;
    late Directory workspaceDir;
    late Directory outsideDir;

    setUp(() {
      sandboxDir = Directory.systemTemp.createTempSync(
        'polyglot_core_path_guard_',
      );
      workspaceDir = Directory(p.join(sandboxDir.path, 'workspace'))
        ..createSync(recursive: true);
      outsideDir = Directory(p.join(sandboxDir.path, 'outside'))
        ..createSync(recursive: true);
    });

    tearDown(() {
      if (sandboxDir.existsSync()) {
        sandboxDir.deleteSync(recursive: true);
      }
    });

    test('allows normal nested paths inside workspace', () {
      final nestedFile = File(p.join(workspaceDir.path, 'lib', 'src', 'a.dart'))
        ..createSync(recursive: true);

      final resolvedRelative = WorkspacePathGuard.resolveSafePath(
        allowedRoots: <String>[workspaceDir.path],
        workspacePath: workspaceDir.path,
        rawPath: p.join('lib', 'src', 'a.dart'),
      );
      final resolvedAbsolute = WorkspacePathGuard.resolveSafePath(
        allowedRoots: <String>[workspaceDir.path],
        rawPath: nestedFile.path,
      );

      final expected = p.normalize(nestedFile.resolveSymbolicLinksSync());
      expect(resolvedRelative, expected);
      expect(resolvedAbsolute, expected);
    });

    test('allows non-existent target files inside workspace', () {
      final resolved = WorkspacePathGuard.resolveSafePath(
        allowedRoots: <String>[workspaceDir.path],
        workspacePath: workspaceDir.path,
        rawPath: p.join('new_dir', 'nested', 'draft.dart'),
      );

      final canonicalRoot = p.normalize(
        workspaceDir.resolveSymbolicLinksSync(),
      );
      expect(
        resolved,
        p.normalize(p.join(canonicalRoot, 'new_dir', 'nested', 'draft.dart')),
      );
    });

    test('rejects lexical traversal and sibling prefix escapes', () {
      final siblingDir = Directory(p.join(sandboxDir.path, 'workspace_evil'))
        ..createSync(recursive: true);
      final siblingSecret = File(p.join(siblingDir.path, 'secret.txt'))
        ..writeAsStringSync('nope');

      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: p.join('..', 'outside', 'secret.txt'),
        ),
        isNull,
      );
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: p.join('nested', '..', '..', 'outside', 'secret.txt'),
        ),
        isNull,
      );
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          rawPath: siblingSecret.path,
        ),
        isNull,
      );
    });

    test('rejects null bytes and empty inputs', () {
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: 'lib/a.dart\u0000.txt',
        ),
        isNull,
      );
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: '${workspaceDir.path}\u0000',
          rawPath: 'lib/a.dart',
        ),
        isNull,
      );
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          rawPath: '   ',
        ),
        isNull,
      );
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: const <String>[],
          rawPath: 'lib/a.dart',
        ),
        isNull,
      );
    });

    test('rejects symlink escapes for existing targets and non-existent children under symlinked dirs', () {
      final outsideSecret = File(p.join(outsideDir.path, 'secret.txt'))
        ..writeAsStringSync('top-secret');
      final fileLinkPath = p.join(workspaceDir.path, 'escape_file.txt');
      final dirLinkPath = p.join(workspaceDir.path, 'escape_dir');
      final brokenLinkPath = p.join(workspaceDir.path, 'broken_link.txt');

      try {
        Link(fileLinkPath).createSync(outsideSecret.path);
        Link(dirLinkPath).createSync(outsideDir.path);
        Link(brokenLinkPath).createSync(
          p.join(workspaceDir.path, 'does_not_exist_target.txt'),
        );
      } on FileSystemException catch (error) {
        // Windows environments without Developer Mode or SeCreateSymbolicLinkPrivilege
        // reject symlink creation with ERROR_PRIVILEGE_NOT_HELD (1314).
        if (Platform.isWindows && error.osError?.errorCode == 1314) {
          markTestSkipped(
            'Skipping symlink escape test: OS requires privilege to create symlinks ($error)',
          );
          return;
        }
        rethrow;
      }

      // Existing symlink pointing outside allowed roots must be rejected.
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: 'escape_file.txt',
        ),
        isNull,
      );

      // Existing file accessed through symlinked directory pointing outside must be rejected.
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: p.join('escape_dir', 'secret.txt'),
        ),
        isNull,
      );

      // Non-existent target under a symlinked directory pointing outside must be rejected.
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: p.join('escape_dir', 'new_subdir', 'payload.txt'),
        ),
        isNull,
      );

      // Broken symlink fails closed.
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: 'broken_link.txt',
        ),
        isNull,
      );

      // In-workspace symlink pointing inside allowed roots remains allowed.
      final safeTarget = File(p.join(workspaceDir.path, 'real.txt'))
        ..writeAsStringSync('ok');
      final safeLinkPath = p.join(workspaceDir.path, 'alias.txt');
      Link(safeLinkPath).createSync(safeTarget.path);
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: 'alias.txt',
        ),
        p.normalize(safeTarget.resolveSymbolicLinksSync()),
      );
    });
  });
}
