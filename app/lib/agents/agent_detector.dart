import 'dart:async';

import '../infra/process_runner.dart';
import '../services/acpd_ffi_service.dart';
import 'agent_profile.dart';

/// Authentication readiness of a locally detected agent.
enum AgentAuthStatus { signedIn, notSignedIn, unknown }

/// Result of inspecting whether an agent binary is installed and ready.
final class AgentDetectionResult {
  const AgentDetectionResult({
    required this.profile,
    required this.installed,
    this.resolvedPath,
    this.version,
    this.authStatus = AgentAuthStatus.unknown,
    this.tierLabel,
    this.statusDetail,
    this.fixHint,
  });

  final AgentProfile profile;
  final bool installed;
  final String? resolvedPath;
  final String? version;
  final AgentAuthStatus authStatus;
  final String? tierLabel;
  final String? statusDetail;
  final String? fixHint;

  bool get isReady => installed && authStatus != AgentAuthStatus.notSignedIn;

  AgentDetectionResult copyWith({
    bool? installed,
    String? resolvedPath,
    String? version,
    AgentAuthStatus? authStatus,
    String? tierLabel,
    String? statusDetail,
    String? fixHint,
  }) => AgentDetectionResult(
    profile: profile,
    installed: installed ?? this.installed,
    resolvedPath: resolvedPath ?? this.resolvedPath,
    version: version ?? this.version,
    authStatus: authStatus ?? this.authStatus,
    tierLabel: tierLabel ?? this.tierLabel,
    statusDetail: statusDetail ?? this.statusDetail,
    fixHint: fixHint ?? this.fixHint,
  );
}

/// Detects installed ACP agent binaries, versions, and sign-in status.
final class AgentDetector {
  const AgentDetector({required this._processRunner});

  final ProcessRunner _processRunner;

  /// Probes [profile] for installation, version, and optional sign-in status.
  ///
  /// When [executableOverride] is non-empty, it takes precedence over
  /// [AgentProfile.command]. Set [checkAuth] to `false` for instant local-only
  /// checks that avoid network latency.
  Future<AgentDetectionResult> detect(
    AgentProfile profile, {
    String? executableOverride,
    bool checkAuth = true,
  }) async {
    final override = executableOverride?.trim();
    final commandToFind = (override != null && override.isNotEmpty)
        ? override
        : profile.command;

    final ffiRuntime = _processRunner is IoProcessRunner
        ? AcpdFfiService.trySharedRuntime()
        : null;
    final resolvedPath =
        (ffiRuntime != null && !ffiRuntime.isDisposed
            ? ffiRuntime.resolveExecutable(
                commandToFind,
                fallbackSearchPaths: profile.fallbackSearchPaths,
              )
            : null) ??
        await _processRunner.findExecutable(
          commandToFind,
          extraSearchPaths: profile.fallbackSearchPaths,
        );

    if (resolvedPath == null) {
      return AgentDetectionResult(
        profile: profile,
        installed: false,
        authStatus: AgentAuthStatus.unknown,
        statusDetail: 'Executable "$commandToFind" not found.',
        fixHint:
            'Install ${profile.name} or set its executable path in Settings.',
      );
    }

    final version = await _readVersion(resolvedPath, profile);
    if (!checkAuth || profile.authCheckArgs.isEmpty) {
      return AgentDetectionResult(
        profile: profile,
        installed: true,
        resolvedPath: resolvedPath,
        version: version,
        authStatus: AgentAuthStatus.unknown,
        statusDetail: version != null ? 'Installed ($version)' : 'Installed',
      );
    }

    final auth = await _checkAuth(resolvedPath, profile);
    return AgentDetectionResult(
      profile: profile,
      installed: true,
      resolvedPath: resolvedPath,
      version: version,
      authStatus: auth.status,
      statusDetail: auth.detail,
      fixHint: auth.fixHint,
    );
  }

  Future<String?> _readVersion(String executable, AgentProfile profile) async {
    if (profile.versionArgs.isEmpty) return null;
    try {
      final result = await _processRunner.run(
        executable,
        profile.versionArgs,
        environment: profile.env.isEmpty ? null : profile.env,
        timeout: const Duration(seconds: 5),
      );
      final raw = result.stdout.trim().isNotEmpty
          ? result.stdout.trim()
          : result.stderr.trim();
      if (raw.isEmpty) return null;
      return raw.split('\n').first.trim();
    } catch (_) {
      return null;
    }
  }

  Future<_AuthProbeOutcome> _checkAuth(
    String executable,
    AgentProfile profile,
  ) async {
    try {
      final authTimeout = profile.providerKind == AgentProviderKind.antigravity
          ? const Duration(seconds: 15)
          : const Duration(seconds: 8);
      final result = await _processRunner.run(
        executable,
        profile.authCheckArgs,
        environment: profile.env.isEmpty ? null : profile.env,
        timeout: authTimeout,
      );
      if (result.succeeded) {
        return const _AuthProbeOutcome(
          status: AgentAuthStatus.signedIn,
          detail: 'Signed in',
        );
      }
      final combined = '${result.stderr}\n${result.stdout}'.toLowerCase();
      final looksUnauthenticated =
          combined.contains('login') ||
          combined.contains('log in') ||
          combined.contains('sign in') ||
          combined.contains('auth') ||
          combined.contains('unauthorized') ||
          combined.contains('credential');

      if (looksUnauthenticated) {
        final loginCmd = profile.loginCommandHint ?? profile.command;
        return _AuthProbeOutcome(
          status: AgentAuthStatus.notSignedIn,
          detail: 'Not signed in',
          fixHint: 'Run "$loginCmd" in a terminal to sign in, then retry.',
        );
      }

      return _AuthProbeOutcome(
        status: AgentAuthStatus.unknown,
        detail:
            'Sign-in status could not be verified (exit ${result.exitCode}).',
      );
    } on TimeoutException {
      return const _AuthProbeOutcome(
        status: AgentAuthStatus.unknown,
        detail: 'Sign-in check timed out (offline or slow network).',
      );
    } catch (_) {
      return const _AuthProbeOutcome(
        status: AgentAuthStatus.unknown,
        detail: 'Sign-in status unavailable.',
      );
    }
  }
}

final class _AuthProbeOutcome {
  const _AuthProbeOutcome({required this.status, this.detail, this.fixHint});

  final AgentAuthStatus status;
  final String? detail;
  final String? fixHint;
}
