import 'dart:async';
import 'dart:io';

import '../infra/hub_protocol.dart';
import 'agent_profile.dart';

/// User-facing diagnostic error produced when launching or calling an agent.
final class AgentError {
  const AgentError({
    required this.message,
    this.isAuthError = false,
    this.isUnexpectedExit = false,
    this.exitCode,
    this.fixHint,
    this.cause,
  });

  final String message;
  final bool isAuthError;
  final bool isUnexpectedExit;
  final int? exitCode;
  final String? fixHint;
  final Object? cause;

  @override
  String toString() => fixHint != null ? '$message ($fixHint)' : message;
}

/// Matches `acpd-core`'s formatted `AcpdError::Rpc` carrying the standard ACP
/// JSON-RPC `AUTH_REQUIRED` error code (`-32000`) when wrapped inside
/// `provider_probe_failed` during staged rollout.
final RegExp _acpRpcAuthRequiredRe = RegExp(r'failed \(-32000\):');

/// Classifies engine, transport, or process failures into actionable [AgentError]s.
AgentError classifyAgentError(
  Object error,
  AgentProfile profile, {
  String? stderrTail,
}) {
  if (error is AgentError) return error;

  final loginCmd = profile.loginCommandHint ?? profile.command;
  if (error is HubRelayException) {
    final normalizedCode = error.code?.trim().toLowerCase();
    final isAuth =
        normalizedCode == 'auth_required' ||
        normalizedCode == 'unauthorized' ||
        normalizedCode == 'unauthenticated' ||
        normalizedCode == 'provider_auth_failed' ||
        (normalizedCode == 'provider_probe_failed' &&
            _acpRpcAuthRequiredRe.hasMatch(error.message)) ||
        error.statusCode == HttpStatus.unauthorized;
    if (isAuth) {
      return AgentError(
        message: '${profile.name} requires authentication: ${error.message}',
        isAuthError: true,
        fixHint: 'Run "$loginCmd" in a terminal to sign in, then retry.',
        cause: error,
      );
    }
    return AgentError(
      message: error.message,
      fixHint: 'Open the Log tab for full protocol details.',
      cause: error,
    );
  }

  if (error is TimeoutException) {
    return AgentError(
      message: '${profile.name} did not respond in time.',
      fixHint: 'Check your network connection and the Log tab, then retry.',
      cause: error,
    );
  }

  if (error is ProcessException) {
    return AgentError(
      message: 'Failed to launch ${profile.name}: ${error.message}',
      fixHint: 'Verify the executable path in Settings.',
      cause: error,
    );
  }

  final detail = stderrTail != null && stderrTail.trim().isNotEmpty
      ? ' (${stderrTail.trim()})'
      : '';
  return AgentError(
    message: '${profile.name} connection failed: $error$detail',
    fixHint: 'Check the Log tab for details.',
    cause: error,
  );
}
