import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/keyring/keyring_sidecar_service.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot_core/polyglot_core.dart';

final class _FakeIOSink implements IOSink {
  bool closed = false;
  final Completer<void> closedCompleter = Completer<void>();

  @override
  Encoding encoding = utf8;

  @override
  void add(List<int> data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) async {}

  @override
  Future<void> close() async {
    closed = true;
    if (!closedCompleter.isCompleted) closedCompleter.complete();
  }

  @override
  Future<void> get done => closedCompleter.future;

  @override
  Future<void> flush() async {}

  @override
  void write(Object? object) {}

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) {}

  @override
  void writeCharCode(int charCode) {}

  @override
  void writeln([Object? object = '']) {}
}

final class _FakeProcess implements Process {
  final StreamController<List<int>> stdoutController =
      StreamController<List<int>>();
  final StreamController<List<int>> stderrController =
      StreamController<List<int>>();
  final _FakeIOSink fakeStdin = _FakeIOSink();
  final Completer<int> exitCompleter = Completer<int>();
  bool killed = false;

  void emitStderr(String line) {
    stderrController.add(utf8.encode('$line\n'));
  }

  @override
  Future<int> get exitCode => exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!exitCompleter.isCompleted) exitCompleter.complete(0);
    return true;
  }

  @override
  int get pid => 42424;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  IOSink get stdin => fakeStdin;

  @override
  Stream<List<int>> get stdout => stdoutController.stream;
}

void main() {
  group('KeyringSidecarService', () {
    test('degrades gracefully to unavailable when binary is not found', () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_kr_missing_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final service = KeyringSidecarService(
        dataDirPath: p.join(tmp.path, 'keyring'),
        environment: const <String, String>{'PATH': ''},
        resolvedExecutablePath: p.join(tmp.path, 'bin', 'polyglot'),
      );
      addTearDown(service.dispose);

      final started = await service.ensureStarted();
      expect(started, isFalse);
      expect(service.status, KeyringSidecarStatus.unavailable);
      expect(service.isReady, isFalse);
      expect(service.controlClient, isNull);
      expect(service.dataClient, isNull);
      expect(service.externalMcpDispatcher, isNull);
      expect(service.statusMessage, contains('POLYGLOT_KEYRING_BIN'));
    });

    test(
      'starts daemon, parses loopback URI, loads loopback.token without logging it, and exits on stdin EOF',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_kr_ok_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final fakeBin = File(
          p.join(
            tmp.path,
            Platform.isWindows ? 'polyglot-keyring.exe' : 'polyglot-keyring',
          ),
        )..writeAsStringSync('stub');
        final dataDir = p.join(tmp.path, 'keyring');
        final logBuffer = LogBuffer();
        addTearDown(logBuffer.dispose);

        final fakeProc = _FakeProcess();
        unawaited(
          fakeProc.fakeStdin.closedCompleter.future.then((_) {
            if (!fakeProc.exitCompleter.isCompleted) {
              fakeProc.exitCompleter.complete(0);
            }
          }),
        );

        String? capturedExecutable;
        List<String>? capturedArgs;
        Uri? capturedUri;
        String? capturedToken;

        const secretToken = 'super-high-entropy-loopback-token-xyz';

        final service = KeyringSidecarService(
          dataDirPath: dataDir,
          logBuffer: logBuffer,
          environment: <String, String>{
            'POLYGLOT_KEYRING_BIN': fakeBin.path,
            'PATH': '',
          },
          resolvedExecutablePath: p.join(tmp.path, 'other', 'polyglot'),
          processStarter: (executable, arguments, {environment}) async {
            capturedExecutable = executable;
            capturedArgs = arguments;
            Directory(dataDir).createSync(recursive: true);
            File(p.join(dataDir, 'loopback.token')).writeAsStringSync(
              '$secretToken\n',
            );
            scheduleMicrotask(() {
              fakeProc.emitStderr(
                'polyglot-keyring loopback HTTP listening on http://127.0.0.1:49152 '
                '(bearer token file: ${p.join(dataDir, 'loopback.token')})',
              );
            });
            return fakeProc;
          },
          clientFactory: (uri, token) {
            capturedUri = uri;
            capturedToken = token;
            return (
              controlClient: LoopbackHttpKeyringClient.controlOnly(
                baseUri: uri,
                bearerToken: token,
              ),
              dataClient: LoopbackHttpKeyringClient.dataOnly(
                baseUri: uri,
                bearerToken: token,
              ),
            );
          },
        );
        addTearDown(service.dispose);

        final started = await service.ensureStarted();
        expect(started, isTrue);
        expect(service.status, KeyringSidecarStatus.ready);
        expect(service.isReady, isTrue);
        expect(capturedExecutable, fakeBin.path);
        expect(
          capturedArgs,
          equals(<String>[
            '--data-dir',
            dataDir,
            'serve',
            '--listen-loopback',
            '127.0.0.1:0',
            '--exit-on-stdin-eof',
          ]),
        );
        expect(capturedUri, Uri.parse('http://127.0.0.1:49152'));
        expect(capturedToken, secretToken);
        expect(service.controlClient, isNotNull);
        expect(service.dataClient, isNotNull);
        expect(service.externalMcpDispatcher, isNotNull);

        // Verify plane isolation between controlClient and dataClient.
        await expectLater(
          () => (service.dataClient! as LoopbackHttpKeyringClient).vaultStatus(),
          throwsA(
            isA<KeyringGatewayException>().having(
              (e) => e.code,
              'code',
              'plane_forbidden',
            ),
          ),
        );

        // Verify secret token never appears in any log entry or status message.
        for (final entry in logBuffer.entries) {
          expect(entry.message, isNot(contains(secretToken)));
        }
        expect(service.statusMessage, isNull);

        // Graceful shutdown closes stdin without force-killing.
        await service.stop();
        expect(fakeProc.fakeStdin.closed, isTrue);
        expect(fakeProc.killed, isFalse);
        expect(service.status, KeyringSidecarStatus.stopped);
        expect(service.controlClient, isNull);
        expect(service.dataClient, isNull);
      },
    );
  });
}
