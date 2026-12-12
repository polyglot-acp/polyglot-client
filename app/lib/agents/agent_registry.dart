import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../infra/app_paths.dart';
import '../infra/log_buffer.dart';
import '../infra/platform_browser.dart';
import '../infra/polyglot_db.dart';
import '../infra/process_runner.dart';
import '../services/acpd_engine_bridge.dart';
import '../services/app_settings.dart';
import 'agent_adapter.dart';
import 'agent_detector.dart';
import 'agent_error.dart';
import 'agent_profile.dart';
import 'agent_quota.dart';

/// Central registry managing built-in ACP providers (`Antigravity`, `Codex`,
/// `Grok`) and user-configured Custom ACP agents, backed by SQLite capability
/// caching.
final class AgentRegistry extends ChangeNotifier {
  AgentRegistry({
    required this.processRunner,
    required this.settingsService,
    this.database,
    this.logBuffer,
    this._environment,
  }) {
    _lastAgyApiSignature = _computeAgyApiSignature();
    settingsService.addListener(_onSettingsChanged);
    _reloadFromStorage();
  }

  final ProcessRunner processRunner;
  final SettingsService settingsService;
  final PolyglotDatabase? database;
  final LogBuffer? logBuffer;
  final Map<String, String>? _environment;
  AcpdEngineBridge? _acpdEngineBridge;
  late String _lastAgyApiSignature;

  /// Attaches the embedded Rust `acpd-ffi` Surface 2 engine bridge so provider
  /// handshakes, model config probes, auth flows, quotas, and ACP logouts
  /// execute natively in Rust `acpd-core`.
  void attachAcpdEngineBridge(AcpdEngineBridge? bridge) {
    _acpdEngineBridge = bridge;
  }

  AcpdEngineBridge _requireEngineBridge() {
    final bridge = _acpdEngineBridge;
    if (bridge == null || !bridge.isAvailable) {
      throw StateError('Embedded Rust ACP engine is unavailable.');
    }
    return bridge;
  }

  String _computeAgyApiSignature() {
    final s = settingsService.settings;
    return '${s.agyUseCustomApi}|${s.agyApiKey}|${s.agyBaseUrl}';
  }

  AgentProfile _buildBuiltInAgyProfile() {
    final s = settingsService.settings;
    return AgentPresets.agy(
      environment: _environment,
      useCustomApi: s.agyUseCustomApi,
      apiKey: s.agyApiKey,
      baseUrl: s.agyBaseUrl,
    );
  }

  void _onSettingsChanged() {
    final nextSig = _computeAgyApiSignature();
    if (nextSig == _lastAgyApiSignature) return;
    _lastAgyApiSignature = nextSig;
    final nextAdapter = AgentAdapterFactory.forProfile(
      _buildBuiltInAgyProfile(),
      environment: _environment,
    );
    final idx = _adapters.indexWhere((a) => a.id == 'agy');
    if (idx >= 0) {
      _adapters[idx] = nextAdapter;
    } else {
      _adapters.insert(0, nextAdapter);
    }
    _quotas.remove('agy');
    _quotaErrors.remove('agy');
    notifyListeners();
    unawaited(detectAgent('agy', checkAuth: true));
  }

  @override
  void dispose() {
    settingsService.removeListener(_onSettingsChanged);
    super.dispose();
  }

  final List<AgentAdapter> _adapters = <AgentAdapter>[];
  final Map<String, AgentDetectionResult> _detections = {};
  final Map<String, AgentCapabilityProfile> _capabilities = {};
  final Map<String, AgentQuotaSnapshot> _quotas = {};
  final Map<String, String> _quotaErrors = {};
  final Set<String> _probingIds = <String>{};
  final Set<String> _loadingQuotaIds = <String>{};

  static const Duration _quotaCacheFreshness = Duration(minutes: 5);

  /// All registered adapters (built-in Antigravity & Codex first, then custom).
  List<AgentAdapter> get adapters => List<AgentAdapter>.unmodifiable(_adapters);

  /// All registered profiles.
  List<AgentProfile> get profiles =>
      _adapters.map((a) => a.profile).toList(growable: false);

  /// Active default agent ID (falls back safely to `agy` if deleted).
  String get defaultAgentId {
    final desired = settingsService.settings.defaultAgentId;
    if (_adapters.any((a) => a.id == desired)) return desired;
    return _adapters.isNotEmpty ? _adapters.first.id : 'agy';
  }

  /// Active default [AgentAdapter].
  AgentAdapter get defaultAdapter =>
      adapterById(defaultAgentId) ?? _adapters.first;

  /// Looks up a registered adapter by [id].
  AgentAdapter? adapterById(String id) {
    for (final adapter in _adapters) {
      if (adapter.id == id) return adapter;
    }
    return null;
  }

  /// Latest local detection snapshot for [agentId], if probed.
  AgentDetectionResult? detectionFor(String agentId) => _detections[agentId];

  /// Cached capability schema for [agentId] (loaded from SQLite on launch).
  AgentCapabilityProfile? capabilitiesFor(String agentId) =>
      _capabilities[agentId];

  /// Whether [agentId] is currently being probed.
  bool isProbing(String agentId) => _probingIds.contains(agentId);

  /// Best known subscription/account tier label for [agentId] (e.g.
  /// `"Google AI Ultra"` for Antigravity, `"ChatGPT Plus"` for Codex).
  String? tierLabelFor(String agentId) {
    final adapter = adapterById(agentId);
    if (adapter is AntigravityAgentAdapter && adapter.isCustomApiMode) {
      return adapter.customApiTierLabel;
    }
    return _capabilities[agentId]?.tierLabel ??
        _quotas[agentId]?.tierLabel ??
        _detections[agentId]?.tierLabel;
  }

  /// Latest cached subscription quota snapshot for [agentId], if any.
  AgentQuotaSnapshot? quotaFor(String agentId) => _quotas[agentId];

  /// Whether [agentId] is currently fetching live subscription quotas.
  bool isLoadingQuota(String agentId) => _loadingQuotaIds.contains(agentId);

  /// Whether any provider is currently fetching live subscription quotas.
  bool get isRefreshingAnyQuota => _loadingQuotaIds.isNotEmpty;

  /// Last quota fetch error message for [agentId], if any.
  String? quotaErrorFor(String agentId) => _quotaErrors[agentId];

  /// Stores a quota snapshot directly (used after fetch or in widget/QA tests).
  void recordQuotaSnapshot(AgentQuotaSnapshot snapshot, {bool persist = true}) {
    _quotas[snapshot.agentId] = snapshot;
    _quotaErrors.remove(snapshot.agentId);
    if (persist) {
      database?.saveQuotaSnapshot(snapshot);
    }
    if (snapshot.tierLabel != null) {
      final existing = _capabilities[snapshot.agentId];
      if (existing != null && existing.tierLabel != snapshot.tierLabel) {
        final updated = existing.copyWith(
          tierLabel: snapshot.tierLabel,
          updatedAt: DateTime.now(),
        );
        _capabilities[snapshot.agentId] = updated;
        if (persist) database?.saveCapabilityProfile(updated);
      }
    }
    notifyListeners();
  }

  /// Lazily refreshes subscription quota for [agentId].
  ///
  /// When [force] is `false`, returns the cached snapshot immediately if it was
  /// fetched within the last 5 minutes (keeping idle CPU at ~0%).
  Future<AgentQuotaSnapshot?> refreshQuota(
    String agentId, {
    bool force = false,
    String? workingDirectory,
  }) async {
    final adapter = adapterById(agentId);
    if (adapter == null || !adapter.supportsSubscriptionQuota) return null;

    final existing = _quotas[agentId];
    if (!force &&
        existing != null &&
        DateTime.now().difference(existing.fetchedAt) < _quotaCacheFreshness) {
      return existing;
    }

    if (_loadingQuotaIds.contains(agentId)) return existing;

    _loadingQuotaIds.add(agentId);
    _quotaErrors.remove(agentId);
    notifyListeners();

    try {
      final override = settingsService.settings.executableOverrideFor(agentId);
      final snapshot = await adapter.fetchUsageQuota(
        processRunner,
        engineBridge: _acpdEngineBridge,
        executableOverride: override,
        workingDirectory: workingDirectory,
        tierLabel: tierLabelFor(agentId),
        logBuffer: logBuffer,
      );
      if (snapshot != null) {
        recordQuotaSnapshot(snapshot);
      }
      return snapshot;
    } catch (error) {
      final raw = error is StateError
          ? error.message
          : classifyAgentError(error, adapter.profile).message;
      _quotaErrors[agentId] = raw;
      return existing;
    } finally {
      _loadingQuotaIds.remove(agentId);
      notifyListeners();
    }
  }

  /// Lazily refreshes subscription quotas for all supported providers in parallel.
  Future<void> refreshAllQuotas({
    bool force = false,
    String? workingDirectory,
  }) async {
    final supported = _adapters
        .where((a) => a.supportsSubscriptionQuota)
        .toList(growable: false);
    if (supported.isEmpty) return;
    await Future.wait([
      for (final adapter in supported)
        refreshQuota(
          adapter.id,
          force: force,
          workingDirectory: workingDirectory,
        ),
    ]);
  }

  /// Storage summary stats (only displayed when Developer diagnostics is ON).
  PolyglotStorageStats? readStorageStats() =>
      database?.readStorageStats(totalAgentCount: _adapters.length);

  void _reloadFromStorage() {
    _adapters.clear();
    final builtIns = <AgentProfile>[
      _buildBuiltInAgyProfile(),
      AgentPresets.codex(environment: _environment),
      AgentPresets.grok(environment: _environment),
    ];
    for (final builtIn in builtIns) {
      _adapters.add(
        AgentAdapterFactory.forProfile(builtIn, environment: _environment),
      );
    }
    final custom = database?.loadCustomAgentProfiles() ?? const <AgentProfile>[];
    for (final profile in custom) {
      if (_adapters.any((a) => a.id == profile.id)) continue;
      _adapters.add(
        AgentAdapterFactory.forProfile(profile, environment: _environment),
      );
    }

    final cached = database?.loadAllCapabilityProfiles() ?? const {};
    _capabilities.clear();
    for (final entry in cached.entries) {
      final adapter = adapterById(entry.key);
      if (adapter != null) {
        final normalizedConfigs = adapter.normalizeConfigOptions(
          entry.value.configOptions,
        );
        final normalizedThoughtByModel = <String, ConfigOption?>{};
        for (final tm in entry.value.thoughtLevelByModel.entries) {
          final opt = tm.value;
          if (opt == null) {
            normalizedThoughtByModel[tm.key] = null;
          } else {
            final normList = adapter.normalizeConfigOptions([opt]);
            normalizedThoughtByModel[tm.key] = normList.isNotEmpty
                ? normList.first
                : opt;
          }
        }
        _capabilities[entry.key] = entry.value.copyWith(
          configOptions: normalizedConfigs,
          thoughtLevelByModel: Map<String, ConfigOption?>.unmodifiable(
            normalizedThoughtByModel,
          ),
        );
      } else {
        _capabilities[entry.key] = entry.value;
      }
    }
    final cachedQuotas = database?.loadAllQuotaSnapshots() ?? const {};
    _quotas
      ..clear()
      ..addAll(cachedQuotas);
    _seedDefaultFallbackCapabilitiesIfEmpty();
  }

  /// Seeds minimal offline fallback capability profiles ONLY when an agent has
  /// never been connected yet so the UI has sane labels until first handshake.
  void _seedDefaultFallbackCapabilitiesIfEmpty() {
    if (!_capabilities.containsKey('agy')) {
      _capabilities['agy'] = const AgentCapabilityProfile(
        agentId: 'agy',
        agentName: 'Antigravity',
        agentVersion: '1.5.25',
        capabilities: AgentCapabilities(
          loadSession: true,
          promptCapabilities: PromptCapabilities(
            image: true,
            embeddedContext: true,
          ),
          sessionCapabilities: SessionCapabilities(
            list: true,
            load: true,
            resume: true,
            close: true,
            fork: true,
          ),
        ),
        configOptions: [
          ConfigOption(
            id: 'model',
            name: 'Model',
            category: 'model',
            type: 'select',
            currentValue: 'gemini-4-neon',
            options: [
              ConfigOptionChoice(value: 'gemini-4-neon', name: 'Gemini 4 Neon'),
              ConfigOptionChoice(
                value: 'gemini-4-carbon',
                name: 'Gemini 4 Carbon',
              ),
              ConfigOptionChoice(
                value: 'gemini-4-hydrogen',
                name: 'Gemini 4 Hydrogen',
              ),
              ConfigOptionChoice(
                value: 'claude-opus-5-5',
                name: 'Claude Opus 5.5',
              ),
              ConfigOptionChoice(
                value: 'claude-sonnet-5-5',
                name: 'Claude Sonnet 5.5',
              ),
            ],
          ),
          ConfigOption(
            id: 'thought_level',
            name: 'Thinking Level',
            category: 'thought_level',
            type: 'select',
            currentValue: 'high',
            options: [
              ConfigOptionChoice(value: 'low', name: 'Low'),
              ConfigOptionChoice(value: 'medium', name: 'Medium'),
              ConfigOptionChoice(value: 'high', name: 'High'),
              ConfigOptionChoice(value: 'xhigh', name: 'Extra'),
            ],
          ),
          ConfigOption(
            id: 'mode',
            name: 'Mode',
            category: 'mode',
            type: 'select',
            currentValue: 'default',
            options: [
              ConfigOptionChoice(
                value: 'default',
                name: 'Default',
                description: 'Ask before edits and commands.',
              ),
              ConfigOptionChoice(
                value: 'accept-edits',
                name: 'Accept edits',
                description: 'Approve workspace file edits automatically.',
              ),
              ConfigOptionChoice(
                value: 'auto',
                name: 'Auto',
                description: 'Approve safe actions automatically.',
              ),
              ConfigOptionChoice(
                value: 'plan',
                name: 'Plan',
                description: 'Plan carefully before executing.',
              ),
            ],
          ),
        ],
        thoughtLevelByModel: {
          'gemini-4-neon': ConfigOption(
            id: 'thought_level',
            name: 'Thinking Level',
            category: 'thought_level',
            type: 'select',
            currentValue: 'high',
            options: [
              ConfigOptionChoice(value: 'low', name: 'Low'),
              ConfigOptionChoice(value: 'medium', name: 'Medium'),
              ConfigOptionChoice(value: 'high', name: 'High'),
              ConfigOptionChoice(value: 'xhigh', name: 'Extra'),
            ],
          ),
          'gemini-4-carbon': ConfigOption(
            id: 'thought_level',
            name: 'Thinking Level',
            category: 'thought_level',
            type: 'select',
            currentValue: 'high',
            options: [
              ConfigOptionChoice(value: 'low', name: 'Low'),
              ConfigOptionChoice(value: 'medium', name: 'Medium'),
              ConfigOptionChoice(value: 'high', name: 'High'),
            ],
          ),
          'gemini-4-hydrogen': ConfigOption(
            id: 'thought_level',
            name: 'Thinking Level',
            category: 'thought_level',
            type: 'select',
            currentValue: 'high',
            options: [
              ConfigOptionChoice(value: 'low', name: 'Low'),
              ConfigOptionChoice(value: 'medium', name: 'Medium'),
              ConfigOptionChoice(value: 'high', name: 'High'),
              ConfigOptionChoice(value: 'xhigh', name: 'Extra'),
            ],
          ),
          'claude-opus-5-5': ConfigOption(
            id: 'thought_level',
            name: 'Thinking Level',
            category: 'thought_level',
            type: 'select',
            currentValue: 'medium',
            options: [
              ConfigOptionChoice(value: 'low', name: 'Low'),
              ConfigOptionChoice(value: 'medium', name: 'Medium'),
              ConfigOptionChoice(value: 'high', name: 'High'),
            ],
          ),
          'claude-sonnet-5-5': ConfigOption(
            id: 'thought_level',
            name: 'Thinking Level',
            category: 'thought_level',
            type: 'select',
            currentValue: 'medium',
            options: [
              ConfigOptionChoice(value: 'low', name: 'Low'),
              ConfigOptionChoice(value: 'medium', name: 'Medium'),
              ConfigOptionChoice(value: 'high', name: 'High'),
            ],
          ),
        },
        commands: [
          AvailableCommand(
            name: 'goal',
            description: 'Run until the specified goal is completely finished.',
            inputHint: '<task>',
          ),
          AvailableCommand(
            name: 'plan',
            description: 'Plan carefully before executing a task.',
            inputHint: '<task>',
          ),
          AvailableCommand(
            name: 'compact',
            description:
                'Compact the conversation now (summarize history to free up the context window).',
          ),
          AvailableCommand(
            name: 'schedule',
            description:
                'Run an instruction on a recurring schedule or as a one-time timer.',
            inputHint: '<when & task>',
          ),
          AvailableCommand(
            name: 'browser',
            description: 'Invoke a browser agent for web tasks.',
            inputHint: '<web task>',
          ),
          AvailableCommand(
            name: 'grill-me',
            description: 'Interview me to align on a plan.',
            inputHint: '<topic>',
          ),
          AvailableCommand(
            name: 'teamwork',
            description:
                'Invoke a team of agents to autonomously tackle large projects.',
            inputHint: '<project>',
          ),
          AvailableCommand(
            name: 'learn',
            description:
                'Reflect on recent successes or corrections to capture reusable skills or rules.',
          ),
          AvailableCommand(
            name: 'boost',
            description:
                'Invoke the Boost multi-agent orchestrator for complex tasks.',
            inputHint: '<task>',
          ),
        ],
      );
    }

    if (!_capabilities.containsKey('codex')) {
      _capabilities['codex'] = const AgentCapabilityProfile(
        agentId: 'codex',
        agentName: 'Codex',
        agentVersion: '2.13.0',
        capabilities: AgentCapabilities(
          loadSession: true,
          promptCapabilities: PromptCapabilities(
            image: true,
            embeddedContext: true,
          ),
          sessionCapabilities: SessionCapabilities(
            list: true,
            load: true,
            resume: true,
            close: true,
            fork: true,
          ),
        ),
        authMethods: [
          AuthMethod(
            id: 'chat-gpt',
            name: 'ChatGPT',
            description:
                'Sign in with your ChatGPT Plus / Pro account in the browser.',
          ),
          AuthMethod(
            id: 'chat-gpt-device-code',
            name: 'ChatGPT (device code)',
            description:
                'Sign in to ChatGPT by opening a verification page and entering a one-time code.',
          ),
          AuthMethod(
            id: 'api-key',
            name: 'OpenAI API Key',
            description:
                'Use a pay-as-you-go OPENAI_API_KEY from your environment or input.',
          ),
        ],
        configOptions: [
          ConfigOption(
            id: 'model',
            name: 'Model',
            category: 'model',
            type: 'select',
            currentValue: '6.2-astra',
            options: [
              ConfigOptionChoice(value: '6.2-astra', name: '6.2 Astra'),
              ConfigOptionChoice(value: '6.2-sol', name: '6.2 Sol'),
              ConfigOptionChoice(value: '6.1-terra', name: '6.1 Terra'),
              ConfigOptionChoice(value: '6.1-sol', name: '6.1 Sol'),
              ConfigOptionChoice(value: '6-astra', name: '6 Astra'),
              ConfigOptionChoice(value: '6-sol', name: '6 Sol'),
            ],
          ),
          ConfigOption(
            id: 'reasoning_effort',
            name: 'Reasoning Effort',
            category: 'thought_level',
            type: 'select',
            currentValue: 'xhigh',
            options: [
              ConfigOptionChoice(
                value: 'low',
                name: 'Low',
                description: 'Quick lookups & edits',
              ),
              ConfigOptionChoice(
                value: 'medium',
                name: 'Medium',
                description: 'Everyday coding balance',
              ),
              ConfigOptionChoice(
                value: 'high',
                name: 'High',
                description: 'Thorough analysis',
              ),
              ConfigOptionChoice(
                value: 'xhigh',
                name: 'Xhigh',
                description: 'Multi-file refactors',
              ),
              ConfigOptionChoice(
                value: 'max',
                name: 'Max',
                description: 'Complex architecture',
              ),
              ConfigOptionChoice(
                value: 'ultra',
                name: 'Ultra',
                description: 'Maximum reasoning depth',
              ),
            ],
          ),
          ConfigOption(
            id: 'fast-mode',
            name: 'Fast Mode',
            category: 'speed',
            type: 'select',
            currentValue: 'off',
            options: [
              ConfigOptionChoice(value: 'off', name: 'Off'),
              ConfigOptionChoice(value: 'on', name: 'On'),
            ],
          ),
          ConfigOption(
            id: 'mode',
            name: 'Mode',
            category: 'mode',
            type: 'select',
            currentValue: 'auto-review',
            options: [
              ConfigOptionChoice(
                value: 'read-only',
                name: 'Read-only',
                description: 'Inspect files without modifying workspace.',
              ),
              ConfigOptionChoice(
                value: 'workspace-access',
                name: 'Workspace access',
                description: 'Edit files inside workspace; ask for shell.',
              ),
              ConfigOptionChoice(
                value: 'auto-review',
                name: 'Auto review',
                description: 'Approve safe actions automatically.',
              ),
              ConfigOptionChoice(
                value: 'full-access',
                name: 'Full access',
                description: 'Unrestricted workspace and command execution.',
              ),
            ],
          ),
          ConfigOption(
            id: 'collaboration_mode',
            name: 'Collaboration Mode',
            category: 'collaboration_mode',
            type: 'select',
            currentValue: 'default',
            options: [
              ConfigOptionChoice(value: 'default', name: 'Default'),
              ConfigOptionChoice(
                value: 'plan',
                name: 'Plan',
                description: 'Plan carefully before executing changes.',
              ),
            ],
          ),
        ],
        commands: [
          AvailableCommand(
            name: 'review',
            description: 'Review current workspace diff or PR changes',
          ),
          AvailableCommand(
            name: 'plan',
            description: 'Switch Codex collaboration mode to Plan',
          ),
          AvailableCommand(
            name: 'mcp',
            description: 'Inspect connected MCP servers and tools',
          ),
          AvailableCommand(
            name: 'skills',
            description: 'Browse workspace and user skills',
          ),
          AvailableCommand(
            name: 'status',
            description: 'Show active session, auth state and quota',
          ),
        ],
      );
    }

    if (!_capabilities.containsKey('grok')) {
      _capabilities['grok'] = const AgentCapabilityProfile(
        agentId: 'grok',
        agentName: 'Grok',
        capabilities: AgentCapabilities(
          loadSession: true,
          promptCapabilities: PromptCapabilities(
            image: true,
            embeddedContext: true,
          ),
          sessionCapabilities: SessionCapabilities(
            list: true,
            resume: true,
            close: true,
          ),
          mcpCapabilities: McpCapabilities(http: true, sse: true),
        ),
        authMethods: [
          AuthMethod(
            id: GrokAgentAdapter.browserAuthMethodId,
            name: 'Grok Subscription (Browser)',
            description: 'Sign in with your Grok / X account in the browser.',
          ),
          AuthMethod(
            id: GrokAgentAdapter.deviceAuthMethodId,
            name: 'Grok (device code)',
            description:
                'Sign in via a verification page and one-time device code.',
          ),
        ],
        configOptions: [
          ConfigOption(
            id: 'model',
            name: 'Model',
            category: 'model',
            type: 'select',
            currentValue: 'grok-4.7',
            options: [
              ConfigOptionChoice(value: 'grok-4.7', name: 'Grok 4.7'),
              ConfigOptionChoice(
                value: 'grok-4.7-build-fast',
                name: 'Grok 4.7 Fast',
              ),
              ConfigOptionChoice(value: 'grok-4.6', name: 'Grok 4.6'),
              ConfigOptionChoice(value: 'grok-4.5', name: 'Grok 4.5'),
            ],
          ),
          ConfigOption(
            id: 'reasoning_effort',
            name: 'Reasoning Effort',
            category: 'thought_level',
            type: 'select',
            currentValue: 'high',
            options: [
              ConfigOptionChoice(value: 'low', name: 'Low'),
              ConfigOptionChoice(value: 'medium', name: 'Medium'),
              ConfigOptionChoice(value: 'high', name: 'High'),
              ConfigOptionChoice(value: 'xhigh', name: 'Extra High'),
            ],
          ),
          ConfigOption(
            id: 'mode',
            name: 'Mode',
            category: 'mode',
            type: 'select',
            currentValue: 'default',
            options: [
              ConfigOptionChoice(value: 'default', name: 'Default'),
              ConfigOptionChoice(value: 'acceptEdits', name: 'Accept edits'),
              ConfigOptionChoice(value: 'auto', name: 'Auto'),
              ConfigOptionChoice(value: 'plan', name: 'Plan'),
            ],
          ),
        ],
      );
    }
  }

  /// Probes all registered agents asynchronously (fast local phase, then auth).
  Future<void> detectAll({bool checkAuth = true}) async {
    await Future.wait([
      for (final adapter in List<AgentAdapter>.of(_adapters))
        detectAgent(adapter.id, checkAuth: checkAuth),
    ]);
  }

  /// Probes one agent by [agentId].
  Future<AgentDetectionResult?> detectAgent(
    String agentId, {
    bool checkAuth = true,
  }) async {
    final adapter = adapterById(agentId);
    if (adapter == null) return null;

    _probingIds.add(agentId);
    notifyListeners();

    try {
      final override = settingsService.settings.executableOverrideFor(agentId);
      final fast = await adapter.detect(
        processRunner,
        executableOverride: override,
        checkAuth: false,
      );
      _detections[agentId] = fast;
      notifyListeners();

      if (!fast.installed || !checkAuth || adapter.profile.authCheckArgs.isEmpty) {
        // Persist any locally discovered tier label (e.g. Codex ChatGPT Plus)
        if (fast.tierLabel != null) {
          final existing = _capabilities[agentId];
          if (existing != null && existing.tierLabel != fast.tierLabel) {
            final updated = existing.copyWith(
              tierLabel: fast.tierLabel,
              updatedAt: DateTime.now(),
            );
            _capabilities[agentId] = updated;
            database?.saveCapabilityProfile(updated);
          }
        }
        if (adapter is CodexAgentAdapter &&
            fast.installed &&
            fast.authStatus == AgentAuthStatus.signedIn) {
          unawaited(
            CodexAgentAdapter.prewarmCacheInBackground(
              processRunner,
              executableOverride: override,
              environment: _environment,
              logBuffer: logBuffer,
            ),
          );
        }
        return fast;
      }

      final full = await adapter.detect(
        processRunner,
        executableOverride: override,
        checkAuth: true,
      );
      _detections[agentId] = full;
      return full;
    } finally {
      _probingIds.remove(agentId);
      notifyListeners();
    }
  }

  /// Updates the cached capability schema after a real live ACP handshake.
  void recordLiveCapabilities({
    required String agentId,
    InitializeResult? initResult,
    SessionNewResult? sessionResult,
    List<ConfigOption>? configOptions,
    Map<String, ConfigOption?>? thoughtLevelByModel,
    List<AvailableCommand>? commands,
  }) {
    final adapter = adapterById(agentId);
    final prev =
        _capabilities[agentId] ?? AgentCapabilityProfile(agentId: agentId);
    final tier =
        adapter?.extractTierLabel(
          initResult: initResult,
          sessionResult: sessionResult,
          detection: _detections[agentId],
        ) ??
        sessionResult?.tierName ??
        prev.tierLabel;

    final extractedConfig =
        adapter?.extractConfigOptions(
          initResult: initResult,
          sessionResult: sessionResult,
        ) ??
        const <ConfigOption>[];
    final hasFreshConfig =
        (configOptions != null && configOptions.isNotEmpty) ||
        extractedConfig.isNotEmpty ||
        (sessionResult != null && sessionResult.configOptions.isNotEmpty);
    final rawResolvedConfig = (configOptions != null && configOptions.isNotEmpty)
        ? configOptions
        : (extractedConfig.isNotEmpty
              ? extractedConfig
              : (sessionResult != null && sessionResult.configOptions.isNotEmpty
                    ? sessionResult.configOptions
                    : prev.configOptions));
    final resolvedConfig = adapter != null
        ? adapter.normalizeConfigOptions(rawResolvedConfig)
        : rawResolvedConfig;

    final nextThoughtByModel = <String, ConfigOption?>{
      ...prev.thoughtLevelByModel,
    };
    if (thoughtLevelByModel != null) {
      for (final entry in thoughtLevelByModel.entries) {
        final opt = entry.value;
        if (opt == null) {
          nextThoughtByModel[entry.key] = null;
        } else if (adapter != null) {
          final norm = adapter.normalizeConfigOptions([opt]);
          nextThoughtByModel[entry.key] = norm.isNotEmpty ? norm.first : opt;
        } else {
          nextThoughtByModel[entry.key] = opt;
        }
      }
    }
    if (hasFreshConfig) {
      final activeModelId = AgentAdapter.findOptionForSlot(
        resolvedConfig,
        AgentConfigSlot.model,
      )?.currentValue;
      if (activeModelId != null && activeModelId.isNotEmpty) {
        nextThoughtByModel[activeModelId] = AgentAdapter.findOptionForSlot(
          resolvedConfig,
          AgentConfigSlot.thoughtLevel,
        );
      }
    }

    final extractedCommands =
        adapter?.extractCommands(
          initResult: initResult,
          sessionResult: sessionResult,
        ) ??
        const <AvailableCommand>[];
    final resolvedCommands = (commands != null && commands.isNotEmpty)
        ? commands
        : (extractedCommands.isNotEmpty ? extractedCommands : prev.commands);

    final updated = AgentCapabilityProfile(
      agentId: agentId,
      agentName: initResult?.agentInfo?.name ?? prev.agentName,
      agentVersion: initResult?.resolvedVersion ?? prev.agentVersion,
      tierLabel: tier,
      capabilities: initResult?.agentCapabilities ?? prev.capabilities,
      configOptions: resolvedConfig,
      thoughtLevelByModel: Map<String, ConfigOption?>.unmodifiable(
        nextThoughtByModel,
      ),
      authMethods: (initResult != null && initResult.authMethods.isNotEmpty)
          ? initResult.authMethods
          : prev.authMethods,
      commands: resolvedCommands,
      updatedAt: DateTime.now(),
    );
    _capabilities[agentId] = updated;
    database?.saveCapabilityProfile(updated);
    notifyListeners();
  }

  final Set<String> _probingModelConfigIds = <String>{};
  final Set<String> _probedModelConfigIds = <String>{};

  /// Lazily queries the live ACP server once per app run via Rust `acpd-core`
  /// (`provider.probe` with `includeModelConfigProbe: true`) to discover the
  /// exact per-model `thought_level` / `reasoning_effort` options for every
  /// model advertised by [agentId] and persists them in SQLite.
  Future<void> probeModelThoughtLevels(
    String agentId, {
    String? workingDirectory,
    bool force = false,
  }) async {
    final adapter = adapterById(agentId);
    if (adapter == null) return;
    final bridge = _acpdEngineBridge;
    if (bridge == null || !bridge.isAvailable) return;
    if (!force &&
        (_probingModelConfigIds.contains(agentId) ||
            _probedModelConfigIds.contains(agentId))) {
      return;
    }
    final det = _detections[agentId];
    if (det != null && (!det.installed || !det.isReady)) return;

    _probingModelConfigIds.add(agentId);
    try {
      final cwd = await _resolveAuthCwd(workingDirectory);
      final override = settingsService.settings.executableOverrideFor(agentId);
      await bridge.ensureProviderProfile(
        adapter.profile,
        executableOverride: override,
      );
      final res = await bridge.probeProvider(
        providerId: agentId,
        workingDirectory: cwd,
        includeSessionProbe: true,
        includeModelConfigProbe: true,
        timeout: const Duration(seconds: 60),
      );
      final parsed = _parseProbeResponse(res, adapter.profile);
      final baseConfigs = adapter.normalizeConfigOptions(parsed.configOptions);
      final discovered = <String, ConfigOption?>{};
      final modelOpt = AgentAdapter.findOptionForSlot(
        baseConfigs,
        AgentConfigSlot.model,
      );
      if (modelOpt != null) {
        discovered[modelOpt.currentValue] = AgentAdapter.findOptionForSlot(
          baseConfigs,
          AgentConfigSlot.thoughtLevel,
        );
      }
      final rawModelMap = res['modelConfigOptions'];
      if (rawModelMap is Map) {
        for (final entry in rawModelMap.entries) {
          final modelValue = entry.key.toString();
          final rawList = entry.value;
          if (rawList is! List) continue;
          final parsedList = rawList
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => ConfigOption.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false);
          final norm = adapter.normalizeConfigOptions(parsedList);
          discovered[modelValue] = AgentAdapter.findOptionForSlot(
            norm,
            AgentConfigSlot.thoughtLevel,
          );
        }
      }
      _probedModelConfigIds.add(agentId);
      recordLiveCapabilities(
        agentId: agentId,
        initResult: parsed.initResult,
        configOptions: baseConfigs,
        thoughtLevelByModel: discovered,
        commands: parsed.commands,
      );
    } catch (_) {
      // Non-fatal: UI keeps cached fallback options until live session connects.
    } finally {
      _probingModelConfigIds.remove(agentId);
    }
  }

  /// Adds or updates a custom ACP profile and persists it to SQLite.
  Future<void> upsertCustomProfile(
    AgentProfile profile, {
    AgentCapabilityProfile? discoveredCapabilities,
  }) async {
    final customProfile = profile.copyWith(
      isBuiltIn: false,
      providerKind: AgentProviderKind.custom,
    );
    database?.saveCustomAgentProfile(customProfile);
    final adapter = AgentAdapterFactory.forProfile(
      customProfile,
      environment: _environment,
    );
    final existingIdx = _adapters.indexWhere((a) => a.id == customProfile.id);
    if (existingIdx >= 0) {
      _adapters[existingIdx] = adapter;
    } else {
      _adapters.add(adapter);
    }
    if (discoveredCapabilities != null) {
      _capabilities[customProfile.id] = discoveredCapabilities;
      database?.saveCapabilityProfile(discoveredCapabilities);
    }
    notifyListeners();
    unawaited(detectAgent(customProfile.id, checkAuth: false));
  }

  /// Removes a user-added custom ACP profile.
  Future<void> removeCustomProfile(String id) async {
    final adapter = adapterById(id);
    if (adapter == null || adapter.isBuiltIn) return;
    _adapters.removeWhere((a) => a.id == id);
    _detections.remove(id);
    _capabilities.remove(id);
    _quotas.remove(id);
    _quotaErrors.remove(id);
    database?.deleteCustomAgentProfile(id);
    if (settingsService.settings.defaultAgentId == id) {
      await settingsService.setDefaultAgentId('agy');
    }
    notifyListeners();
  }

  /// Runs a live non-destructive `initialize` + `session/new` handshake probe
  /// against [profile] via Rust `acpd-core` to validate a Custom ACP server.
  Future<AgentHandshakeResult> testHandshake(
    AgentProfile profile, {
    String? workingDirectory,
    String? executableOverride,
  }) async {
    final cwd = workingDirectory ?? Directory.current.path;
    try {
      final bridge = _requireEngineBridge();
      await bridge.ensureProviderProfile(
        profile,
        executableOverride: executableOverride,
      );
      final res = await bridge.probeProvider(
        providerId: profile.id,
        workingDirectory: cwd,
        includeSessionProbe: true,
      );
      final parsed = _parseProbeResponse(res, profile);
      final cap = AgentCapabilityProfile(
        agentId: profile.id,
        agentName: parsed.initResult.agentInfo?.name ?? profile.name,
        agentVersion: parsed.initResult.agentInfo?.version,
        tierLabel: parsed.tierName,
        capabilities: parsed.initResult.agentCapabilities,
        configOptions: parsed.configOptions,
        authMethods: parsed.initResult.authMethods,
        commands: parsed.commands,
        updatedAt: DateTime.now(),
      );
      return AgentHandshakeResult(
        success: true,
        protocolVersion: parsed.initResult.protocolVersion,
        agentName: parsed.initResult.agentInfo?.name ?? profile.name,
        agentVersion: parsed.initResult.agentInfo?.version,
        loadSession: parsed.initResult.agentCapabilities.loadSession,
        configOptionCount: parsed.configOptions.length,
        capabilityProfile: cap,
      );
    } catch (error) {
      final classified = classifyAgentError(error, profile);
      return AgentHandshakeResult(
        success: false,
        errorMessage: classified.message,
      );
    }
  }

  /// Resolves an existing directory safe for short-lived agent connections
  /// (prefers [workingDirectory] when valid, otherwise Polyglot's scratch dir).
  Future<String> _resolveAuthCwd(String? workingDirectory) async {
    final trimmed = workingDirectory?.trim();
    if (trimmed != null &&
        trimmed.isNotEmpty &&
        await Directory(trimmed).exists()) {
      return trimmed;
    }
    final scratch = AppPaths.resolve(
      environment: _environment,
    ).scratchWorkspaceDirPath;
    await Directory(scratch).create(recursive: true);
    return scratch;
  }

  /// Queries live `authMethods` via a quick `provider.probe` handshake and
  /// caches them so newly supported methods (like `chat-gpt-device-code`) appear.
  Future<List<AuthMethod>> refreshAuthMethods(
    String agentId, {
    String? workingDirectory,
  }) async {
    final adapter = adapterById(agentId);
    if (adapter == null) return const [];
    final bridge = _acpdEngineBridge;
    if (bridge == null || !bridge.isAvailable) {
      return _capabilities[agentId]?.authMethods ?? const [];
    }
    final override = settingsService.settings.executableOverrideFor(agentId);
    try {
      final cwd = await _resolveAuthCwd(workingDirectory);
      await bridge.ensureProviderProfile(
        adapter.profile,
        executableOverride: override,
      );
      final res = await bridge.probeProvider(
        providerId: agentId,
        workingDirectory: cwd,
        includeSessionProbe: false,
      );
      final parsed = _parseProbeResponse(res, adapter.profile);
      if (parsed.initResult.authMethods.isNotEmpty) {
        recordLiveCapabilities(
          agentId: agentId,
          initResult: parsed.initResult,
        );
        return parsed.initResult.authMethods;
      }
      return _capabilities[agentId]?.authMethods ?? const [];
    } catch (_) {
      return _capabilities[agentId]?.authMethods ?? const [];
    }
  }

  /// Runs ACP `authenticate(methodId)` for [agentId] via Rust `acpd-core`
  /// (`provider.auth`), streaming stderr lines for Grok device-code parsing and
  /// routing URL elicitations through [PlatformBrowser].
  Future<String?> runAuthenticate({
    required String agentId,
    required String methodId,
    Map<String, Object?>? meta,
    bool logoutFirst = false,
    String? workingDirectory,
    void Function(ElicitationRequest request)? onUrlPrompt,
    void Function(VoidCallback cancel)? onRegisterCancel,
  }) async {
    final adapter = adapterById(agentId);
    if (adapter == null) return 'Agent "$agentId" not found.';
    final override = settingsService.settings.executableOverrideFor(agentId);
    var cancelledByUser = false;
    onRegisterCancel?.call(() {
      cancelledByUser = true;
      _acpdEngineBridge?.cancelProviderAuth(agentId);
    });
    final isGrok = adapter.providerKind == AgentProviderKind.grok;
    final isGrokOauth =
        isGrok &&
        (methodId == GrokAgentAdapter.browserAuthMethodId ||
            (methodId == GrokAgentAdapter.acpAuthMethodId &&
                meta?['use_oauth'] == true));
    final grokStderrParser = isGrok ? GrokAuthStderrParser() : null;
    var openedBrowserUrl = '';

    try {
      final bridge = _requireEngineBridge();
      final cwd = await _resolveAuthCwd(workingDirectory);
      await bridge.ensureProviderProfile(
        adapter.profile,
        executableOverride: override,
      );
      if (cancelledByUser) return 'Sign-in cancelled.';

      var wireMethodId = methodId;
      Map<String, Object?>? wireMeta = meta;
      if (isGrok) {
        wireMethodId = GrokAgentAdapter.acpAuthMethodId;
        wireMeta = <String, Object?>{
          ...?meta,
          'headless': true,
          if (isGrokOauth) 'use_oauth': true,
          if (logoutFirst) 'reauth': true,
        };
      }

      final res = await bridge.authenticateProvider(
        providerId: agentId,
        methodId: wireMethodId,
        workingDirectory: cwd,
        meta: wireMeta,
        logoutFirst: logoutFirst,
        onStderrLine: grokStderrParser == null
            ? null
            : (line) {
                if (cancelledByUser) return;
                final prompt = grokStderrParser.feedLine(line);
                if (prompt == null) return;
                onUrlPrompt?.call(prompt.toElicitationRequest());
                // In OIDC browser mode (`use_oauth: true`), `grok` itself
                // opens the default browser; only auto-launch for headless
                // device-code mode so we never open duplicate browser tabs.
                if (!isGrokOauth && openedBrowserUrl != prompt.url) {
                  openedBrowserUrl = prompt.url;
                  unawaited(PlatformBrowser.openUrl(prompt.url));
                }
              },
        onElicitationRequest: (request) async {
          if (request.isUrlMode &&
              request.url != null &&
              request.url!.trim().isNotEmpty) {
            onUrlPrompt?.call(request);
            await PlatformBrowser.openUrl(request.url!);
            return const ElicitationResponse.accept();
          }
          return const ElicitationResponse.cancel();
        },
      );
      if (cancelledByUser) return 'Sign-in cancelled.';

      final rawAuth = res['authMethods'];
      if (rawAuth is List && rawAuth.isNotEmpty) {
        final methods = rawAuth
            .whereType<Map<Object?, Object?>>()
            .map(
              (m) => AuthMethod.fromJson(
                m.map((k, v) => MapEntry(k.toString(), v)),
              ),
            )
            .toList(growable: false);
        if (methods.isNotEmpty) {
          recordLiveCapabilities(
            agentId: agentId,
            initResult: InitializeResult(
              protocolVersion: 1,
              agentCapabilities: const AgentCapabilities(),
              authMethods: methods,
            ),
          );
        }
      }

      await detectAgent(agentId, checkAuth: true);
      unawaited(refreshQuota(agentId, force: true, workingDirectory: cwd));
      return null;
    } catch (error) {
      if (cancelledByUser) return 'Sign-in cancelled.';
      return classifyAgentError(error, adapter.profile).message;
    }
  }

  /// Runs ACP `logout` (or CLI logout fallback) for [agentId] via Rust
  /// `acpd-core` and refreshes local auth detection.
  Future<String?> runLogout({
    required String agentId,
    String? workingDirectory,
  }) async {
    final adapter = adapterById(agentId);
    if (adapter == null) return 'Agent "$agentId" not found.';
    final override = settingsService.settings.executableOverrideFor(agentId);
    try {
      final cwd = await _resolveAuthCwd(workingDirectory);
      final bridge = _acpdEngineBridge;
      var loggedOut = false;
      if (bridge != null && bridge.isAvailable) {
        await bridge.ensureProviderProfile(
          adapter.profile,
          executableOverride: override,
        );
        try {
          await bridge.logoutProvider(
            providerId: agentId,
            workingDirectory: cwd,
          );
          loggedOut = true;
        } catch (_) {
          // Fall back to CLI logout below when ACP logout is unsupported.
        }
      }
      if (!loggedOut) {
        loggedOut = await adapter.logoutViaCli(
          processRunner,
          executableOverride: override,
        );
      }
      if (!loggedOut) {
        return '${adapter.name} does not support signing out from Polyglot.';
      }
      _quotas.remove(agentId);
      await detectAgent(agentId, checkAuth: true);
      return null;
    } catch (error) {
      return classifyAgentError(error, adapter.profile).message;
    }
  }

  _ParsedProbePayload _parseProbeResponse(
    Map<String, Object?> res,
    AgentProfile profile,
  ) {
    final protocolVersion = (res['protocolVersion'] as num?)?.toInt() ?? 1;
    final rawInfo = res['agentInfo'];
    final info = rawInfo is Map
        ? AgentInfo.fromJson(rawInfo.map((k, v) => MapEntry(k.toString(), v)))
        : null;
    final rawCaps = res['agentCapabilities'];
    final caps = rawCaps is Map
        ? AgentCapabilities.fromJson(
            rawCaps.map((k, v) => MapEntry(k.toString(), v)),
          )
        : const AgentCapabilities();
    final rawAuth = res['authMethods'];
    final authMethods = rawAuth is List
        ? rawAuth
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => AuthMethod.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : const <AuthMethod>[];
    final rawConfigs = res['configOptions'];
    final configs = rawConfigs is List
        ? rawConfigs
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => ConfigOption.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : const <ConfigOption>[];
    final rawCommands = res['commands'];
    final commands = rawCommands is List
        ? rawCommands
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => AvailableCommand.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : const <AvailableCommand>[];
    return _ParsedProbePayload(
      initResult: InitializeResult(
        protocolVersion: protocolVersion,
        agentInfo: info,
        agentCapabilities: caps,
        authMethods: authMethods,
      ),
      configOptions: configs,
      commands: commands,
      tierName: res['tierName'] as String?,
    );
  }
}

final class _ParsedProbePayload {
  const _ParsedProbePayload({
    required this.initResult,
    required this.configOptions,
    required this.commands,
    this.tierName,
  });

  final InitializeResult initResult;
  final List<ConfigOption> configOptions;
  final List<AvailableCommand> commands;
  final String? tierName;
}
