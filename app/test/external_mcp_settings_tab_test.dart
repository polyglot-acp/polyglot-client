import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/infra/keyring/keyring_sidecar_service.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/external_mcp_service.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/settings/external_mcp_settings_tab.dart';
import 'package:polyglot_core/polyglot_core.dart';

final class _FakeExternalMcpManager extends ChangeNotifier
    implements ExternalMcpManagerPort {
  _FakeExternalMcpManager({
    KeyringSidecarStatus initialStatus = KeyringSidecarStatus.ready,
    String? initialStatusMessage,
    KeyringVaultStatus? initialVaultStatus,
    List<KeyringConnectorSummary> initialConnectors =
        const <KeyringConnectorSummary>[],
  }) : _sidecarStatus = initialStatus,
       _sidecarStatusMessage = initialStatusMessage,
       _vaultStatus = initialVaultStatus,
       _connectors = List<KeyringConnectorSummary>.of(initialConnectors);

  final KeyringSidecarStatus _sidecarStatus;
  final String? _sidecarStatusMessage;
  KeyringVaultStatus? _vaultStatus;
  final List<KeyringConnectorSummary> _connectors;
  bool _isLoading = false;
  String? _lastError;

  final List<KeyringUpsertConnectorRequest> upserts =
      <KeyringUpsertConnectorRequest>[];
  final List<({String connectorId, KeyringPermissionPolicy policy})>
  policyChanges = <({String connectorId, KeyringPermissionPolicy policy})>[];
  final List<({String connectorId, String apiKey})> savedApiKeys =
      <({String connectorId, String apiKey})>[];
  final List<String> openedUrls = <String>[];
  final List<String> syncedConnectorIds = <String>[];
  final List<String> revokedConnectorIds = <String>[];
  final List<String> deletedConnectorIds = <String>[];

  int oauthStatusPollCount = 0;
  int completeOAuthOnPoll = 2;
  bool remoteRevokeSuccess = true;

  @override
  KeyringSidecarStatus get sidecarStatus => _sidecarStatus;

  @override
  String? get sidecarStatusMessage => _sidecarStatusMessage;

  @override
  KeyringVaultStatus? get vaultStatus => _vaultStatus;

  @override
  List<KeyringConnectorSummary> get connectors =>
      List<KeyringConnectorSummary>.unmodifiable(_connectors);

  @override
  bool get isLoading => _isLoading;

  @override
  String? get lastError => _lastError;

  @override
  Future<void> refresh() async {
    _isLoading = false;
    notifyListeners();
  }

  @override
  Future<KeyringUpsertConnectorResult> upsertConnector(
    KeyringUpsertConnectorRequest request,
  ) async {
    upserts.add(request);
    final now = DateTime.utc(2026, 1, 1);
    final summary = KeyringConnectorSummary(
      config: KeyringConnectorConfig(
        id: request.id,
        name: request.name,
        endpointUrl: request.endpointUrl,
        authMode: request.authMode,
        policy: request.policy,
        apiKeyHeaderName: request.apiKeyHeaderName,
        apiKeyPrefix: request.apiKeyPrefix,
        oauthScopes: request.oauthScopes,
        staticClientId: request.staticClientId,
        credentialEpoch: 1,
        createdAt: now,
        updatedAt: now,
      ),
      authStatus: KeyringAuthStatus.unauthenticated,
      cachedToolCount: 0,
    );
    _connectors.removeWhere((c) => c.config.id == request.id);
    _connectors.add(summary);
    _vaultStatus = KeyringVaultStatus(
      backendId: _vaultStatus?.backendId ?? 'windows-dpapi-v1',
      securityLevel:
          _vaultStatus?.securityLevel ?? KeyringSecurityLevel.windowsDpapi,
      keyId: _vaultStatus?.keyId ?? 'kek-001',
      connectorCount: _connectors.length,
    );
    notifyListeners();
    return KeyringUpsertConnectorResult(
      connector: summary,
      credentialsInvalidated: false,
    );
  }

  @override
  Future<KeyringConnectorSummary> setPolicy({
    required String connectorId,
    required KeyringPermissionPolicy policy,
  }) async {
    policyChanges.add((connectorId: connectorId, policy: policy));
    final idx = _connectors.indexWhere((c) => c.config.id == connectorId);
    final existing = _connectors[idx];
    final updated = KeyringConnectorSummary(
      config: KeyringConnectorConfig(
        id: existing.config.id,
        name: existing.config.name,
        endpointUrl: existing.config.endpointUrl,
        authMode: existing.config.authMode,
        policy: policy,
        credentialEpoch: existing.config.credentialEpoch,
        createdAt: existing.config.createdAt,
        updatedAt: DateTime.utc(2026, 1, 2),
      ),
      authStatus: existing.authStatus,
      expiresAt: existing.expiresAt,
      cachedToolCount: existing.cachedToolCount,
    );
    _connectors[idx] = updated;
    notifyListeners();
    return updated;
  }

  @override
  Future<KeyringConnectorSummary> setApiKey({
    required String connectorId,
    required String apiKey,
  }) async {
    savedApiKeys.add((connectorId: connectorId, apiKey: apiKey));
    final idx = _connectors.indexWhere((c) => c.config.id == connectorId);
    final existing = _connectors[idx];
    final updated = KeyringConnectorSummary(
      config: existing.config,
      authStatus: KeyringAuthStatus.authorized,
      cachedToolCount: existing.cachedToolCount,
    );
    _connectors[idx] = updated;
    notifyListeners();
    return updated;
  }

  @override
  Future<KeyringOAuthStartResult> startOAuth(String connectorId) async =>
      KeyringOAuthStartResult(
        connectorId: connectorId,
        authorizeUrl: 'https://auth.example.com/authorize?state=st-42',
        redirectUri: 'http://127.0.0.1:54321/callback',
        state: 'st-42',
      );

  @override
  Future<KeyringOAuthStatusResult> oauthStatus(String state) async {
    oauthStatusPollCount++;
    if (oauthStatusPollCount < completeOAuthOnPoll) {
      return KeyringOAuthStatusResult(
        state: state,
        connectorId: 'acme-oauth',
        status: KeyringOAuthFlowStatus.pending,
      );
    }
    final idx = _connectors.indexWhere((c) => c.config.id == 'acme-oauth');
    final existing = _connectors[idx];
    final updated = KeyringConnectorSummary(
      config: existing.config,
      authStatus: KeyringAuthStatus.authorized,
      cachedToolCount: existing.cachedToolCount,
    );
    _connectors[idx] = updated;
    notifyListeners();
    return KeyringOAuthStatusResult(
      state: state,
      connectorId: 'acme-oauth',
      status: KeyringOAuthFlowStatus.completed,
      connector: updated,
    );
  }

  @override
  Future<KeyringSyncCatalogResult> syncCatalog(String connectorId) async {
    syncedConnectorIds.add(connectorId);
    final idx = _connectors.indexWhere((c) => c.config.id == connectorId);
    final existing = _connectors[idx];
    final updated = KeyringConnectorSummary(
      config: existing.config,
      authStatus: existing.authStatus,
      cachedToolCount: 5,
    );
    _connectors[idx] = updated;
    notifyListeners();
    return KeyringSyncCatalogResult(
      connectorId: connectorId,
      toolCount: 5,
      tools: const <KeyringToolDescriptor>[],
    );
  }

  @override
  Future<KeyringRevokeOutcome> revokeConnector(String connectorId) async {
    revokedConnectorIds.add(connectorId);
    final idx = _connectors.indexWhere((c) => c.config.id == connectorId);
    final existing = _connectors[idx];
    _connectors[idx] = KeyringConnectorSummary(
      config: existing.config,
      authStatus: KeyringAuthStatus.needsReauth,
      cachedToolCount: 0,
    );
    notifyListeners();
    return KeyringRevokeOutcome(
      connectorId: connectorId,
      localCleared: true,
      remoteRevoked: remoteRevokeSuccess,
      remoteNote: remoteRevokeSuccess ? null : 'no revocation endpoint',
    );
  }

  @override
  Future<KeyringDeleteConnectorResult> deleteConnector(
    String connectorId,
  ) async {
    deletedConnectorIds.add(connectorId);
    _connectors.removeWhere((c) => c.config.id == connectorId);
    notifyListeners();
    return KeyringDeleteConnectorResult(
      connectorId: connectorId,
      deleted: true,
      remoteRevoked: true,
    );
  }

  @override
  Future<bool> openAuthorizationUrl(String url) async {
    openedUrls.add(url);
    return true;
  }
}

Widget _wrapTab(Widget child) => MaterialApp(
  theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'supernova'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: Scaffold(
    body: SizedBox(
      width: 720,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: child,
      ),
    ),
  ),
);

void main() {
  group('ExternalMcpSettingsTab', () {
    testWidgets('displays clear unavailable guidance when sidecar binary is missing', (
      WidgetTester tester,
    ) async {
      final manager = _FakeExternalMcpManager(
        initialStatus: KeyringSidecarStatus.unavailable,
        initialStatusMessage:
            'polyglot-keyring binary was not found. Set POLYGLOT_KEYRING_BIN.',
      );
      addTearDown(manager.dispose);

      await tester.pumpWidget(
        _wrapTab(ExternalMcpSettingsTab(externalMcpService: manager)),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('POLYGLOT_KEYRING_BIN'), findsOneWidget);
      expect(find.text('Refresh'), findsOneWidget);
    });

    testWidgets(
      'supports Add Connector, Policy toggle, OAuth authorize+poll+sync, API Key modal, Revoke, and Delete',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1280, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final now = DateTime.utc(2026, 1, 1);
        final manager = _FakeExternalMcpManager(
          initialStatus: KeyringSidecarStatus.ready,
          initialVaultStatus: const KeyringVaultStatus(
            backendId: 'windows-dpapi-v1',
            securityLevel: KeyringSecurityLevel.windowsDpapi,
            keyId: 'kek-001',
            connectorCount: 2,
          ),
          initialConnectors: <KeyringConnectorSummary>[
            KeyringConnectorSummary(
              config: KeyringConnectorConfig(
                id: 'acme-oauth',
                name: 'Acme OAuth',
                endpointUrl: 'https://oauth-mcp.example.com/v1',
                authMode: KeyringAuthMode.oauth21,
                policy: KeyringPermissionPolicy.standard,
                credentialEpoch: 1,
                createdAt: now,
                updatedAt: now,
              ),
              authStatus: KeyringAuthStatus.unauthenticated,
              cachedToolCount: 0,
            ),
            KeyringConnectorSummary(
              config: KeyringConnectorConfig(
                id: 'acme-apikey',
                name: 'Acme Key',
                endpointUrl: 'https://key-mcp.example.com/v1',
                authMode: KeyringAuthMode.apiKey,
                policy: KeyringPermissionPolicy.standard,
                credentialEpoch: 1,
                createdAt: now,
                updatedAt: now,
              ),
              authStatus: KeyringAuthStatus.unauthenticated,
              cachedToolCount: 0,
            ),
          ],
        );
        addTearDown(manager.dispose);

        await tester.pumpWidget(
          _wrapTab(
            ExternalMcpSettingsTab(
              externalMcpService: manager,
              oauthPollInterval: const Duration(milliseconds: 50),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Top vault status card shows security level & connector count.
        expect(find.text('windows_dpapi'), findsOneWidget);
        expect(find.text('2 connectors'), findsOneWidget);
        expect(find.text('Acme OAuth'), findsOneWidget);
        expect(find.text('Acme Key'), findsOneWidget);

        // 1. Add Connector modal submits new connector.
        await tester.tap(find.text('Add Connector'));
        await tester.pumpAndSettle();

        final textFields = find.byType(TextField);
        await tester.enterText(textFields.at(0), 'Example Tracker');
        await tester.pump();
        await tester.enterText(textFields.at(2), 'https://tracker.example.com/mcp');
        await tester.pump();
        await tester.tap(find.text('Save Connector'));
        await tester.pumpAndSettle();

        expect(manager.upserts, hasLength(1));
        expect(manager.upserts.single.id, 'example-tracker');
        expect(manager.upserts.single.endpointUrl, 'https://tracker.example.com/mcp');
        expect(find.text('Example Tracker'), findsOneWidget);

        // 2. Policy toggle switches connector to Read Only.
        await tester.tap(find.text('Read Only').first);
        await tester.pumpAndSettle();
        expect(manager.policyChanges, hasLength(1));
        expect(manager.policyChanges.single.connectorId, 'acme-oauth');
        expect(
          manager.policyChanges.single.policy,
          KeyringPermissionPolicy.readOnly,
        );

        // 3. OAuth 2.1 Authorize -> opens browser -> polls -> auto syncs catalog.
        await tester.tap(find.text('Authorize').first);
        await tester.pump();
        expect(
          manager.openedUrls,
          equals(<String>['https://auth.example.com/authorize?state=st-42']),
        );

        // Poll 1: pending.
        await tester.pump(const Duration(milliseconds: 60));
        expect(manager.oauthStatusPollCount, 1);
        expect(manager.syncedConnectorIds, isEmpty);

        // Poll 2: completed -> triggers syncCatalog automatically.
        await tester.pump(const Duration(milliseconds: 60));
        await tester.pumpAndSettle();
        expect(manager.oauthStatusPollCount, 2);
        expect(manager.syncedConnectorIds, contains('acme-oauth'));
        expect(find.text('5 tools'), findsOneWidget);
        expect(find.text('Authorized'), findsOneWidget);

        // 4. Set API Key modal uses obscureText: true and submits via Control Plane.
        await tester.tap(find.text('Set API Key'));
        await tester.pumpAndSettle();
        final apiKeyField = tester.widget<TextField>(find.byType(TextField).last);
        expect(apiKeyField.obscureText, isTrue);
        await tester.enterText(find.byType(TextField).last, 'example-secret-key-0001');
        await tester.tap(find.text('Save Key'));
        await tester.pumpAndSettle();

        expect(manager.savedApiKeys, hasLength(1));
        expect(manager.savedApiKeys.single.connectorId, 'acme-apikey');
        expect(manager.savedApiKeys.single.apiKey, 'example-secret-key-0001');

        // 5. Revoke shows honest local + remote RFC 7009 feedback.
        await tester.tap(find.text('Revoke').first);
        await tester.pumpAndSettle();
        expect(manager.revokedConnectorIds, contains('acme-oauth'));
        expect(find.textContaining('Local credentials cleared'), findsOneWidget);
        expect(find.textContaining('Remote RFC 7009 revoked'), findsOneWidget);

        // 6. Delete prompts confirmation dialog before deleting.
        await tester.tap(find.text('Delete').first);
        await tester.pumpAndSettle();
        expect(find.text('Delete "Acme OAuth"?'), findsOneWidget);
        await tester.tap(find.text('Delete Connector'));
        await tester.pumpAndSettle();

        expect(manager.deletedConnectorIds, contains('acme-oauth'));
        expect(find.text('Acme OAuth'), findsNothing);
      },
    );
  });
}
