import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../infra/keyring/keyring_sidecar_service.dart';
import '../infra/local_api/local_api_contracts.dart';
import '../infra/platform_browser.dart';
import '../session/session_manager.dart';

/// Maximum time a pending external MCP tool approval card waits for human
/// response before auto-denying (matches `PolyglotLocalApiService.approvalTimeout`).
const Duration kDefaultExternalMcpApprovalTimeout = Duration(minutes: 5);

/// Interactive external MCP write/destructive approval request surfaced in the
/// Desktop shell when `external_mcp.call` returns `approval_required` (`PLG-9`).
@immutable
final class PendingExternalMcpApproval {
  const PendingExternalMcpApproval({
    required this.id,
    required this.challenge,
    required this.createdAt,
    this.callerSessionId,
    this.configureChallenge,
  });

  /// Stable local correlation identifier for resolving this prompt.
  final String id;

  /// Authoritative challenge payload returned by `polyglot-keyring` (or a
  /// synthesized card view for [configureChallenge]).
  final KeyringApprovalChallenge challenge;

  /// Verified originating session identifier, when available.
  final String? callerSessionId;

  /// Timestamp when the challenge was queued.
  final DateTime createdAt;

  /// Original connector configuration challenge when triggered by
  /// `polyglot_external_mcp_configure`.
  final KeyringConfigureApprovalChallenge? configureChallenge;
}

/// Decoupled Control-Plane management port consumed by `ExternalMcpSettingsTab`
/// (`PLG-9`) so UI widgets remain cleanly testable without spawning processes.
abstract interface class ExternalMcpManagerPort implements ChangeNotifier {
  KeyringSidecarStatus get sidecarStatus;
  String? get sidecarStatusMessage;
  KeyringVaultStatus? get vaultStatus;
  List<KeyringConnectorSummary> get connectors;
  bool get isLoading;
  String? get lastError;

  Future<void> refresh();
  Future<KeyringConnectorSummary> setPolicy({
    required String connectorId,
    required KeyringPermissionPolicy policy,
  });
  Future<KeyringConnectorSummary> setApiKey({
    required String connectorId,
    required String apiKey,
  });
  Future<KeyringOAuthStartResult> startOAuth(String connectorId);
  Future<KeyringOAuthStatusResult> oauthStatus(String state);
  Future<KeyringRevokeOutcome> revokeConnector(String connectorId);
  Future<KeyringSyncCatalogResult> syncCatalog(String connectorId);
  Future<KeyringDeleteConnectorResult> deleteConnector(String connectorId);
  Future<bool> openAuthorizationUrl(String url);
}

/// Application BFF service coordinating Desktop's local `polyglot-keyring`
/// sidecar, Control Plane management UI state, trusted `CallerContext`
/// resolution from [SessionManager], and interactive `approval_required` cards
/// (`PLG-9`, ADR 0003).
final class ExternalMcpService extends ChangeNotifier
    implements ExternalMcpManagerPort {
  ExternalMcpService({
    required this.sidecar,
    required this.getSessionManager,
    Future<bool> Function(String url)? openBrowserUrl,
    this.approvalHandler,
    this.approvalTimeout = kDefaultExternalMcpApprovalTimeout,
  }) : _openBrowserUrl = openBrowserUrl ?? PlatformBrowser.openUrl {
    sidecar.addListener(_onSidecarChanged);
  }

  /// Managed local `polyglot-keyring` sidecar adapter.
  final KeyringSidecarService sidecar;

  /// Lazy accessor for live Desktop [SessionManager] used to look up verified
  /// per-session `bypassPermissions` and `agentProfileId` state.
  final SessionManager Function() getSessionManager;

  /// Optional programmatic approval hook (primarily for headless tests).
  final Future<bool> Function(PendingExternalMcpApproval request)?
  approvalHandler;

  /// Timeout before an unanswered approval prompt auto-denies.
  final Duration approvalTimeout;

  final Future<bool> Function(String url) _openBrowserUrl;

  final ValueNotifier<List<PendingExternalMcpApproval>> _pendingApprovals =
      ValueNotifier<List<PendingExternalMcpApproval>>(
        const <PendingExternalMcpApproval>[],
      );
  final Map<String, Completer<bool>> _approvalCompleters =
      <String, Completer<bool>>{};
  int _approvalSeq = 0;

  KeyringVaultStatus? _vaultStatus;
  List<KeyringConnectorSummary> _connectors = const <KeyringConnectorSummary>[];
  bool _isLoading = false;
  String? _lastError;
  bool _disposed = false;
  KeyringDataPlaneClient? _dispatcherDataClient;
  KeyringControlPlaneClient? _dispatcherControlClient;
  ExternalMcpGatewayDispatcher? _dispatcher;

  /// Live list of external MCP approval challenges awaiting user decision.
  ValueListenable<List<PendingExternalMcpApproval>> get pendingApprovals =>
      _pendingApprovals;

  @override
  KeyringSidecarStatus get sidecarStatus => sidecar.status;

  @override
  String? get sidecarStatusMessage => sidecar.statusMessage;

  @override
  KeyringVaultStatus? get vaultStatus => _vaultStatus;

  @override
  List<KeyringConnectorSummary> get connectors => _connectors;

  @override
  bool get isLoading => _isLoading;

  @override
  String? get lastError => _lastError;

  ExternalMcpGatewayDispatcher? _resolveDispatcher() {
    final dataClient = sidecar.dataClient;
    final controlClient = sidecar.controlClient;
    if (dataClient == null) {
      _dispatcher = null;
      _dispatcherDataClient = null;
      _dispatcherControlClient = null;
      return null;
    }
    if (_dispatcher == null ||
        !identical(_dispatcherDataClient, dataClient) ||
        !identical(_dispatcherControlClient, controlClient)) {
      _dispatcherDataClient = dataClient;
      _dispatcherControlClient = controlClient;
      _dispatcher = ExternalMcpGatewayDispatcher(
        dataClient: dataClient,
        controlClient: controlClient,
        onConfigured: () => refresh(),
      );
    }
    return _dispatcher;
  }

  /// Builds the [ExternalMcpBridgeBinding] attached to [PolyglotLocalApiServer].
  ExternalMcpBridgeBinding buildLocalApiBridgeBinding() =>
      ExternalMcpBridgeBinding(
        getDispatcher: _resolveDispatcher,
        resolveCallerContext: _resolveCallerContext,
        onApprovalRequired: _requestApproval,
        onConfigureApprovalRequired: _requestConfigureApproval,
        getUnavailableMessage: () =>
            sidecar.statusMessage ??
            'Local polyglot-keyring daemon is not running.',
      );

  /// Starts the sidecar (if not already running) and loads vault status +
  /// configured connectors without blocking the caller if unavailable.
  Future<void> startInBackground() async {
    final started = await sidecar.ensureStarted();
    if (started && !_disposed) {
      await refresh();
    }
  }

  void _onSidecarChanged() {
    if (_disposed) return;
    if (!sidecar.isReady) {
      _vaultStatus = null;
      _connectors = const <KeyringConnectorSummary>[];
      _dispatcher = null;
      _dispatcherDataClient = null;
      _dispatcherControlClient = null;
    }
    notifyListeners();
  }

  ExternalMcpCallerContext _resolveCallerContext({
    required String callerNodeId,
    String? callerSessionId,
    String? callerBranchId,
  }) {
    final trimmedSid = callerSessionId?.trim();
    final isSideBranch =
        callerBranchId != null && callerBranchId.trim().isNotEmpty;
    if (trimmedSid == null || trimmedSid.isEmpty) {
      return ExternalMcpCallerContext(
        nodeId: callerNodeId,
        sessionId: null,
        bypassPermissions: false,
        readOnly: isSideBranch,
      );
    }

    final session = getSessionManager().sessionById(trimmedSid);
    // Fail closed: unknown sessions and side branches never inherit bypassPermissions.
    final bypass = (!isSideBranch && session != null)
        ? session.state.bypassPermissions
        : false;
    return ExternalMcpCallerContext(
      nodeId: callerNodeId,
      sessionId: trimmedSid,
      providerId: session?.profile.id,
      bypassPermissions: bypass,
      readOnly: isSideBranch,
    );
  }

  Future<bool> _requestApproval({
    required KeyringApprovalChallenge challenge,
    String? callerSessionId,
    KeyringConfigureApprovalChallenge? configureChallenge,
  }) async {
    if (_disposed) return false;
    _approvalSeq++;
    final id = 'ext-mcp-approval-$_approvalSeq';
    final pending = PendingExternalMcpApproval(
      id: id,
      challenge: challenge,
      callerSessionId: callerSessionId,
      createdAt: DateTime.now().toUtc(),
      configureChallenge: configureChallenge,
    );

    if (approvalHandler != null) {
      return approvalHandler!(pending);
    }

    final completer = Completer<bool>();
    _approvalCompleters[id] = completer;
    _pendingApprovals.value = List<PendingExternalMcpApproval>.unmodifiable(
      <PendingExternalMcpApproval>[..._pendingApprovals.value, pending],
    );

    try {
      return await completer.future.timeout(
        approvalTimeout,
        onTimeout: () {
          resolveApproval(id, false);
          return false;
        },
      );
    } catch (_) {
      resolveApproval(id, false);
      return false;
    }
  }

  Future<bool> _requestConfigureApproval({
    required KeyringConfigureApprovalChallenge challenge,
    String? callerSessionId,
  }) {
    final relaxesReadOnly =
        challenge.previousPolicy == KeyringPermissionPolicy.readOnly &&
        challenge.policy == KeyringPermissionPolicy.standard;
    final overlayChallenge = KeyringApprovalChallenge(
      connectorId: challenge.connectorId,
      toolName: kToolExternalMcpConfigure,
      destructive: challenge.credentialsWillBeInvalidated || relaxesReadOnly,
      summary: challenge.summary,
      bindingDigest:
          'configure:${challenge.connectorId}:${challenge.endpointUrl}:'
          '${challenge.authMode.wireValue}:${challenge.policy.wireValue}',
    );
    return _requestApproval(
      challenge: overlayChallenge,
      callerSessionId: callerSessionId,
      configureChallenge: challenge,
    );
  }

  /// Resolves a pending interactive external MCP approval card by [approvalId].
  void resolveApproval(String approvalId, bool approved) {
    final completer = _approvalCompleters.remove(approvalId);
    _pendingApprovals.value = List<PendingExternalMcpApproval>.unmodifiable(
      _pendingApprovals.value.where((item) => item.id != approvalId),
    );
    if (completer != null && !completer.isCompleted) {
      completer.complete(approved);
    }
  }

  Future<KeyringControlPlaneClient> _requireControlClient() async {
    if (!sidecar.isReady) {
      await sidecar.ensureStarted();
    }
    final client = sidecar.controlClient;
    if (client == null) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        sidecar.statusMessage ?? 'Local polyglot-keyring daemon is unavailable.',
      );
    }
    return client;
  }

  @override
  Future<void> refresh() async {
    if (_disposed) return;
    _isLoading = true;
    _lastError = null;
    notifyListeners();
    try {
      final client = await _requireControlClient();
      final status = await client.vaultStatus();
      final list = await client.listConnectors();
      if (_disposed) return;
      _vaultStatus = status;
      _connectors = List<KeyringConnectorSummary>.unmodifiable(list);
      _lastError = null;
    } catch (error) {
      if (_disposed) return;
      _lastError = _formatSafeError(error);
    } finally {
      if (!_disposed) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<KeyringUpsertConnectorResult> upsertConnector(
    KeyringUpsertConnectorRequest request,
  ) async {
    final client = await _requireControlClient();
    final result = await client.upsertConnector(request);
    await refresh();
    return result;
  }

  @override
  Future<KeyringConnectorSummary> setPolicy({
    required String connectorId,
    required KeyringPermissionPolicy policy,
  }) async {
    final client = await _requireControlClient();
    final updated = await client.setPolicy(
      connectorId: connectorId,
      policy: policy,
    );
    await refresh();
    return updated;
  }

  @override
  Future<KeyringConnectorSummary> setApiKey({
    required String connectorId,
    required String apiKey,
  }) async {
    final client = await _requireControlClient();
    final updated = await client.setApiKey(
      connectorId: connectorId,
      apiKey: apiKey,
    );
    await refresh();
    return updated;
  }

  @override
  Future<KeyringOAuthStartResult> startOAuth(String connectorId) async {
    final client = await _requireControlClient();
    return client.startOAuth(connectorId);
  }

  @override
  Future<KeyringOAuthStatusResult> oauthStatus(String state) async {
    final client = await _requireControlClient();
    return client.oauthStatus(state);
  }

  @override
  Future<KeyringRevokeOutcome> revokeConnector(String connectorId) async {
    final client = await _requireControlClient();
    final outcome = await client.revokeConnector(connectorId);
    await refresh();
    return outcome;
  }

  @override
  Future<KeyringSyncCatalogResult> syncCatalog(String connectorId) async {
    final client = await _requireControlClient();
    final result = await client.syncCatalog(connectorId);
    await refresh();
    return result;
  }

  @override
  Future<KeyringDeleteConnectorResult> deleteConnector(
    String connectorId,
  ) async {
    final client = await _requireControlClient();
    final result = await client.deleteConnector(connectorId);
    await refresh();
    return result;
  }

  @override
  Future<bool> openAuthorizationUrl(String url) => _openBrowserUrl(url);

  static String _formatSafeError(Object error) {
    if (error is KeyringGatewayException) {
      return '${error.code}: ${error.message}';
    }
    return error.toString();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    sidecar.removeListener(_onSidecarChanged);
    final pending = Map<String, Completer<bool>>.of(_approvalCompleters);
    _approvalCompleters.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    }
    _pendingApprovals.value = const <PendingExternalMcpApproval>[];
    _pendingApprovals.dispose();
    super.dispose();
  }
}
