import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

import 'agents/agent_registry.dart';
import 'infra/acpd_ffi_service.dart';
import 'infra/app_paths.dart';
import 'infra/desktop_peer_identity_store.dart';
import 'infra/host_memory_governance.dart';
import 'infra/json_store.dart';
import 'infra/keyring/keyring_sidecar_service.dart';
import 'infra/log_buffer.dart';
import 'infra/polyglot_browser_mcp_server.dart';
import 'infra/polyglot_cu_mcp_server.dart';
import 'infra/polyglot_local_api_server.dart';
import 'infra/polyglot_plan_mcp_server.dart';
import 'infra/process_runner.dart';
import 'infra/rolling_log_sink.dart';
import 'knowledge/knowledge_context_radar_hook.dart';
import 'knowledge/knowledge_distillation_service.dart';
import 'knowledge/knowledge_mcp_handler.dart';
import 'knowledge/knowledge_service.dart';
import 'knowledge/knowledge_sqlite_store.dart';
import 'l10n/l10n.dart';
import 'services/acpd_engine_bridge.dart';
import 'services/app_settings.dart';
import 'services/built_in_browser_service.dart';
import 'services/command_registry.dart';
import 'services/composer_history_service.dart';
import 'services/computer_use_service.dart';
import 'services/desktop_knowledge_distillation_adapter.dart';
import 'services/external_mcp_service.dart';
import 'services/hooks_config_service.dart';
import 'services/hub_relay_service.dart';
import 'services/local_api_service.dart';
import 'services/pet_runtime_service.dart';
import 'services/relay/desktop_peer_trust_sync.dart';
import 'services/shell_assistant_service.dart';
import 'services/skills_registry.dart';
import 'services/web_chip_actions.dart';
import 'services/web_chip_live_service.dart';
import 'services/web_chip_yaml_plugin.dart';
import 'services/workspace_service.dart';
import 'session/agent_state_event.dart';
import 'session/hooks/hook_models.dart';
import 'session/polyglot_db.dart';
import 'session/session_manager.dart';
import 'ui/design/polyglot_theme.dart';
import 'ui/design/web_chip_presets.dart';
import 'ui/design/web_chip_site_theme.dart';
import 'ui/shell/app_shell.dart';

/// Composition root creating all backend layers once and wiring the UI shell.
final class PolyglotApp extends StatefulWidget {
  const PolyglotApp({
    super.key,
    this.settingsService,
    this.database,
  });

  /// Optional pre-loaded [SettingsService] for instant first-frame theming.
  final SettingsService? settingsService;

  /// Optional pre-opened [PolyglotDatabase] (e.g., in-memory DB in tests).
  final PolyglotDatabase? database;

  @override
  State<PolyglotApp> createState() => _PolyglotAppState();
}

final class _PolyglotAppState extends State<PolyglotApp> {
  late final AppPaths _paths;
  late final SettingsService _settingsService;
  late final bool _ownsSettingsService;
  late final PolyglotDatabase? _database;
  late final bool _ownsDatabase;
  late final WorkspaceService _workspaceService;
  late final HostMemoryRegistry _hostMemoryRegistry;
  late final LogBuffer _logBuffer;
  late final AcpdFfiService _acpdFfiService;
  late final AcpdEngineBridge _acpdEngineBridge;
  late final ProcessRunner _processRunner;
  late final AgentRegistry _agentRegistry;
  late final AgentStateEventBus _eventBus;
  late final PolyglotPlanMcpServer _planMcpServer;
  late final BuiltInBrowserService _browserService;
  late final WebChipLiveService _webChipLiveService;
  late final PolyglotBrowserMcpServer _browserMcpServer;
  late final ComputerUseService _computerUseService;
  late final PolyglotComputerUseMcpServer _computerUseMcpServer;
  late final PolyglotLocalApiService _localApiService;
  late final PolyglotLocalApiServer _localApiServer;
  late final KeyringSidecarService _keyringSidecarService;
  late final ExternalMcpService _externalMcpService;
  late final KnowledgeService _knowledgeService;
  late final KnowledgeMcpHandler _knowledgeMcpHandler;
  late final DesktopKnowledgeDistillationAdapter _knowledgeDistillationAdapter;
  late final PetRuntimeService _petRuntimeService;
  late final HubRelayService _hubRelayService;
  late final SessionManager _sessionManager;
  late final HooksConfigService _hooksConfigService;
  late final CommandRegistry _commandRegistry;
  late final SkillsRegistry _skillsRegistry;
  late final ShellAssistantService _shellAssistantService;
  late final ComposerHistoryService _composerHistoryService;
  late final WebChipPresetRegistry _webChipRegistry;
  late final WebChipYamlPluginManager _webChipYamlPluginManager;
  late ThemePreference _themePreference;
  late LocalePreference _localePreference;
  late String _accentColorId;
  late ThemeData _lightTheme;
  late ThemeData _darkTheme;
  SemanticsHandle? _computerUseSemanticsHandle;
  AppLifecycleListener? _appLifecycleListener;
  StreamSubscription<AgentStateEvent>? _cuEventBusSub;

  void _syncWebChipRegistry() {
    _webChipRegistry.syncFromSettings(_settingsService.settings);
    WebChipPresetRegistry.shared.syncFromSettings(_settingsService.settings);
  }

  void _syncHooksActiveWorkspace() {
    unawaited(
      _hooksConfigService.setActiveWorkspace(
        _workspaceService.activeWorkspacePath,
      ),
    );
  }

  void _syncWebChipYamlPlugins() {
    final plugins = _webChipYamlPluginManager.plugins;
    _webChipRegistry.syncYamlPlugins(plugins);
    WebChipPresetRegistry.shared.syncYamlPlugins(plugins);
    WebChipSiteThemeRegistry.shared.syncYamlPlugins(plugins);
    syncYamlPluginsToActionsRegistry(
      WebChipSiteActionsRegistry.shared,
      plugins,
    );
  }

  @override
  void initState() {
    super.initState();
    _paths = AppPaths.resolve();
    if (widget.settingsService != null) {
      _settingsService = widget.settingsService!;
      _ownsSettingsService = false;
    } else {
      _settingsService = SettingsService(
        store: JsonStore(filePath: _paths.settingsFilePath),
      );
      _ownsSettingsService = true;
      unawaited(_settingsService.load());
    }

    if (widget.database != null) {
      _database = widget.database;
      _ownsDatabase = false;
    } else {
      PolyglotDatabase? opened;
      try {
        opened = PolyglotDatabase.open(_paths.databaseFilePath);
      } catch (error) {
        debugPrint(
          'PolyglotDatabase.open failed ($error); falling back to in-memory.',
        );
        try {
          opened = PolyglotDatabase.inMemory();
        } catch (memError) {
          debugPrint('PolyglotDatabase.inMemory failed: $memError');
          opened = null;
        }
      }
      _database = opened;
      _ownsDatabase = opened != null;
    }

    _workspaceService = WorkspaceService(settingsService: _settingsService);
    _hostMemoryRegistry = HostMemoryRegistry();
    final attachRollingLogs =
        !kIsWeb &&
        !Platform.environment.containsKey('FLUTTER_TEST') &&
        widget.database == null;
    _logBuffer = LogBuffer(
      fileSink: attachRollingLogs
          ? RollingFileLogSink(logsDirPath: _paths.logsDirPath)
          : null,
    );
    _acpdFfiService = attachRollingLogs
        ? AcpdFfiService.initialize(
            dataDir: _paths.appDataDir,
            nodeId: kDesktopLocalEngineNodeId,
            logBuffer: _logBuffer,
            registerAsShared: true,
          )
        : AcpdFfiService(
            nodeId: kDesktopLocalEngineNodeId,
            logBuffer: _logBuffer,
          );
    _processRunner = const IoProcessRunner();
    _agentRegistry = AgentRegistry(
      processRunner: _processRunner,
      settingsService: _settingsService,
      database: _database,
      logBuffer: _logBuffer,
      environment: DesktopShellEnvironment.loadedShellEnv,
    );
    _acpdEngineBridge = AcpdEngineBridge(
      ffiService: _acpdFfiService,
      agentRegistry: _agentRegistry,
    );
    _agentRegistry.attachAcpdEngineBridge(_acpdEngineBridge);
    _eventBus = AgentStateEventBus();
    _planMcpServer = PolyglotPlanMcpServer();
    _browserService = BuiltInBrowserService(
      settingsService: _settingsService,
      paths: _paths,
      processRunner: _processRunner,
    );
    _webChipLiveService = WebChipLiveService(
      browserService: _browserService,
      settingsService: _settingsService,
      processRunner: _processRunner,
    );
    _browserMcpServer = PolyglotBrowserMcpServer(delegate: _browserService);
    _computerUseService = ComputerUseService(
      settingsService: _settingsService,
      paths: _paths,
      processRunner: _processRunner,
      // Hold steady across long multimodal reasoning gaps so the screen border
      // does not blink off/on between steps; released immediately on turn end.
      activeGuardHoldDuration: const Duration(seconds: 35),
    );
    _cuEventBusSub = _eventBus.events.listen((event) {
      if (event.state == AgentActivityState.done ||
          event.state == AgentActivityState.idle ||
          event.state == AgentActivityState.error) {
        final anyBusy = _sessionManager.sessions.any(
          (c) => c.state.isBusy,
        );
        if (!anyBusy) {
          unawaited(_computerUseService.releaseActiveControl());
        }
      }
    });
    _computerUseMcpServer = PolyglotComputerUseMcpServer(
      delegate: _computerUseService,
    );
    _localApiService = PolyglotLocalApiService(
      workspaceService: _workspaceService,
      settingsService: _settingsService,
      agentRegistry: _agentRegistry,
      getSessionManager: () => _sessionManager,
      acpdEngineBridge: _acpdEngineBridge,
      memoryRegistry: _hostMemoryRegistry,
    );
    _localApiServer = PolyglotLocalApiServer(
      delegate: _localApiService,
      discoveryFilePath: attachRollingLogs
          ? _paths.localApiDiscoveryFilePath
          : null,
    );
    _keyringSidecarService = KeyringSidecarService(
      dataDirPath: _paths.keyringDataDirPath,
      logBuffer: _logBuffer,
    );
    _externalMcpService = ExternalMcpService(
      sidecar: _keyringSidecarService,
      getSessionManager: () => _sessionManager,
    );
    _localApiServer.attachExternalMcpBridge(
      _externalMcpService.buildLocalApiBridgeBinding(),
    );
    _knowledgeService = _openKnowledgeService(attachRollingLogs);
    _settingsService.addListener(_syncKnowledgeTenant);
    _knowledgeMcpHandler = KnowledgeMcpHandler(
      knowledgeService: _knowledgeService,
    );
    _localApiServer.registerMcpExtension(_knowledgeMcpHandler);
    _skillsRegistry = SkillsRegistry();
    _shellAssistantService = ShellAssistantService(
      processRunner: _processRunner,
    );
    _composerHistoryService = ComposerHistoryService(
      storageFilePath: attachRollingLogs ? _paths.composerHistoryFilePath : null,
    );
    if (attachRollingLogs) {
      unawaited(_composerHistoryService.load());
    }
    _webChipRegistry = WebChipPresetRegistry();
    _syncWebChipRegistry();
    _settingsService.addListener(_syncWebChipRegistry);
    _webChipYamlPluginManager = WebChipYamlPluginManager(
      pluginsDirPath: _paths.webChipPluginsDirPath,
    );
    _webChipYamlPluginManager.addListener(_syncWebChipYamlPlugins);
    if (attachRollingLogs) {
      unawaited(
        _webChipYamlPluginManager.loadAll().then(
          (_) => _webChipYamlPluginManager.startWatching(),
        ),
      );
    }
    _syncProxyEnvironment();
    _settingsService.addListener(_syncProxyEnvironment);
    _syncComputerUseSemantics();
    _settingsService.addListener(_syncComputerUseSemantics);
    _sessionManager = SessionManager(
      processRunner: _processRunner,
      eventBus: _eventBus,
      logBuffer: _logBuffer,
      database: _database,
      agentRegistry: _agentRegistry,
      acpdEngineBridge: _acpdEngineBridge,
      planMcpServer: _planMcpServer,
      browserMcpServer: _browserMcpServer,
      shouldAttachBrowserMcp: () =>
          _settingsService.settings.builtInBrowserEnabled &&
          _settingsService.settings.browserMcpEnabled,
      extraBrowserMcpConfigs: _browserService.buildThirdPartyMcpConfigs,
      computerUseMcpServer: _computerUseMcpServer,
      shouldAttachComputerUseMcp: () =>
          _settingsService.settings.computerUseEnabled &&
          _settingsService.settings.computerUseMcpEnabled,
      localApiServer: _localApiServer,
      shouldAttachLocalApiMcp: () => _settingsService.settings.localApiEnabled,
      extraBuiltinHookRunners: <LifecycleHookRunner>[
        KnowledgeContextRadarHookPlugin(
          knowledgeService: _knowledgeService,
          scratchWorkspacePath: _paths.scratchWorkspaceDirPath,
        ),
      ],
      shouldPersistQueue: () => _settingsService.settings.persistPromptQueue,
      defaultSkillsRegistry: _skillsRegistry,
      shellAssistant: _shellAssistantService,
    );
    _knowledgeDistillationAdapter = DesktopKnowledgeDistillationAdapter(
      acpdEngineBridge: _acpdEngineBridge,
      getSessionManager: () => _sessionManager,
      database: _database,
      agentRegistry: _agentRegistry,
      scratchWorkspacePath: _paths.scratchWorkspaceDirPath,
    );
    _knowledgeService.attachDistillationService(
      KnowledgeDistillationService(
        knowledgeService: _knowledgeService,
        hostTurnPort: _knowledgeDistillationAdapter,
        forkPort: _knowledgeDistillationAdapter,
        fallbackPort: _knowledgeDistillationAdapter,
        transcriptExcerptLoader:
            _knowledgeDistillationAdapter.loadBoundedTranscriptExcerpt,
      ),
    );
    _hooksConfigService = HooksConfigService(
      userConfigFilePath: _paths.hooksConfigFilePath,
      trustStoreFilePath: _paths.hookTrustStoreFilePath,
      pipeline: _sessionManager.hookPipeline,
      builtinRunners: _sessionManager.hookPipeline.runners,
      logBuffer: _logBuffer,
      baseEnvironment: DesktopShellEnvironment.loadedShellEnv,
      onPipelineSynced: _sessionManager.syncHookSubscriptionsForAllSessions,
    );
    _workspaceService.addListener(_syncHooksActiveWorkspace);
    if (attachRollingLogs) {
      unawaited(
        _hooksConfigService.load(
          workspacePath: _workspaceService.activeWorkspacePath,
        ),
      );
    }
    _petRuntimeService = PetRuntimeService(
      settingsService: _settingsService,
      eventBus: _eventBus,
      getSessionManager: () => _sessionManager,
      getThemeMode: () =>
          _themePreference == ThemePreference.light ? 'light' : 'dark',
    );
    _petRuntimeService.attachStreams();
    final peerIdentityStore = DesktopPeerIdentityStore(
      protector: FileDesktopSecretProtector.forFile(
        _paths.peerIdentityFilePath,
      ),
    );
    final peerTrustSync = DesktopPeerTrustSync(
      identityStore: peerIdentityStore,
      cacheStore: FilePeerTrustCacheStore(
        filePath: _paths.peerTrustCacheFilePath,
      ),
      onLog: (msg) =>
          _logBuffer.add(LogSource.app, '[PeerTrust] $msg', tag: 'relay'),
    );
    _hubRelayService = HubRelayService(
      settingsService: _settingsService,
      workspaceService: _workspaceService,
      agentRegistry: _agentRegistry,
      getSessionManager: () => _sessionManager,
      localApiService: _localApiService,
      shellAssistant: _shellAssistantService,
      skillsRegistry: _skillsRegistry,
      logBuffer: _logBuffer,
      acpdEngineBridge: _acpdEngineBridge,
      localEngineNodeId: kDesktopLocalEngineNodeId,
      knowledgeService: _knowledgeService,
      knowledgeMcpHandler: _knowledgeMcpHandler,
      peerIdentityStore: peerIdentityStore,
      peerTrustSync: peerTrustSync,
    );
    _hubRelayService.attachSessionManager();
    _hostMemoryRegistry
      ..register(_logBuffer)
      ..register(_acpdEngineBridge)
      ..register(_browserService)
      ..register(_webChipLiveService)
      ..register(_sessionManager)
      ..register(_hubRelayService)
      ..register(_knowledgeService);
    _localApiServer.attachRemoteMcpBridge(
      onForwardRemoteMcpTool: ({
        required nodeId,
        required toolName,
        required args,
        callerSessionId,
        delegationChain = const <String>[],
      }) => _hubRelayService.callRemoteMcpTool(
        nodeId: nodeId,
        toolName: toolName,
        args: args,
        callerSessionId: callerSessionId,
        delegationChain: delegationChain,
      ),
      onListRemoteNodes: _hubRelayService.describeNodesForMcp,
      getLocalNodeId: () => _hubRelayService.localNodeId,
      getLocalNodeIdentity: () => _hubRelayService.localNodeIdentity,
    );
    if (attachRollingLogs) {
      unawaited(_hubRelayService.startIfEnabled());
    }
    if (attachRollingLogs && _settingsService.settings.petEnabled) {
      unawaited(_petRuntimeService.start());
    }
    if (attachRollingLogs) {
      unawaited(_externalMcpService.startInBackground());
    }
    if (attachRollingLogs) {
      _appLifecycleListener = AppLifecycleListener(
        onExitRequested: () async {
          await _petRuntimeService.stop();
          await _keyringSidecarService.stop();
          _acpdEngineBridge.dispose();
          _acpdFfiService.dispose();
          return ui.AppExitResponse.exit;
        },
      );
    }
    if (attachRollingLogs && _settingsService.settings.localApiEnabled) {
      unawaited(_localApiServer.ensureStarted());
    }
    if (attachRollingLogs) {
      unawaited(_workspaceService.refreshAllProjectWorktrees());
    }
    _commandRegistry = CommandRegistry();
    _commandRegistry.setCustomShortcuts(_settingsService.settings.customShortcuts);
    _settingsService.addListener(_syncCustomShortcuts);

    final initialSettings = _settingsService.settings;
    _themePreference = initialSettings.themePreference;
    _localePreference = initialSettings.localePreference;
    _accentColorId = initialSettings.accentColorId;
    _lightTheme = buildPolyglotTheme(
      brightness: Brightness.light,
      accentId: _accentColorId,
    );
    _darkTheme = buildPolyglotTheme(
      brightness: Brightness.dark,
      accentId: _accentColorId,
    );
    _settingsService.addListener(_onAppAppearanceSettingsChanged);
  }

  ({String hubServerId, String userId, String authorityNodeId})
  _resolveKnowledgeTenant() {
    final s = _settingsService.settings;
    final hubServerId = s.hubRelayUrl.trim().isNotEmpty
        ? s.hubRelayUrl.trim()
        : 'local';
    final userId = KnowledgeService.deriveTenantUserPartitionKey(
      hubToken: s.hubRelayToken,
    );
    final authorityNodeId = s.hubRelayNodeId.trim().isNotEmpty
        ? s.hubRelayNodeId.trim()
        : (s.hubRelayDeviceId.trim().isNotEmpty
              ? s.hubRelayDeviceId.trim()
              : 'local-primary');
    return (
      hubServerId: hubServerId,
      userId: userId,
      authorityNodeId: authorityNodeId,
    );
  }

  KnowledgeService _openKnowledgeService(bool persistent) {
    final tenant = _resolveKnowledgeTenant();
    if (persistent) {
      try {
        return KnowledgeService.openForTenant(
          baseDir: _paths.appDataDir,
          hubServerId: tenant.hubServerId,
          userId: tenant.userId,
          authorityNodeId: tenant.authorityNodeId,
        );
      } catch (error) {
        debugPrint(
          'KnowledgeSqliteStore.openForTenant failed ($error); falling back to in-memory.',
        );
      }
    }
    return KnowledgeService(
      store: KnowledgeSqliteStore.inMemory(
        authorityNodeId: tenant.authorityNodeId,
        hubServerId: tenant.hubServerId,
        userId: tenant.userId,
      ),
      ownsStore: true,
    );
  }

  void _syncKnowledgeTenant() {
    final tenant = _resolveKnowledgeTenant();
    try {
      _knowledgeService.rebindTenant(
        hubServerId: tenant.hubServerId,
        userId: tenant.userId,
        authorityNodeId: tenant.authorityNodeId,
      );
    } catch (error) {
      debugPrint('KnowledgeService.rebindTenant failed: $error');
    }
  }

  void _syncCustomShortcuts() {
    _commandRegistry.setCustomShortcuts(_settingsService.settings.customShortcuts);
  }

  void _syncProxyEnvironment() {
    final s = _settingsService.settings;
    DesktopShellEnvironment.configureProxyOverride(
      enabled: s.proxyEnabled,
      proxyUrl: s.proxyUrl,
      mode: s.proxyMode,
    );
  }

  /// On macOS, keep Dart semantics active when Computer Use is enabled without
  /// forcing the private native `FlutterEngine.semanticsEnabled` KVC bridge
  /// (which triggers a Flutter 3.50 `ui::AXTree` reparenting SIGSEGV when
  /// collapsing/expanding panels). Polyglot's own controls are exposed directly
  /// over the Local Control API / `polyglot_app` MCP instead.
  void _syncComputerUseSemantics() {
    if (kIsWeb ||
        !Platform.isMacOS ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    if (_settingsService.settings.computerUseEnabled) {
      _computerUseSemanticsHandle ??=
          SemanticsBinding.instance.ensureSemantics();
    } else {
      _computerUseSemanticsHandle?.dispose();
      _computerUseSemanticsHandle = null;
    }
  }

  void _onAppAppearanceSettingsChanged() {
    final s = _settingsService.settings;
    final accentChanged = s.accentColorId != _accentColorId;
    if (s.themePreference == _themePreference &&
        s.localePreference == _localePreference &&
        !accentChanged) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _themePreference = s.themePreference;
      _localePreference = s.localePreference;
      if (accentChanged) {
        _accentColorId = s.accentColorId;
        _lightTheme = buildPolyglotTheme(
          brightness: Brightness.light,
          accentId: _accentColorId,
        );
        _darkTheme = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: _accentColorId,
        );
      }
    });
    _petRuntimeService.pushCurrentStatus(force: true);
  }

  @override
  void dispose() {
    _settingsService.removeListener(_syncWebChipRegistry);
    _webChipYamlPluginManager.removeListener(_syncWebChipYamlPlugins);
    _webChipYamlPluginManager.dispose();
    _settingsService.removeListener(_syncProxyEnvironment);
    _webChipRegistry.dispose();
    _appLifecycleListener?.dispose();
    _appLifecycleListener = null;
    _petRuntimeService.dispose();
    _hostMemoryRegistry.clear();
    _settingsService.removeListener(_syncKnowledgeTenant);
    _hubRelayService.dispose();
    _knowledgeService.dispose();
    unawaited(_sessionManager.closeAll());
    _workspaceService.removeListener(_syncHooksActiveWorkspace);
    _hooksConfigService.dispose();
    _sessionManager.dispose();
    unawaited(_planMcpServer.close());
    unawaited(_browserMcpServer.close());
    unawaited(_computerUseMcpServer.close());
    unawaited(_localApiServer.close());
    _externalMcpService.dispose();
    _keyringSidecarService.dispose();
    _localApiService.dispose();
    unawaited(_browserService.closeWindow());
    _webChipLiveService.dispose();
    _browserService.dispose();
    unawaited(_cuEventBusSub?.cancel());
    _cuEventBusSub = null;
    _computerUseService.dispose();
    unawaited(_eventBus.dispose());
    _agentRegistry.dispose();
    _acpdEngineBridge.dispose();
    _acpdFfiService.dispose();
    _workspaceService.dispose();
    _logBuffer.dispose();
    _settingsService.removeListener(_syncProxyEnvironment);
    _settingsService.removeListener(_syncComputerUseSemantics);
    _computerUseSemanticsHandle?.dispose();
    _computerUseSemanticsHandle = null;
    _settingsService.removeListener(_syncCustomShortcuts);
    _settingsService.removeListener(_onAppAppearanceSettingsChanged);
    _commandRegistry.dispose();
    _skillsRegistry.dispose();
    _shellAssistantService.dispose();
    _composerHistoryService.dispose();
    if (_ownsSettingsService) {
      _settingsService.dispose();
    }
    if (_ownsDatabase) {
      _database?.close();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = switch (_themePreference) {
      ThemePreference.system => ThemeMode.system,
      ThemePreference.light => ThemeMode.light,
      ThemePreference.dark => ThemeMode.dark,
    };
    final explicitLocale = switch (_localePreference) {
      LocalePreference.system => null,
      LocalePreference.en => const Locale('en'),
      LocalePreference.zhHans => const Locale('zh'),
    };
    return WebChipRegistryScope(
      registry: _webChipRegistry,
      child: MaterialApp(
        title: 'Polyglot',
        debugShowCheckedModeBanner: false,
        themeAnimationDuration: Duration.zero,
        themeMode: themeMode,
        locale: explicitLocale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        localeResolutionCallback: (deviceLocale, supported) {
          if (deviceLocale != null &&
              deviceLocale.languageCode.toLowerCase() == 'zh') {
            return const Locale('zh');
          }
          return const Locale('en');
        },
        theme: _lightTheme,
        darkTheme: _darkTheme,
        home: AppShell(
          settingsService: _settingsService,
          workspaceService: _workspaceService,
          sessionManager: _sessionManager,
          commandRegistry: _commandRegistry,
          agentRegistry: _agentRegistry,
          logBuffer: _logBuffer,
          skillsRegistry: _skillsRegistry,
          hooksConfigService: _hooksConfigService,
          shellAssistant: _shellAssistantService,
          inputHistory: _composerHistoryService,
          browserService: _browserService,
          webChipLiveService: _webChipLiveService,
          webChipYamlPluginManager: _webChipYamlPluginManager,
          computerUseService: _computerUseService,
          petRuntimeService: _petRuntimeService,
          externalMcpService: _externalMcpService,
          hubRelayService: _hubRelayService,
          localApiService: _localApiService,
          knowledgeService: _knowledgeService,
        ),
      ),
    );
  }
}
