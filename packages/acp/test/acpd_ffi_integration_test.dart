import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:test/test.dart';

void main() {
  final bindings = AcpdFfiBindings.tryOpen();

  group('Rust acpd-ffi Engine integration', () {
    test('loads protocol version and parses declarative provider YAML manifests', () {
      if (bindings == null) {
        markTestSkipped('acpd_ffi shared library not built/found on this machine');
        return;
      }
      final runtime = AcpdFfiRuntime.tryCreate();
      expect(runtime, isNotNull);
      addTearDown(runtime!.dispose);

      expect(runtime.protocolVersion, 1);

      const sampleYaml = '''
schema_version: 1
id: agy
name: Antigravity
provider_kind: antigravity
is_built_in: true
launch:
  command: agy
  args: [acp]
''';
      final manifest = runtime.parseProviderManifestYaml(sampleYaml);
      expect(manifest['id'], 'agy');
      expect(manifest['name'], 'Antigravity');
      expect(manifest['provider_kind'], 'antigravity');
    });

    test(
      'Embedded Node/Hub Protocol v1 engine pushes ack, inventory, and snapshot over NativeCallable.listener',
      () async {
        if (bindings == null) {
          markTestSkipped('acpd_ffi shared library not built/found on this machine');
          return;
        }
        const agyYaml = '''
schema_version: 1
id: agy
name: Antigravity
provider_kind: antigravity
is_built_in: true
launch:
  command: agy
  args: [acp]
''';
        final runtime = AcpdFfiRuntime.tryCreate(
          nodeId: 'dart-ffi-engine-test',
          nodeName: 'Dart Embedded Engine',
          manifestsYaml: const [agyYaml],
        );
        expect(runtime, isNotNull);
        addTearDown(runtime!.dispose);

        final reg = runtime.getNodeRegisterEnvelope();
        expect(reg['type'], 'node.register');
        final regPayload = reg['payload']! as Map<String, Object?>;
        expect(regPayload['nodeId'], 'dart-ffi-engine-test');
        expect(regPayload['kind'], 'desktop');

        final ackCompleter = Completer<Map<String, Object?>>();
        final snapCompleter = Completer<Map<String, Object?>>();
        final sub = runtime.engineEvents.listen((env) {
          if (env['type'] == 'ack' &&
              env['correlationId'] == 'dart-create-1' &&
              !ackCompleter.isCompleted) {
            ackCompleter.complete(env);
          } else if (env['type'] == 'session.snapshot' &&
              !snapCompleter.isCompleted) {
            snapCompleter.complete(env);
          }
        });
        addTearDown(sub.cancel);

        runtime.sendEngineEnvelope(<String, Object?>{
          'version': 1,
          'id': 'dart-create-1',
          'type': 'session.create',
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'payload': <String, Object?>{
            'workspacePath': Directory.current.path,
            'agentId': 'agy',
            'title': 'Dart FFI Hub Session',
          },
        });

        final ack = await ackCompleter.future.timeout(const Duration(seconds: 5));
        final ackPayload = ack['payload']! as Map<String, Object?>;
        final session = ackPayload['session']! as Map<String, Object?>;
        final sessionId = session['id']! as String;
        expect(session['title'], 'Dart FFI Hub Session');

        runtime.sendEngineEnvelope(<String, Object?>{
          'version': 1,
          'id': 'dart-sub-1',
          'type': 'session.subscribe',
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'payload': <String, Object?>{'sessionId': sessionId},
        });

        final snap = await snapCompleter.future.timeout(const Duration(seconds: 5));
        final snapPayload = snap['payload']! as Map<String, Object?>;
        final header = snapPayload['header']! as Map<String, Object?>;
        expect(header['id'], sessionId);
      },
    );
  });
}
