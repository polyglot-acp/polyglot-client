import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import '../log_buffer.dart';

/// Maximum time to wait for `polyglot-keyring serve` to emit its bound
/// loopback HTTP address and flush `<data-dir>/loopback.token` at startup.
const Duration kKeyringSidecarStartupTimeout = Duration(seconds: 10);

/// Grace period to wait for `polyglot-keyring serve` to exit cleanly after
/// closing `stdin` (`--exit-on-stdin-eof`) before escalating to SIGTERM/kill.
const Duration kKeyringSidecarShutdownGraceTimeout = Duration(seconds: 3);

/// Retry interval when polling for `<data-dir>/loopback.token` immediately
/// after stderr announces the listener (short filesystem-flush grace).
const Duration kKeyringTokenFilePollInterval = Duration(milliseconds: 50);

/// Lifecycle status of the local Desktop `polyglot-keyring` sidecar daemon.
///
/// Origin: `PLG-9` Desktop external MCP sidecar lifecycle.
enum KeyringSidecarStatus {
  /// Sidecar has not been started yet (or was explicitly stopped).
  stopped,

  /// Sidecar binary was found and is currently bootstrapping its loopback listener.
  starting,

  /// Sidecar is running with strictly separated Control and Data clients ready.
  ready,

  /// Sidecar binary was not found; host degrades gracefully without crashing.
  unavailable,

  /// Sidecar failed to start or exited unexpectedly.
  error,
}

/// Injectable process starter signature for deterministic unit testing.
typedef KeyringProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      Map<String, String>? environment,
    });

/// Injectable client factory for deterministic unit testing.
typedef KeyringPlaneClientFactory =
    ({
      KeyringControlPlaneClient controlClient,
      KeyringDataPlaneClient dataClient,
    })
    Function(Uri baseUri, String bearerToken);

/// Manages the local Desktop `polyglot-keyring` sidecar daemon (`PLG-9`).
///
/// Security & reliability invariants:
/// - Launches strictly with `--listen-loopback 127.0.0.1:0 --exit-on-stdin-eof`
///   against an isolated `<data-dir>`.
/// - Reads owner-only `<data-dir>/loopback.token` into memory and NEVER logs,
///   prints, or exposes the token or any API key.
/// - Exposes strictly separated [KeyringControlPlaneClient] (`/v1/control`) and
///   [KeyringDataPlaneClient] (`/v1/data`) handles.
/// - Degrades gracefully to [KeyringSidecarStatus.unavailable] when the binary
///   is not installed.
/// - Closes `stdin` on [stop]/[dispose] so the daemon cleans up sockets,
///   `loopback.token`, and `.daemon.lock` cleanly.
final class KeyringSidecarService extends ChangeNotifier {
  KeyringSidecarService({
    required this.dataDirPath,
    this.binaryPathOverride,
    this.allowInsecureLoopback = false,
    this.logBuffer,
    Map<String, String>? environment,
    String? resolvedExecutablePath,
    KeyringProcessStarter? processStarter,
    KeyringPlaneClientFactory? clientFactory,
    this.startupTimeout = kKeyringSidecarStartupTimeout,
    this.shutdownGraceTimeout = kKeyringSidecarShutdownGraceTimeout,
  }) : _environment = environment ?? Platform.environment,
       _resolvedExecutablePath =
           resolvedExecutablePath ?? Platform.resolvedExecutable,
       _processStarter = processStarter ?? _defaultProcessStarter,
       _clientFactory = clientFactory ?? _defaultClientFactory;

  static final RegExp _loopbackUrlRegex = RegExp(
    r'http://(127\.0\.0\.1:\d+|\[::1\]:\d+)',
  );

  /// Vault/runtime data directory passed via `--data-dir`.
  final String dataDirPath;

  /// Optional explicit path to the `polyglot-keyring` binary.
  final String? binaryPathOverride;

  /// Testing/local-dev opt-in forwarding `--allow-insecure-loopback`.
  final bool allowInsecureLoopback;

  /// Optional host log buffer (strictly secret-redacted).
  final LogBuffer? logBuffer;

  final Map<String, String> _environment;
  final String _resolvedExecutablePath;
  final KeyringProcessStarter _processStarter;
  final KeyringPlaneClientFactory _clientFactory;

  /// Maximum wait for startup readiness and `loopback.token` creation.
  final Duration startupTimeout;

  /// Grace period after closing stdin before escalating to `kill()`.
  final Duration shutdownGraceTimeout;

  KeyringSidecarStatus _status = KeyringSidecarStatus.stopped;
  String? _statusMessage;
  String? _resolvedBinaryPath;
  Uri? _loopbackBaseUri;
  Process? _process;
  StreamSubscription<String>? _stderrSub;
  StreamSubscription<String>? _stdoutSub;
  KeyringControlPlaneClient? _controlClient;
  KeyringDataPlaneClient? _dataClient;
  ExternalMcpGatewayDispatcher? _dispatcher;
  Future<bool>? _startingFuture;
  bool _disposed = false;
  bool _stopping = false;

  /// Current lifecycle status of the sidecar.
  KeyringSidecarStatus get status => _status;

  /// Secret-free diagnostic or guidance message for UI display.
  String? get statusMessage => _statusMessage;

  /// Resolved filesystem path of the `polyglot-keyring` binary, if located.
  String? get resolvedBinaryPath => _resolvedBinaryPath;

  /// Active loopback HTTP base URI while running, or `null`.
  Uri? get loopbackBaseUri => _loopbackBaseUri;

  /// Strictly Control-Plane client (`POST /v1/control`), available when [isReady].
  KeyringControlPlaneClient? get controlClient => _controlClient;

  /// Strictly Data-Plane client (`POST /v1/data`), available when [isReady].
  KeyringDataPlaneClient? get dataClient => _dataClient;

  /// Pure-Dart external MCP dispatcher wired to [dataClient] + [controlClient].
  ExternalMcpGatewayDispatcher? get externalMcpDispatcher => _dispatcher;

  /// `true` when the sidecar is healthy and both plane clients are ready.
  bool get isReady =>
      _status == KeyringSidecarStatus.ready &&
      _controlClient != null &&
      _dataClient != null;

  /// Resolves the `polyglot-keyring` executable path without launching it.
  ///
  /// Search order:
  /// 1. [binaryPathOverride]
  /// 2. `POLYGLOT_KEYRING_BIN` environment variable
  /// 3. Directory containing the Polyglot app executable (and macOS `Resources/`)
  /// 4. Directories on system `PATH`
  String? resolveBinaryPath() {
    final binaryName = Platform.isWindows
        ? 'polyglot-keyring.exe'
        : 'polyglot-keyring';

    final override = binaryPathOverride?.trim();
    if (override != null && override.isNotEmpty) {
      if (File(override).existsSync()) return override;
      return null;
    }

    final envBin = _environment['POLYGLOT_KEYRING_BIN']?.trim();
    if (envBin != null && envBin.isNotEmpty && File(envBin).existsSync()) {
      return envBin;
    }

    final execDir = p.dirname(_resolvedExecutablePath);
    final siblingCandidates = <String>[
      p.join(execDir, binaryName),
      if (Platform.isMacOS)
        p.normalize(p.join(execDir, '..', 'Resources', binaryName)),
    ];
    for (final candidate in siblingCandidates) {
      if (File(candidate).existsSync()) return candidate;
    }

    final rawPath = _environment['PATH'] ?? _environment['Path'] ?? '';
    final sep = Platform.isWindows ? ';' : ':';
    for (final segment in rawPath.split(sep)) {
      final dir = segment.trim();
      if (dir.isEmpty) continue;
      final candidate = p.join(dir, binaryName);
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// Ensures the `polyglot-keyring` sidecar is running.
  ///
  /// Safe to call concurrently; deduplicates in-flight startup attempts and
  /// degrades cleanly to [KeyringSidecarStatus.unavailable] when the binary is
  /// absent.
  Future<bool> ensureStarted() {
    if (_disposed) return Future<bool>.value(false);
    if (isReady) return Future<bool>.value(true);
    return _startingFuture ??= _startInternal().whenComplete(() {
      _startingFuture = null;
    });
  }

  Future<bool> _startInternal() async {
    _stopping = false;
    final binary = resolveBinaryPath();
    _resolvedBinaryPath = binary;
    if (binary == null) {
      _setState(
        KeyringSidecarStatus.unavailable,
        message:
            'polyglot-keyring binary was not found. Install polyglot-keyring '
            'on PATH, place it alongside Polyglot, or set POLYGLOT_KEYRING_BIN.',
      );
      return false;
    }

    _setState(
      KeyringSidecarStatus.starting,
      message: 'Starting local polyglot-keyring gateway…',
    );

    Process? proc;
    try {
      await Directory(dataDirPath).create(recursive: true);

      final args = <String>[
        '--data-dir',
        dataDirPath,
        if (allowInsecureLoopback) '--allow-insecure-loopback',
        'serve',
        '--listen-loopback',
        '127.0.0.1:0',
        '--exit-on-stdin-eof',
      ];
      proc = await _processStarter(binary, args);
      if (_disposed || _stopping) {
        await _terminateProcess(proc);
        return false;
      }

      _process = proc;
      final readyUriCompleter = Completer<Uri>();
      final recentStderr = <String>[];

      _stdoutSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((_) {});

      _stderrSub = proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            final sanitized = _sanitizeLogLine(line);
            if (recentStderr.length < 12) {
              recentStderr.add(sanitized);
            }
            if (sanitized.isNotEmpty) {
              logBuffer?.add(
                LogSource.app,
                '[Keyring] $sanitized',
                tag: 'keyring',
              );
            }
            if (!readyUriCompleter.isCompleted &&
                line.contains('loopback HTTP listening on')) {
              final match = _loopbackUrlRegex.firstMatch(line);
              if (match != null) {
                final parsed = Uri.tryParse(match.group(0)!);
                if (parsed != null) {
                  readyUriCompleter.complete(parsed);
                }
              }
            }
          });

      unawaited(
        proc.exitCode.then((code) {
          if (!readyUriCompleter.isCompleted) {
            final detail = recentStderr.isEmpty
                ? 'exit code $code'
                : 'exit code $code (${recentStderr.last})';
            readyUriCompleter.completeError(
              StateError('polyglot-keyring exited before ready: $detail'),
            );
          }
          if (identical(_process, proc)) {
            _handleUnexpectedProcessExit(code);
          }
        }),
      );

      final boundUri = await readyUriCompleter.future.timeout(
        startupTimeout,
        onTimeout: () => throw TimeoutException(
          'Timed out waiting for polyglot-keyring loopback listener after '
          '${startupTimeout.inSeconds}s.',
        ),
      );

      final token = await _readLoopbackTokenWithGrace(
        p.join(dataDirPath, 'loopback.token'),
      );
      if (_disposed || _stopping || !identical(_process, proc)) {
        await _terminateProcess(proc);
        return false;
      }

      final clients = _clientFactory(boundUri, token);
      _loopbackBaseUri = boundUri;
      _controlClient = clients.controlClient;
      _dataClient = clients.dataClient;
      _dispatcher = ExternalMcpGatewayDispatcher(
        dataClient: clients.dataClient,
        controlClient: clients.controlClient,
      );
      _setState(KeyringSidecarStatus.ready, message: null);
      return true;
    } catch (error) {
      if (proc != null) {
        await _terminateProcess(proc);
      }
      if (identical(_process, proc)) {
        _process = null;
      }
      await _closeClientsOnly();
      if (!_disposed && !_stopping) {
        _setState(
          KeyringSidecarStatus.error,
          message: 'Failed to start polyglot-keyring: ${_sanitizeLogLine(error.toString())}',
        );
      }
      return false;
    }
  }

  Future<String> _readLoopbackTokenWithGrace(String tokenPath) async {
    final deadline = DateTime.now().add(startupTimeout);
    while (true) {
      final file = File(tokenPath);
      if (file.existsSync()) {
        final raw = (await file.readAsString()).trim();
        if (raw.isNotEmpty) return raw;
      }
      if (DateTime.now().isAfter(deadline) || _disposed || _stopping) {
        throw StateError(
          'polyglot-keyring did not produce a non-empty loopback.token file.',
        );
      }
      await Future<void>.delayed(kKeyringTokenFilePollInterval);
    }
  }

  void _handleUnexpectedProcessExit(int exitCode) {
    _process = null;
    unawaited(_stderrSub?.cancel());
    unawaited(_stdoutSub?.cancel());
    _stderrSub = null;
    _stdoutSub = null;
    unawaited(_closeClientsOnly());
    if (_disposed || _stopping) return;
    _setState(
      KeyringSidecarStatus.error,
      message: 'polyglot-keyring stopped unexpectedly (exit code $exitCode).',
    );
  }

  /// Gracefully stops the sidecar by closing `stdin` (`--exit-on-stdin-eof`),
  /// allowing `polyglot-keyring` to clean up `loopback.token`, UDS sockets, and
  /// `.daemon.lock`, then releases HTTP clients.
  Future<void> stop() async {
    _stopping = true;
    final proc = _process;
    _process = null;
    await _stderrSub?.cancel();
    await _stdoutSub?.cancel();
    _stderrSub = null;
    _stdoutSub = null;
    await _closeClientsOnly();
    if (proc != null) {
      await _terminateProcess(proc);
    }
    if (!_disposed) {
      _setState(KeyringSidecarStatus.stopped, message: null);
    }
  }

  Future<void> _closeClientsOnly() async {
    final control = _controlClient;
    final data = _dataClient;
    _controlClient = null;
    _dataClient = null;
    _dispatcher = null;
    _loopbackBaseUri = null;
    if (control is KeyringGatewayClient) {
      await control.close();
    }
    if (data is KeyringGatewayClient && !identical(data, control)) {
      await data.close();
    }
  }

  Future<void> _terminateProcess(Process proc) async {
    try {
      await proc.stdin.close();
    } catch (_) {
      // Ignore already-closed stdin pipe.
    }
    try {
      await proc.exitCode.timeout(shutdownGraceTimeout);
    } on TimeoutException {
      try {
        proc.kill();
      } catch (_) {
        // Ignore already-exited process.
      }
    } catch (_) {
      // Ignore exit errors during teardown.
    }
  }

  void _setState(KeyringSidecarStatus next, {required String? message}) {
    if (_disposed) return;
    _status = next;
    _statusMessage = message;
    notifyListeners();
  }

  static String _sanitizeLogLine(String raw) {
    // Defense-in-depth: strip any bearer token literal if a foreign binary ever
    // logged an Authorization header.
    return raw
        .replaceAll(
          RegExp(r'Bearer\s+[A-Za-z0-9\-_=+.]+', caseSensitive: false),
          'Bearer [REDACTED]',
        )
        .trim();
  }

  static Future<Process> _defaultProcessStarter(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
  }) => Process.start(executable, arguments, environment: environment);

  static ({
    KeyringControlPlaneClient controlClient,
    KeyringDataPlaneClient dataClient,
  })
  _defaultClientFactory(Uri baseUri, String bearerToken) => (
    controlClient: LoopbackHttpKeyringClient.controlOnly(
      baseUri: baseUri,
      bearerToken: bearerToken,
    ),
    dataClient: LoopbackHttpKeyringClient.dataOnly(
      baseUri: baseUri,
      bearerToken: bearerToken,
    ),
  );

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }
}
