import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('StreamingDeltaCoalescer', () {
    test('classifies streaming vs structural ops and coalesces, flushes, and disposes deterministically', () {
      expect(
        StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(const <Object?>[
          <String, Object?>{'op': 'text_append', 'delta': 'hello'},
          <String, Object?>{'op': 'usage_update', 'usage': <String, Object?>{}},
          <String, Object?>{
            'op': 'tool_call_patch',
            'id': 'tc-1',
            'terminalOutputDelta': 'line 1\n',
          },
        ]),
        isTrue,
      );
      // Non-canonical removed ops, structural fields (including terminalExitCode),
      // mixed ops, empty, or malformed inputs must flush immediately.
      for (final structuralCase in const <List<Object?>>[
        <Object?>[
          <String, Object?>{'op': 'thought_append', 'delta': 'legacy'},
        ],
        <Object?>[
          <String, Object?>{'op': 'tool_output_append', 'delta': 'legacy'},
        ],
        <Object?>[
          <String, Object?>{
            'op': 'tool_call_patch',
            'id': 'tc-1',
            'terminalOutputDelta': 'done\n',
            'terminalExitCode': 0,
          },
        ],
        <Object?>[
          <String, Object?>{
            'op': 'tool_call_patch',
            'id': 'tc-1',
            'terminalOutputDelta': 'done\n',
            'status': 'completed',
          },
        ],
        <Object?>[
          <String, Object?>{'op': 'text_append', 'delta': 'hello'},
          <String, Object?>{'op': 'plan_replace', 'entries': <Object?>[]},
        ],
        <Object?>[],
        <Object?>['not-a-map', <String, Object?>{'op': '   '}],
      ]) {
        expect(
          StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(structuralCase),
          isFalse,
        );
      }

      // Duration.zero flushes synchronously.
      final syncEvents = <HubMirrorChangeEvent>[];
      final syncCoalescer = StreamingDeltaCoalescer(
        window: Duration.zero,
        onFlush: syncEvents.add,
      );
      syncCoalescer.scheduleStreaming('node-1', 'sess-a');
      expect(syncEvents, hasLength(1));
      expect(syncEvents.single.isStructural, isFalse);
      syncCoalescer.dispose();

      // Default leading-edge window coalescing + scoped/node/preserve/global structural flushes + dispose.
      fakeAsync((async) {
        final events = <HubMirrorChangeEvent>[];
        final coalescer = StreamingDeltaCoalescer(onFlush: events.add);

        coalescer.scheduleStreaming('node-1', 'sess-a');
        async.elapse(const Duration(milliseconds: 10));
        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.scheduleStreaming('node-1', 'sess-b');

        async.elapse(const Duration(milliseconds: 9));
        expect(events, isEmpty);

        async.elapse(const Duration(milliseconds: 1));
        expect(events.map((e) => (e.sessionId, e.isStructural)), [
          ('sess-a', false),
        ]);

        async.elapse(const Duration(milliseconds: 10));
        expect(events.last.sessionId, 'sess-b');

        // Scoped flush cancels (node-1, sess-a); node flush cancels sess-b; node-2 survives.
        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.scheduleStreaming('node-1', 'sess-b');
        coalescer.scheduleStreaming('node-2', 'sess-c');
        coalescer.flushStructural(nodeId: 'node-1', sessionId: 'sess-a');
        coalescer.flushStructural(nodeId: 'node-1');
        expect(events.length, 4);
        expect(events.last.isStructural, isTrue);

        async.elapse(kDefaultStreamingCoalesceWindow);
        expect(events.last.nodeId, 'node-2');
        expect(events.last.isStructural, isFalse);

        // preserveNodeId keeps preserved node timers alive; global flush & dispose cancel all.
        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.scheduleStreaming('node-2', 'sess-c');
        coalescer.flushStructural(preserveNodeId: 'node-1');
        async.elapse(kDefaultStreamingCoalesceWindow);
        expect(events.last.nodeId, 'node-1');

        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.flushStructural();
        final beforeDisposeCount = events.length;
        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.dispose();
        coalescer.scheduleStreaming('node-1', 'sess-a');
        coalescer.flushStructural(nodeId: 'node-1', sessionId: 'sess-a');
        async.elapse(const Duration(milliseconds: 100));
        expect(events.length, beforeDisposeCount);
      });
    });

    test('parsePlanSteps normalizes entries/steps/plan, empty clears, and non-list nulls', () {
      final parsedEntries = StreamingDeltaCoalescer.parsePlanSteps(const <Object?>[
        <Object?, Object?>{'content': 'Inspect repo', 'status': 'completed'},
        'ignored-non-map',
      ]);
      expect(parsedEntries, hasLength(1));
      expect(parsedEntries!.single['content'], 'Inspect repo');
      expect(() => parsedEntries.add(<String, Object?>{}), throwsUnsupportedError);
      expect(
        () => parsedEntries.single['status'] = 'mutated',
        throwsUnsupportedError,
      );

      expect(StreamingDeltaCoalescer.parsePlanSteps(const <Object?>[]), isEmpty);
      for (final invalid in const <Object?>[null, 'not-a-list', <String, Object?>{}, 42]) {
        expect(StreamingDeltaCoalescer.parsePlanSteps(invalid), isNull);
      }
    });
  });

  group('WorkspacePathGuard', () {
    late Directory sandboxDir;
    late Directory workspaceDir;
    late Directory outsideDir;

    setUp(() {
      sandboxDir = Directory.systemTemp.createTempSync('polyglot_core_path_guard_');
      workspaceDir = Directory(p.join(sandboxDir.path, 'workspace'))
        ..createSync(recursive: true);
      outsideDir = Directory(p.join(sandboxDir.path, 'outside'))
        ..createSync(recursive: true);
    });

    tearDown(() {
      if (sandboxDir.existsSync()) sandboxDir.deleteSync(recursive: true);
    });

    test('allows in-workspace existing/new paths and rejects traversal, sibling prefix, null bytes, and empty inputs', () {
      final nestedFile = File(p.join(workspaceDir.path, 'lib', 'src', 'a.dart'))
        ..createSync(recursive: true);
      final siblingDir = Directory(p.join(sandboxDir.path, 'workspace_evil'))
        ..createSync(recursive: true);
      final siblingSecret = File(p.join(siblingDir.path, 'secret.txt'))
        ..writeAsStringSync('nope');

      final expected = p.normalize(nestedFile.resolveSymbolicLinksSync());
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: p.join('lib', 'src', 'a.dart'),
        ),
        expected,
      );
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          rawPath: nestedFile.path,
        ),
        expected,
      );

      final canonicalRoot = p.normalize(workspaceDir.resolveSymbolicLinksSync());
      expect(
        WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[workspaceDir.path],
          workspacePath: workspaceDir.path,
          rawPath: p.join('new_dir', 'nested', 'draft.dart'),
        ),
        p.normalize(p.join(canonicalRoot, 'new_dir', 'nested', 'draft.dart')),
      );

      final rejectedInputs = <({List<String> roots, String? ws, String raw})>[
        (roots: <String>[workspaceDir.path], ws: workspaceDir.path, raw: p.join('..', 'outside', 'secret.txt')),
        (roots: <String>[workspaceDir.path], ws: workspaceDir.path, raw: p.join('nested', '..', '..', 'outside', 'secret.txt')),
        (roots: <String>[workspaceDir.path], ws: null, raw: siblingSecret.path),
        (roots: <String>[workspaceDir.path], ws: workspaceDir.path, raw: 'lib/a.dart\u0000.txt'),
        (roots: <String>[workspaceDir.path], ws: '${workspaceDir.path}\u0000', raw: 'lib/a.dart'),
        (roots: <String>[workspaceDir.path], ws: null, raw: '   '),
        (roots: const <String>[], ws: null, raw: 'lib/a.dart'),
      ];
      for (final c in rejectedInputs) {
        expect(
          WorkspacePathGuard.resolveSafePath(
            allowedRoots: c.roots,
            workspacePath: c.ws,
            rawPath: c.raw,
          ),
          isNull,
          reason: 'Expected rejection for ${c.raw}',
        );
      }
    });

    test('rejects symlink escapes and broken links while allowing in-workspace aliases', () {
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
        if (Platform.isWindows && error.osError?.errorCode == 1314) {
          markTestSkipped(
            'Skipping symlink escape test: OS requires privilege to create symlinks ($error)',
          );
          return;
        }
        rethrow;
      }

      for (final raw in <String>[
        'escape_file.txt',
        p.join('escape_dir', 'secret.txt'),
        p.join('escape_dir', 'new_subdir', 'payload.txt'),
        'broken_link.txt',
      ]) {
        expect(
          WorkspacePathGuard.resolveSafePath(
            allowedRoots: <String>[workspaceDir.path],
            workspacePath: workspaceDir.path,
            rawPath: raw,
          ),
          isNull,
          reason: 'Expected symlink rejection for $raw',
        );
      }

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
