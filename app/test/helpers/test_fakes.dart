import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:polyglot/infra/computer_use_safety.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/infra/quick_prompt_hotkey.dart';

/// Shared no-op [ProcessRunner] for tests that do not spawn real child
/// processes. Configure [executablePrefix] (e.g. `'/bin/'`) or [foundPaths]
/// when callers expect `findExecutable` to resolve specific binaries.
base class NoopProcessRunner implements ProcessRunner {
  const NoopProcessRunner({
    this.executablePrefix,
    this.foundPaths,
    this.stdoutByExecutable,
    this.runOutput = const CommandOutput(exitCode: 0, stdout: '', stderr: ''),
  });

  final String? executablePrefix;
  final Map<String, String?>? foundPaths;
  final Map<String, String>? stdoutByExecutable;
  final CommandOutput runOutput;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async {
    final map = foundPaths;
    if (map != null) return map[command];
    final prefix = executablePrefix;
    if (prefix != null) return '$prefix$command';
    return null;
  }

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async {
    final byExec = stdoutByExecutable;
    if (byExec != null && byExec.containsKey(executable)) {
      return CommandOutput(
        exitCode: runOutput.exitCode,
        stdout: byExec[executable]!,
        stderr: runOutput.stderr,
      );
    }
    return runOutput;
  }

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnsupportedError('NoopProcessRunner.start is not supported');
}

/// Mutable [NoopProcessRunner] that records `start()` attempts.
final class CountingProcessRunner implements ProcessRunner {
  CountingProcessRunner({
    this.executablePrefix = '/fake/',
    this.runOutput = const CommandOutput(
      exitCode: 0,
      stdout: '1.5.25',
      stderr: '',
    ),
  });

  final String? executablePrefix;
  final CommandOutput runOutput;
  int startCount = 0;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => executablePrefix == null ? null : '$executablePrefix$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => runOutput;

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    startCount++;
    throw UnsupportedError('Pure-Dart ACP subprocess spawn is retired');
  }
}

/// Restores real `dart:io` loopback sockets when `testWidgets` is present in
/// the same test file (Flutter's `TestWidgetsFlutterBinding` intercepts all
/// `HttpClient` calls with HTTP 400 by default).
final class PassthroughHttpOverrides extends HttpOverrides {}

/// Shared in-memory [ComputerUseOverlayBridge] spy.
final class FakeOverlayBridge implements ComputerUseOverlayBridge {
  int showCalls = 0;
  int hideCalls = 0;
  bool visible = false;

  int get showCount => showCalls;
  int get hideCount => hideCalls;

  @override
  Future<void> show({int colorArgb = 0xFFF06428}) async {
    showCalls++;
    visible = true;
  }

  @override
  Future<void> hide() async {
    hideCalls++;
    visible = false;
  }
}

/// Shared in-memory [GlobalHotkeyBackend] stub.
final class FakeGlobalHotkeyBackend implements GlobalHotkeyBackend {
  FakeGlobalHotkeyBackend({
    this.supported = true,
    this.failingAccelerators = const <String>{},
    this.requirePlusInAccelerator = false,
  });

  final bool supported;
  final Set<String> failingAccelerators;
  final bool requirePlusInAccelerator;
  final Map<int, String> registered = <int, String>{};
  final Map<int, void Function(int)> listeners = <int, void Function(int)>{};
  int _nextShortcutId = 1;
  int _nextListenerId = 1;

  Map<int, String> get active => registered;
  Map<int, String> get activeShortcuts => registered;

  @override
  bool get isSupported => supported;

  @override
  bool isValidAccelerator(String accelerator) {
    final trimmed = accelerator.trim();
    if (trimmed.isEmpty) return false;
    if (requirePlusInAccelerator) {
      return trimmed.contains('+') && trimmed.length >= 3;
    }
    return true;
  }

  @override
  int? registerGlobal(String accelerator, {String? description}) {
    if (failingAccelerators.contains(accelerator)) return null;
    final id = _nextShortcutId++;
    registered[id] = accelerator;
    return id;
  }

  @override
  bool unregisterById(int shortcutId) => registered.remove(shortcutId) != null;

  @override
  int addActivatedListener(void Function(int shortcutId) onActivated) {
    final id = _nextListenerId++;
    listeners[id] = onActivated;
    return id;
  }

  @override
  void removeListener(int listenerId) {
    listeners.remove(listenerId);
  }

  void emitActivated(int shortcutId) {
    for (final cb in List<void Function(int)>.of(listeners.values)) {
      cb(shortcutId);
    }
  }

  void fireActive() {
    for (final id in List<int>.of(registered.keys)) {
      emitActivated(id);
    }
  }
}

/// Posts a JSON-RPC payload to a loopback `/mcp` HTTP endpoint bypassing
/// Flutter's widget-test `HttpOverrides`.
Future<Map<String, Object?>> postMcpJson(
  int port,
  String token,
  Map<String, Object?> payload, {
  String statusKey = 'status',
}) => HttpOverrides.runWithHttpOverrides(() async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port/mcp'));
    req.headers.contentType = ContentType.json;
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.write(jsonEncode(payload));
    final resp = await req.close();
    final body = await utf8.decodeStream(resp);
    return <String, Object?>{
      statusKey: resp.statusCode,
      'body': body.isNotEmpty && body.startsWith('{') ? jsonDecode(body) : body,
    };
  } finally {
    client.close(force: true);
  }
}, PassthroughHttpOverrides());

/// Waits deterministically for [predicate] to become true by listening to
/// optional [triggers] (streams) or periodic zero-drift [Timer] checks without
/// `Future.delayed` sleeps.
Future<void> waitUntilCondition(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  List<Stream<Object?>> triggers = const <Stream<Object?>>[],
  String? reason,
}) async {
  if (predicate()) return;
  final completer = Completer<void>();
  final subs = <StreamSubscription<Object?>>[];
  Timer? poll;
  Timer? deadline;

  void finish([Object? error]) {
    if (completer.isCompleted) return;
    poll?.cancel();
    deadline?.cancel();
    for (final sub in subs) {
      unawaited(sub.cancel());
    }
    if (error != null) {
      completer.completeError(error);
    } else {
      completer.complete();
    }
  }

  void check() {
    if (predicate()) finish();
  }

  for (final stream in triggers) {
    subs.add(stream.listen((_) => check(), onError: (_) => check()));
  }
  poll = Timer.periodic(const Duration(milliseconds: 5), (_) => check());
  deadline = Timer(timeout, () {
    finish(
      TimeoutException(
        reason ?? 'Condition not met within ${timeout.inMilliseconds}ms',
        timeout,
      ),
    );
  });
  scheduleMicrotask(check);
  return completer.future;
}
