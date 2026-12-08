import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Output captured from a short-lived command invocation.
final class CommandOutput {
  const CommandOutput({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;

  bool get succeeded => exitCode == 0;
}

/// Handle to a running child process.
abstract interface class ManagedProcess {
  int get pid;
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  StreamSink<List<int>> get stdin;
  Future<int> get exitCode;

  /// Requests process termination.
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]);
}

/// Abstraction over OS process execution and executable lookup.
abstract interface class ProcessRunner {
  /// Starts a long-lived child process.
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  });

  /// Runs a short-lived command and captures stdout/stderr.
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  });

  /// Resolves [command] to an existing executable path, or `null` if not found.
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  });
}

/// Loads and caches the user's macOS login-shell environment once at app
/// startup so GUI launches from Finder/Dock/Spotlight inherit shell exports
/// (`PATH`, custom provider API keys like `CUSTOM_GATEWAY_API_KEY`, proxy vars, etc.).
abstract final class DesktopShellEnvironment {
  static Map<String, String>? _loadedShellEnv;
  static String? _proxyOverrideUrl;

  /// Non-null only after [loadMacOsLoginShellEnvironment] succeeded on macOS.
  static Map<String, String>? get loadedShellEnv => _loadedShellEnv;

  /// Configures an explicit in-app proxy override (`socks5h://...`, `http://...`)
  /// applied to spawned ACP agents and Polyglot's HTTP client environment.
  static void configureProxyOverride({
    required bool enabled,
    required String proxyUrl,
  }) {
    final trimmed = proxyUrl.trim();
    _proxyOverrideUrl = (enabled && trimmed.isNotEmpty) ? trimmed : null;
  }

  /// Active in-app proxy URL override, or `null` when inheriting shell env.
  static String? get activeProxyOverrideUrl => _proxyOverrideUrl;

  /// First non-empty proxy URL discovered in the underlying shell/process
  /// environment (before in-app proxy overrides).
  static String? get shellDetectedProxyUrl {
    final base = _loadedShellEnv ?? Platform.environment;
    for (final key in const <String>[
      'HTTPS_PROXY',
      'https_proxy',
      'ALL_PROXY',
      'all_proxy',
      'HTTP_PROXY',
      'http_proxy',
    ]) {
      final val = base[key]?.trim();
      if (val != null && val.isNotEmpty) return val;
    }
    return null;
  }

  /// Applies [proxyOverrideUrl] (when non-null) to [baseEnv], populating both
  /// uppercase and lowercase proxy vars and preserving loopback bypasses.
  static Map<String, String> applyProxyOverride(
    Map<String, String> baseEnv, {
    String? proxyOverrideUrl,
  }) {
    final proxy = (proxyOverrideUrl ?? _proxyOverrideUrl)?.trim();
    if (proxy == null || proxy.isEmpty) {
      return baseEnv;
    }
    final next = <String, String>{...baseEnv};
    next['HTTP_PROXY'] = proxy;
    next['HTTPS_PROXY'] = proxy;
    next['ALL_PROXY'] = proxy;
    next['http_proxy'] = proxy;
    next['https_proxy'] = proxy;
    next['all_proxy'] = proxy;

    final existingNoProxy = (next['NO_PROXY'] ?? next['no_proxy'] ?? '').trim();
    final seen = <String>{};
    final mergedNoProxy = <String>[];
    for (final item in <String>[
      ...existingNoProxy.split(','),
      'localhost',
      '127.0.0.1',
      '::1',
    ]) {
      final trimmed = item.trim();
      if (trimmed.isEmpty || !seen.add(trimmed.toLowerCase())) continue;
      mergedNoProxy.add(trimmed);
    }
    final noProxyVal = mergedNoProxy.join(',');
    next['NO_PROXY'] = noProxyVal;
    next['no_proxy'] = noProxyVal;
    return Map<String, String>.unmodifiable(next);
  }

  /// Effective process environment (merged login-shell env on macOS GUI launch,
  /// or [Platform.environment] otherwise, plus any active in-app proxy override).
  static Map<String, String> get effectiveEnvironment =>
      applyProxyOverride(_loadedShellEnv ?? Platform.environment);

  /// Parses `env -0` (NUL-delimited `KEY=VALUE`) stdout into a string map.
  static Map<String, String> parseNullDelimitedEnv(String raw) {
    final result = <String, String>{};
    for (final entry in raw.split('\x00')) {
      if (entry.isEmpty) continue;
      final eq = entry.indexOf('=');
      if (eq <= 0) continue;
      final key = entry.substring(0, eq);
      final value = entry.substring(eq + 1);
      if (key.isEmpty || key.contains('\n')) continue;
      result[key] = value;
    }
    return result;
  }

  /// Merges [shellEnv] with [parentEnv], preserving parent values when present
  /// except `PATH` (which merges unique segments from both, preferring shell
  /// order first so Homebrew / `~/.local/bin` / nvm resolve cleanly).
  static Map<String, String> mergeWithParent(
    Map<String, String> shellEnv,
    Map<String, String> parentEnv,
  ) {
    final merged = <String, String>{...shellEnv, ...parentEnv};
    final shellPath = shellEnv['PATH'] ?? '';
    final parentPath = parentEnv['PATH'] ?? '';
    if (shellPath.isNotEmpty) {
      final seen = <String>{};
      final combined = <String>[];
      for (final raw in <String>[
        ...shellPath.split(':'),
        ...parentPath.split(':'),
      ]) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty || !seen.add(trimmed)) continue;
        combined.add(trimmed);
      }
      if (combined.isNotEmpty) {
        merged['PATH'] = combined.join(':');
      }
    }
    return Map<String, String>.unmodifiable(merged);
  }

  /// Captures the user's macOS login+interactive shell environment once.
  /// Strictly no-op on non-macOS platforms and during `flutter test`.
  static Future<void> loadMacOsLoginShellEnvironment({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (!Platform.isMacOS || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    if (_loadedShellEnv != null) return;
    final shell = (Platform.environment['SHELL'] ?? '/bin/zsh').trim();
    final shellPath = shell.isEmpty ? '/bin/zsh' : shell;
    try {
      final res = await Process.run(
        shellPath,
        const <String>['-lic', 'env -0'],
        stdoutEncoding: utf8,
      ).timeout(timeout);
      if (res.exitCode != 0) return;
      final stdoutText = res.stdout is String ? res.stdout as String : '';
      if (stdoutText.isEmpty) return;
      final parsed = parseNullDelimitedEnv(stdoutText);
      if (parsed.isEmpty) return;
      _loadedShellEnv = mergeWithParent(parsed, Platform.environment);
    } catch (_) {
      // Fail open: keep default Platform.environment if shell probe times out.
    }
  }
}

/// Default `dart:io`-backed [ProcessRunner].
final class IoProcessRunner implements ProcessRunner {
  const IoProcessRunner({this.baseEnvironment});

  final Map<String, String>? baseEnvironment;

  Map<String, String>? _resolveEnvironment(Map<String, String>? override) {
    final base = baseEnvironment ?? DesktopShellEnvironment.loadedShellEnv;
    final hasProxyOverride =
        DesktopShellEnvironment.activeProxyOverrideUrl != null;
    if (base == null && override == null && !hasProxyOverride) return null;
    final seed = base ?? Platform.environment;
    final withProxy = hasProxyOverride
        ? DesktopShellEnvironment.applyProxyOverride(seed)
        : seed;
    if (override == null) return withProxy;
    return <String, String>{...withProxy, ...override};
  }

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    final lower = executable.toLowerCase();
    final needsShell =
        Platform.isWindows &&
        (lower.endsWith('.cmd') || lower.endsWith('.bat'));
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: _resolveEnvironment(environment),
      runInShell: needsShell,
    );
    return _IoManagedProcess(process, startedViaShell: needsShell);
  }

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async {
    final lower = executable.toLowerCase();
    final needsShell =
        Platform.isWindows &&
        (lower.endsWith('.cmd') || lower.endsWith('.bat'));
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: _resolveEnvironment(environment),
      runInShell: needsShell,
    );
    // Close stdin immediately so commands that read stdin (e.g. `python3`,
    // `node`, `cat`) receive EOF right away instead of hanging until timeout.
    unawaited(process.stdin.close().catchError((_) {}));

    final stdoutFuture = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final stderrFuture = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();

    Future<int> exitFuture = process.exitCode;
    if (timeout != null) {
      exitFuture = exitFuture.timeout(
        timeout,
        onTimeout: () {
          process.kill();
          throw TimeoutException(
            'Command "$executable" timed out after ${timeout.inSeconds}s.',
            timeout,
          );
        },
      );
    }

    final code = await exitFuture;
    final out = await stdoutFuture;
    final err = await stderrFuture;
    return CommandOutput(exitCode: code, stdout: out, stderr: err);
  }

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return null;

    // 1. Direct path if absolute or contains path separators.
    if (p.isAbsolute(trimmed) || p.split(trimmed).length > 1) {
      return _resolveCandidateFile(trimmed);
    }

    // 2. Search current process PATH (merged with macOS login-shell PATH when loaded).
    final env = baseEnvironment ?? DesktopShellEnvironment.effectiveEnvironment;
    final pathEnv = env['PATH'] ?? '';
    final pathSeparator = Platform.isWindows ? ';' : ':';
    final pathDirs = pathEnv
        .split(pathSeparator)
        .map((dir) => dir.trim())
        .where((dir) => dir.isNotEmpty);

    for (final dir in pathDirs) {
      final hit = await _resolveCandidateFile(p.join(dir, trimmed));
      if (hit != null) return hit;
    }

    // 3. Search fallback paths (important for macOS GUI apps missing shell PATH).
    for (final candidate in extraSearchPaths) {
      final resolved = await _resolveCandidateFile(candidate);
      if (resolved != null) return resolved;
      // If an extra path is a directory, check `<dir>/<command>` inside it.
      if (await Directory(candidate).exists()) {
        final nested = await _resolveCandidateFile(p.join(candidate, trimmed));
        if (nested != null) return nested;
      }
    }

    return null;
  }

  Future<String?> _resolveCandidateFile(String candidate) async {
    final normalized = p.normalize(candidate);
    if (Platform.isWindows && p.extension(normalized).isEmpty) {
      // On Windows, PATHEXT executables (.exe/.cmd/.bat/.com) MUST take
      // priority over extensionless POSIX shell shims (e.g., `nodejs/npx`
      // alongside `nodejs/npx.cmd`), which fail Win32 CreateProcess with
      // "%1 is not a valid Win32 application".
      for (final ext in const ['.exe', '.cmd', '.bat', '.com']) {
        final withExt = '$normalized$ext';
        if (await File(withExt).exists()) {
          return withExt;
        }
      }
      return null;
    }
    if (await File(normalized).exists()) {
      return normalized;
    }
    return null;
  }
}

final class _IoManagedProcess implements ManagedProcess {
  _IoManagedProcess(this._process, {this.startedViaShell = false});

  final Process _process;
  final bool startedViaShell;

  @override
  int get pid => _process.pid;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  StreamSink<List<int>> get stdin => _process.stdin;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (Platform.isWindows && startedViaShell) {
      // Kill the full process tree so cmd.exe wrappers (.cmd/.bat) don't leave
      // child node/agent processes orphaned in the background.
      unawaited(
        Process.run('taskkill', ['/PID', '${_process.pid}', '/T', '/F'])
            .catchError((_) => ProcessResult(0, 1, '', '')),
      );
    }
    return _process.kill(signal);
  }
}
