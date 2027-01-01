import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../agents/agent_adapter.dart';
import '../../agents/agent_error.dart';
import '../../infra/process_runner.dart';
import '../hooks/session_hook_pipeline.dart';
import '../hub_session_mapper.dart';
import '../session_ports.dart';
import '../transcript_models.dart';
import 'session_config_coordinator.dart';
import 'session_runtime_host.dart';

/// Bridges a local `SessionController` to embedded Rust `acpd-ffi` Surface 2:
/// session creation/hydration, loopback Desktop MCP collection, sequence-tracked
/// Hub Protocol v1 event reduction, resync, and idle memory disconnect.
///
/// Origin: ADR 0006 / ADR 0010 (Phase 2b) — extracted from `SessionController`.
final class SessionRustRuntimeBridge {
  SessionRustRuntimeBridge(this._host);

  final SessionRuntimeHost _host;
  bool _rustSessionRegistered = false;
  Future<void>? _rustSessionInitFuture;
  bool _deleteOnClose = false;
  bool _closeWaitExpired = false;
  final SessionSyncTracker _rustSyncTracker = SessionSyncTracker();
  List<String> _hookSystemPromptBlocks = const <String>[];
  Map<String, String> _hookEnvOverrides = const <String, String>{};
  String? _pendingFirstPromptHookPrefix;
  final Set<String> _observedTerminalToolCallIds = <String>{};
  bool _hookSubscriptionsDirty = false;

  /// Consumes any one-shot first-prompt fallback prefix produced by
  /// `SessionStart` / `SessionHydrate` hooks when the active provider does not
  /// advertise `sessionCapabilities.systemPrompt` (`ADR 0008 §3`).
  String? takePendingFirstPromptHookPrefix() {
    final prefix = _pendingFirstPromptHookPrefix;
    _pendingFirstPromptHookPrefix = null;
    return prefix;
  }

  /// Restores the one-shot first-prompt hook fallback prefix if `sendPrompt`
  /// fails before dispatch completes.
  void restorePendingFirstPromptHookPrefix(String prefix) {
    if (prefix.trim().isNotEmpty && _pendingFirstPromptHookPrefix == null) {
      _pendingFirstPromptHookPrefix = prefix;
    }
  }

  /// Whether this session currently holds a live session inside Rust `acpd-core`.
  bool get isRegistered => _rustSessionRegistered;

  /// Whether a Rust session creation/hydration RPC is currently in flight.
  bool get isInitializing => _rustSessionInitFuture != null;

  /// Latest Hub Protocol v1 sequence number observed from Rust `AcpdEngine`.
  int get lastRustSeq => _rustSyncTracker.lastSeq;

  /// Registers the session event listener with `acpdEngine` when available.
  void attachListener() {
    if (_host.isRustEngineBacked) {
      _host.acpdEngine!.registerSessionListener(
        _host.state.id,
        handleRustEngineEvent,
      );
    }
  }

  /// Disconnects and evicts the Rust session during background idle reaping.
  Future<void> disconnectForIdle() async {
    _observedTerminalToolCallIds.clear();
    final engine = _host.acpdEngine;
    if (engine != null && _rustSessionRegistered) {
      _rustSessionRegistered = false;
      _rustSyncTracker.applySnapshot(0);
      await engine.disconnectSession(_host.state.id, evict: true);
    }
  }

  /// Records a standardized unavailable-engine error into session state.
  void reportEngineUnavailable() {
    const err = AgentError(
      message: 'Embedded Rust ACP engine (acpd_ffi) is unavailable.',
      fixHint:
          'Ensure acpd_ffi is bundled next to the executable and restart Polyglot.',
    );
    applyRustApplyResult(
      HubSessionMapper.applyError(_host.state, error: err, now: _host.now()),
    );
  }

  /// Registers or hydrates this session inside embedded Rust `AcpdEngine`
  /// (or triggers remote reconnect for mirrored sessions).
  Future<void> connect({bool manualRetry = false}) async {
    if (_host.isDisposed) return;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      remote.onReconnect?.call(manualRetry: manualRetry);
      return;
    }
    if (!_host.isRustEngineBacked) {
      reportEngineUnavailable();
      return;
    }
    try {
      await ensureHydrated(forceReconnect: manualRetry);
      if (_host.state.error != null) {
        _host.updateState(
          _host.state.copyWith(clearError: true),
          persist: false,
        );
      }
    } catch (error) {
      final classified = classifyAgentError(error, _host.profile);
      applyRustApplyResult(
        HubSessionMapper.applyError(
          _host.state,
          error: classified,
          now: _host.now(),
        ),
      );
      rethrow;
    }
  }

  /// Ensures this session is registered/hydrated in embedded Rust `AcpdEngine`.
  ///
  /// Safe to call concurrently; idempotent once created or hydrated. Cold-restored
  /// SQLite sessions hydrate via `session.hydrate` carrying `providerAffinities`,
  /// `entries`, `plan`, `configOptions`, `availableCommands`, and Desktop MCP
  /// URLs without any database logic inside Rust.
  Future<void> ensureHydrated({bool forceReconnect = false}) async {
    if (_host.isDisposed) return;
    if (!_host.isRustEngineBacked) {
      throw const AgentError(
        message: 'Embedded Rust ACP engine (acpd_ffi) is unavailable.',
        fixHint:
            'Ensure acpd_ffi is bundled next to the executable and restart Polyglot.',
      );
    }
    _host.touchActivity();
    _host.ensureEntriesLoaded();
    if (forceReconnect && _rustSessionRegistered) {
      await _host.acpdEngine!.disconnectSession(_host.state.id);
    }
    if (_host.isDisposed || _rustSessionRegistered) return;
    final inFlight = _rustSessionInitFuture;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final completer = Completer<void>();
    _rustSessionInitFuture = completer.future;
    try {
      final engine = _host.acpdEngine!;
      await engine.ensureProviderProfile(
        _host.profile,
        executableOverride: _host.executableOverride,
      );
      final state = _host.state;
      final effectiveCwd = _host.resolveEffectiveCwd();
      final shouldHydrate =
          state.isColdRestored ||
          state.entries.isNotEmpty ||
          state.providerSessions.isNotEmpty ||
          state.plan.isNotEmpty;

      // Execute Host-direct `SessionStart` / `SessionHydrate` hooks (`ADR 0008`)
      // before creating or hydrating the session in stateless `acpd-core`.
      final pipeline = _host.hookPipeline;
      final cachedCaps = _host.agentRegistry?.capabilitiesFor(_host.profile.id);
      // Safe default: when capabilities have not yet been probed (`cachedCaps == null`),
      // assume `systemPrompt` is unverified and use the one-shot first-prompt fallback
      // so hook context is never silently dropped by `acpd-core`.
      final supportsSystemPrompt =
          cachedCaps != null &&
          cachedCaps.capabilities.sessionCapabilities.systemPrompt;
      var hookSubscriptions = const <Map<String, Object?>>[];
      if (pipeline != null) {
        final hookCtx = SessionLifecycleContext(
          sessionId: state.id,
          agentId: _host.profile.id,
          workspacePath: effectiveCwd,
          supportsSystemPrompt: supportsSystemPrompt,
        );
        final hookResult = shouldHydrate
            ? await pipeline.runSessionHydrate(hookCtx)
            : await pipeline.runSessionStart(hookCtx);
        if (_host.isDisposed) return;
        _hookEnvOverrides = hookResult.envOverrides;
        if (hookResult.systemPromptBlocks.isNotEmpty) {
          if (supportsSystemPrompt) {
            _hookSystemPromptBlocks = hookResult.systemPromptBlocks;
            _pendingFirstPromptHookPrefix = null;
          } else {
            _hookSystemPromptBlocks = const <String>[];
            final formatted = SessionHookPipeline.formatFirstPromptFallbackPrefix(
              hookResult.systemPromptBlocks,
            );
            _pendingFirstPromptHookPrefix = formatted.isEmpty
                ? null
                : formatted;
          }
        } else {
          _hookSystemPromptBlocks = const <String>[];
          _pendingFirstPromptHookPrefix = null;
        }
        final subs = pipeline.collectProtocolSubscriptions();
        if (subs.isNotEmpty) {
          hookSubscriptions = subs
              .map((s) => s.toJson())
              .toList(growable: false);
        }
      }

      final runtime = await collectRustRuntimeOverrides();
      if (_host.isDisposed) return;
      if (shouldHydrate) {
        final handoffSummary = state.entries.isNotEmpty
            ? state.buildHandoffContext()
            : null;
        await engine.hydrateSession(
          state,
          initialSeq: _rustSyncTracker.lastSeq,
          effectiveWorkspacePath: effectiveCwd,
          handoffSummary: handoffSummary,
          mcpServers: runtime.mcpServers,
          systemPrompt: runtime.systemPrompt,
          envOverrides: runtime.envOverrides,
          compactionPolicy: _host.resolvedCompactionPolicyJson(),
          hookSubscriptions: hookSubscriptions,
        );
      } else {
        await engine.createSession(
          sessionId: state.id,
          agentId: _host.profile.id,
          workspacePath: effectiveCwd,
          title: state.title,
          parentSessionId: state.parentSessionId,
          parentNodeId: _host.parentNodeId,
          notifyParentOnComplete: _host.notifyParentOnComplete,
          mcpServers: runtime.mcpServers,
          systemPrompt: runtime.systemPrompt,
          envOverrides: runtime.envOverrides,
          bypassPermissions: state.bypassPermissions,
          configOptions: state.configOptions,
          availableCommands: state.availableCommands,
          compactionPolicy: _host.resolvedCompactionPolicyJson(),
          hookSubscriptions: hookSubscriptions,
        );
      }
      if (_host.isDisposed) {
        if (_closeWaitExpired) {
          await _evictOrDeleteInEngine(engine, state.id);
        }
        return;
      }
      _rustSessionRegistered = true;
      if (!completer.isCompleted) completer.complete();
      if (_hookSubscriptionsDirty && !_host.isDisposed) {
        _hookSubscriptionsDirty = false;
        unawaited(syncHookSubscriptions());
      }
      if (!shouldHydrate && !_host.isDisposed) {
        await _host.applyPreferredDefaults();
      }
    } catch (error, stackTrace) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
      rethrow;
    } finally {
      if (!completer.isCompleted) completer.complete();
      if (identical(_rustSessionInitFuture, completer.future)) {
        _rustSessionInitFuture = null;
      }
    }
  }

  /// Collects loopback Desktop MCP server configs, appended system prompt
  /// blocks, and active proxy environment overrides for mainline Rust RPCs.
  Future<RustRuntimeOverrides> collectRustRuntimeOverrides() async {
    final mcpBundle = await _collectSessionMcpServers(
      const AgentCapabilities(
        mcpCapabilities: McpCapabilities(http: true),
        sessionCapabilities: SessionCapabilities(systemPrompt: true),
      ),
    );
    final envOverrides = <String, String>{..._hookEnvOverrides};
    final proxy = DesktopShellEnvironment.activeProxyOverrideUrl?.trim();
    if (proxy != null && proxy.isNotEmpty) {
      envOverrides['HTTP_PROXY'] = proxy;
      envOverrides['HTTPS_PROXY'] = proxy;
      envOverrides['ALL_PROXY'] = proxy;
      envOverrides['http_proxy'] = proxy;
      envOverrides['https_proxy'] = proxy;
      envOverrides['all_proxy'] = proxy;
    }
    return (
      mcpServers: mcpBundle.servers,
      systemPrompt: mcpBundle.systemPrompt,
      envOverrides: envOverrides,
    );
  }

  Future<({List<Map<String, Object?>> servers, Object? systemPrompt})>
  _collectSessionMcpServers(AgentCapabilities caps) async {
    final canAttachHttpMcp = AgentAdapterFactory.forProfile(
      _host.profile,
    ).supportsHttpMcp(caps);
    final sessionMcpServers = <Map<String, Object?>>[];
    final systemPromptBlocks = <Map<String, Object?>>[];

    final browserMcp = _host.browserMcpServer;
    final attachBrowser = _host.shouldAttachBrowserMcp?.call() ?? false;
    if (browserMcp != null && canAttachHttpMcp && attachBrowser) {
      try {
        await browserMcp.ensureStarted();
        final cfg = browserMcp.mcpServerConfig();
        if (cfg != null) sessionMcpServers.add(cfg);
      } catch (error) {
        debugPrint('PolyglotBrowserMcpServer setup skipped: $error');
      }
    }
    if (attachBrowser && _host.extraBrowserMcpConfigs != null) {
      try {
        final extra = await _host.extraBrowserMcpConfigs!();
        if (extra.isNotEmpty) {
          sessionMcpServers.addAll(extra);
        }
      } catch (error) {
        debugPrint('Third-party Browser MCP setup skipped: $error');
      }
    }
    final cuMcp = _host.computerUseMcpServer;
    if (cuMcp != null &&
        canAttachHttpMcp &&
        (_host.shouldAttachComputerUseMcp?.call() ?? false)) {
      try {
        await cuMcp.ensureStarted();
        final cfg = cuMcp.mcpServerConfig();
        if (cfg != null) sessionMcpServers.add(cfg);
      } catch (error) {
        debugPrint('PolyglotComputerUseMcpServer setup skipped: $error');
      }
    }
    final appApiMcp = _host.localApiServer;
    final attachLocalApi =
        canAttachHttpMcp && (_host.shouldAttachLocalApiMcp?.call() ?? true);
    final attachPlan = caps.mcpCapabilities.http;
    if (appApiMcp != null && (attachLocalApi || attachPlan)) {
      try {
        await appApiMcp.ensureStarted();
        if (attachLocalApi) {
          final builtInServers = appApiMcp.mcpServersForSession(
            sessionId: _host.state.id,
            includePlan: attachPlan,
          );
          if (builtInServers.isNotEmpty) {
            sessionMcpServers.addAll(builtInServers);
            if (caps.sessionCapabilities.systemPrompt) {
              if (attachPlan &&
                  builtInServers.any(
                    (s) => s['name'] == kPolyglotPlanMcpServerName,
                  )) {
                systemPromptBlocks.add(const <String, Object?>{
                  'type': 'text',
                  'text': kPlanProtocolInstruction,
                });
              }
              if ((_host.shouldEnableAutonomousBranching?.call() ?? true) &&
                  builtInServers.any(
                    (s) => s['name'] == kPolyglotAppMcpServerName,
                  )) {
                systemPromptBlocks.add(<String, Object?>{
                  'type': 'text',
                  'text': _host.buildMainlineBranchSystemInstruction(),
                });
              }
            }
          }
        } else if (attachPlan) {
          final planCfg = appApiMcp.planServerConfig(sessionId: _host.state.id);
          if (planCfg != null) {
            sessionMcpServers.add(planCfg);
            if (caps.sessionCapabilities.systemPrompt) {
              systemPromptBlocks.add(const <String, Object?>{
                'type': 'text',
                'text': kPlanProtocolInstruction,
              });
            }
          }
        }
      } catch (error) {
        debugPrint('PolyglotLocalApiServer MCP setup skipped: $error');
      }
    }
    if (caps.sessionCapabilities.systemPrompt &&
        _hookSystemPromptBlocks.isNotEmpty) {
      for (final text in _hookSystemPromptBlocks) {
        systemPromptBlocks.add(<String, Object?>{'type': 'text', 'text': text});
      }
    }
    final Object? sessionSystemPrompt = systemPromptBlocks.isEmpty
        ? null
        : <String, Object?>{'mode': 'append', 'content': systemPromptBlocks};
    return (servers: sessionMcpServers, systemPrompt: sessionSystemPrompt);
  }

  /// Handles inbound Hub Protocol v1 event envelopes emitted by Rust `acpd-core`.
  void handleRustEngineEvent(Map<String, Object?> env) {
    if (_host.isDisposed) return;
    final type = env['type'] as String? ?? '';
    final rawPayload = env['payload'];
    final payload = rawPayload is Map
        ? rawPayload.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};

    final seqRaw = payload['seq'];

    switch (type) {
      case 'engine.lagged':
        if (_rustSessionRegistered && _host.acpdEngine != null) {
          final fromSeq = _rustSyncTracker.beginReconnectResync();
          unawaited(_resyncRustSession(fromSeq: fromSeq));
        }
      case 'session.snapshot':
        if (seqRaw is num) {
          _rustSyncTracker.applySnapshot(seqRaw.toInt());
        }
        final snapHeader = payload['header'];
        final incomingAgentId = snapHeader is Map
            ? (snapHeader['agentId'] as String?)?.trim()
            : null;
        if (incomingAgentId != null &&
            incomingAgentId.isNotEmpty &&
            incomingAgentId != _host.profile.id) {
          // Ignore stale in-flight snapshot emitted for a previous provider
          // before a provider switch completed (#7).
          return;
        }
        final res = HubSessionMapper.applySnapshot(
          _host.state,
          payload,
          profile: _host.profile,
        );
        applyRustApplyResult(res, isSnapshot: true);
      case 'session.delta':
        if (seqRaw is num) {
          final ingest = _rustSyncTracker.ingestDelta(seqRaw.toInt());
          switch (ingest.kind) {
            case DeltaIngestKind.ignoreDuplicate:
            case DeltaIngestKind.awaitingResync:
              return;
            case DeltaIngestKind.requestResync:
              unawaited(
                _resyncRustSession(
                  fromSeq: ingest.fromSeq ?? _rustSyncTracker.lastSeq,
                ),
              );
              return;
            case DeltaIngestKind.apply:
              break;
          }
        }
        final rawOps = payload['ops'];
        if (rawOps is! List) return;
        if (!_host.state.entriesLoaded) {
          _host.ensureEntriesLoaded();
        }
        final res = HubSessionMapper.applyDeltaOps(
          _host.state,
          rawOps,
          profile: _host.profile,
          now: _host.now(),
        );
        applyRustApplyResult(res);
        var turnSettled = false;
        String? contextResetReason;
        for (final rawOp in rawOps) {
          if (rawOp is! Map) continue;
          final opName = rawOp['op'] as String?;
          if (opName == 'status_update') {
            final st = rawOp['status'] as String?;
            if (st == 'idle' || st == 'error') {
              turnSettled = true;
            }
          } else if (opName == 'entry_append' || opName == 'entry_update') {
            final entry = rawOp['entry'];
            if (entry is Map) {
              final entryType = entry['type'] as String?;
              if (entryType == 'compaction' &&
                  entry['status'] == 'completed') {
                contextResetReason = 'compaction';
              } else if (entryType == 'provider_handoff') {
                contextResetReason = 'provider_handoff';
              }
            }
          } else if (opName == 'mainline_reset') {
            contextResetReason = 'mainline_reset';
          }
        }
        if (contextResetReason != null) {
          _host.hookPipeline?.notifySessionContextReset(
            sessionId: _host.state.id,
            reason: contextResetReason,
          );
        }
        if (turnSettled) {
          _host.onTurnSettledFromRust();
          final pipeline = _host.hookPipeline;
          if (pipeline != null) {
            final s = _host.state;
            unawaited(
              pipeline.runAfterTurn(
                AfterTurnHookContext(
                  sessionId: s.id,
                  agentId: _host.profile.id,
                  workspacePath: _host.resolveEffectiveCwd(),
                  status: s.status.name,
                  entryCount: s.entries.length,
                ),
              ),
            );
          }
        }
      case 'host.hook.invoke':
        unawaited(_handleHostHookInvoke(payload));
      case 'approval.requested':
        final res = HubSessionMapper.applyApprovalRequested(
          _host.state,
          payload,
        );
        applyRustApplyResult(res);
        final aid = payload['approvalId'] as String?;
        final state = _host.state;
        final perm = state.pendingPermission;
        if (perm != null) {
          if (_host.autoCancelPermissions) {
            if (aid != null && aid.isNotEmpty) {
              unawaited(
                _host.acpdEngine!.decideApproval(
                  approvalId: aid,
                  sessionId: state.id,
                  outcome: const <String, Object?>{
                    'kind': 'permission_cancelled',
                  },
                ),
              );
            }
          } else if (state.bypassPermissions ||
              SessionConfigCoordinator.shouldAutoApproveForMode(
                _host.preferredModeId,
                perm.request,
              )) {
            final allow = SessionConfigCoordinator.pickBypassAllowOption(
              perm.request.options,
            );
            if (allow != null && aid != null && aid.isNotEmpty) {
              unawaited(
                _host.acpdEngine!.decideApproval(
                  approvalId: aid,
                  sessionId: state.id,
                  outcome: <String, Object?>{
                    'kind': 'permission_selected',
                    'optionId': allow.optionId,
                  },
                ),
              );
            }
          } else {
            _host.onPermissionRequested?.call(perm.request);
          }
        } else if (state.pendingQuestion != null &&
            _host.autoCancelPermissions) {
          if (aid != null && aid.isNotEmpty) {
            unawaited(
              _host.acpdEngine!.decideApproval(
                approvalId: aid,
                sessionId: state.id,
                outcome: const <String, Object?>{'kind': 'elicitation_cancel'},
              ),
            );
          }
        }
      case 'approval.resolved':
        final res = HubSessionMapper.applyApprovalResolved(_host.state);
        applyRustApplyResult(res);
      case 'session.evicted':
        _markEvictedFromRust();
      case 'session.branch.disposed':
        final branchId = payload['branchId'] as String?;
        final acpSessionId = payload['acpSessionId'] as String?;
        final agentProfileId = payload['agentProfileId'] as String?;
        if (branchId != null && branchId.isNotEmpty) {
          final state = _host.state;
          var changed = false;
          final updatedHandles = state.branchHandles
              .map((h) {
                final matchesBranch = h.branchId == branchId;
                final matchesAgent =
                    agentProfileId == null ||
                    agentProfileId.isEmpty ||
                    h.agentProfileId == agentProfileId;
                final matchesAcp =
                    acpSessionId == null ||
                    acpSessionId.isEmpty ||
                    h.acpSessionId == acpSessionId;
                if (matchesBranch &&
                    matchesAgent &&
                    matchesAcp &&
                    h.status != BranchHandleStatus.disposed) {
                  changed = true;
                  return h.copyWith(status: BranchHandleStatus.disposed);
                }
                return h;
              })
              .toList(growable: false);
          if (changed) {
            _host.updateState(
              state.copyWith(
                branchHandles: List<BranchHandle>.unmodifiable(updatedHandles),
                updatedAt: _host.now(),
              ),
            );
          }
        }
    }
  }

  void _markEvictedFromRust() {
    _rustSessionRegistered = false;
    _observedTerminalToolCallIds.clear();
    _rustSyncTracker.applySnapshot(0);
    _host.setRawState(_host.state.copyWith(isColdRestored: true));
    _host.notifyStateChanged();
  }

  Future<void> _resyncRustSession({required int fromSeq}) async {
    final engine = _host.acpdEngine;
    if (_host.isDisposed || engine == null || !_rustSessionRegistered) return;
    try {
      final reply = await engine.subscribeSession(
        _host.state.id,
        fromSeq: fromSeq,
      );
      if (!_host.isDisposed && reply['detail'] == 'up_to_date') {
        _rustSyncTracker.markUpToDate();
      }
    } on HubRelayException catch (error) {
      if (!_host.isDisposed) {
        if (error.code == 'session_not_found') {
          _markEvictedFromRust();
        } else {
          _rustSyncTracker.markUpToDate();
        }
      }
    } catch (_) {
      if (!_host.isDisposed) {
        _rustSyncTracker.markUpToDate();
      }
    }
  }

  /// Applies a reduced [HubSessionApplyResult] onto session state, triggering
  /// compaction policy sync, activity events, live capability callbacks,
  /// persistence, and touched-file probes.
  void applyRustApplyResult(
    HubSessionApplyResult res, {
    bool isSnapshot = false,
  }) {
    if (_host.isDisposed) return;
    final prevState = _host.state;
    final prevAgentId = prevState.agentProfileId;
    final prevModelId =
        prevState.modelConfigOption?.currentValue ??
        prevState.models?.currentModelId;
    _host.updateState(res.state, persist: false);
    final nextState = _host.state;
    final nextAgentId = nextState.agentProfileId;
    final nextModelId =
        nextState.modelConfigOption?.currentValue ??
        nextState.models?.currentModelId;
    if (nextAgentId != prevAgentId) {
      _host.hookPipeline?.notifySessionContextReset(
        sessionId: nextState.id,
        reason: 'provider_handoff',
      );
    }
    if (_host.remoteDelegate == null &&
        nextModelId != null &&
        nextModelId.isNotEmpty &&
        (nextModelId != prevModelId || nextAgentId != prevAgentId)) {
      unawaited(
        _host.syncActiveCompactionPolicy(modelIdOverride: nextModelId),
      );
    }
    if (res.activityTransition != null) {
      _host.eventBus.publish(
        AgentStateEvent(
          sessionId: nextState.id,
          agentId: _host.profile.id,
          state: res.activityTransition!,
          timestamp: _host.now(),
          detail: res.errorDetail,
        ),
      );
    }
    final effectiveAgentId = res.agentId ?? nextState.agentProfileId;
    if ((res.configOptionsUpdated || res.commandsUpdated) &&
        effectiveAgentId == _host.profile.id) {
      _host.onLiveCapabilities?.call(
        agentId: effectiveAgentId,
        configOptions: res.configOptionsUpdated
            ? nextState.configOptions
            : null,
        commands: res.commandsUpdated ? nextState.availableCommands : null,
      );
    }
    if (res.shouldPersistNow) {
      _host.persistNow();
    } else if (res.shouldSchedulePersist) {
      _host.schedulePersist();
    }
    if (res.touchedFilesMayHaveChanged) {
      unawaited(_host.refreshTouchedFileStatuses());
    }
    _dispatchObservedTerminalToolCalls(
      prevState,
      nextState,
      isSnapshot: isSnapshot,
    );
  }

  /// Pushes updated opt-in protocol `hookSubscriptions` to an already-registered
  /// Rust `acpd-core` session so live Settings/hooks.json changes take effect
  /// immediately without restarting sessions (`ADR 0008 M3`).
  Future<void> syncHookSubscriptions() async {
    final engine = _host.acpdEngine;
    final pipeline = _host.hookPipeline;
    if (_host.isDisposed || engine == null || pipeline == null) {
      return;
    }
    if (!_rustSessionRegistered) {
      _hookSubscriptionsDirty = true;
      return;
    }
    _hookSubscriptionsDirty = false;
    final subs = pipeline
        .collectProtocolSubscriptions()
        .map((s) => s.toJson())
        .toList(growable: false);
    try {
      await engine.updateSession(
        sessionId: _host.state.id,
        hookSubscriptions: subs,
      );
    } catch (error) {
      debugPrint(
        'SessionRustRuntimeBridge.syncHookSubscriptions failed: $error',
      );
    }
  }

  void _dispatchObservedTerminalToolCalls(
    SessionSnapshot prevState,
    SessionSnapshot nextState, {
    required bool isSnapshot,
  }) {
    final pipeline = _host.hookPipeline;
    if (pipeline == null) return;
    if (identical(prevState.entries, nextState.entries) && !isSnapshot) return;

    // On full `session.snapshot` (initial load, reconnect, or eviction resync),
    // seed all terminal tool call IDs without replaying historical observers.
    if (isSnapshot) {
      for (final entry in nextState.entries) {
        if (entry is ToolCallEntry &&
            (entry.status == ToolCallStatus.completed ||
                entry.status == ToolCallStatus.failed)) {
          _observedTerminalToolCallIds.add(entry.toolCallId);
        }
      }
      return;
    }

    if (pipeline.runners.isEmpty) return;

    // Seed already-terminal entries from prevState if not seen yet.
    if (_observedTerminalToolCallIds.isEmpty && prevState.entries.isNotEmpty) {
      for (final entry in prevState.entries) {
        if (entry is ToolCallEntry &&
            (entry.status == ToolCallStatus.completed ||
                entry.status == ToolCallStatus.failed)) {
          _observedTerminalToolCallIds.add(entry.toolCallId);
        }
      }
    }

    for (final entry in nextState.entries) {
      if (entry is! ToolCallEntry) continue;
      if (entry.status != ToolCallStatus.completed &&
          entry.status != ToolCallStatus.failed) {
        continue;
      }
      if (!_observedTerminalToolCallIds.add(entry.toolCallId)) continue;
      final branchScope =
          (entry.branchId != null && entry.branchId!.isNotEmpty)
          ? HookBranchScope.sideBranch
          : HookBranchScope.mainline;
      unawaited(
        pipeline.runToolCallObserved(
          ToolCallObservedHookContext(
            sessionId: nextState.id,
            agentId: entry.agentId ?? _host.profile.id,
            workspacePath: nextState.workspacePath,
            toolCallId: entry.toolCallId,
            title: entry.title,
            status: entry.status.wireValue,
            kind: entry.kind,
            branchScope: branchScope,
          ),
        ),
      );
    }
  }

  Future<void> _handleHostHookInvoke(Map<String, Object?> payload) async {
    final engine = _host.acpdEngine;
    if (engine == null || _host.isDisposed) return;
    final invoke = HostHookInvokePayload.tryFromJson(payload);
    if (invoke == null) return;

    final pipeline = _host.hookPipeline;
    HostHookResultPayload result;
    if (pipeline == null) {
      result = _fallbackHookFailureResult(
        invoke,
        error: 'No host hook pipeline configured.',
      );
    } else {
      try {
        result = await pipeline.evaluateProtocolHook(invoke);
      } catch (error) {
        debugPrint(
          'SessionRustRuntimeBridge host.hook.invoke failed: $error',
        );
        result = _fallbackHookFailureResult(invoke, error: error.toString());
      }
    }

    if (_host.isDisposed) return;
    try {
      await engine.respondHostHook(resultPayload: result.toJson());
    } catch (error) {
      debugPrint('Failed to send host.hook.result: $error');
    }
  }

  HostHookResultPayload _fallbackHookFailureResult(
    HostHookInvokePayload invoke, {
    required String error,
  }) {
    if (invoke.failurePolicy == HookFailurePolicy.failClosed) {
      return HostHookResultPayload(
        invocationId: invoke.invocationId,
        sessionId: invoke.sessionId,
        action: invoke.event == ProtocolHookEvent.onPermissionRequest
            ? HookAction.deny
            : HookAction.reject,
        reason: error,
        error: error,
      );
    }
    return HostHookResultPayload(
      invocationId: invoke.invocationId,
      sessionId: invoke.sessionId,
      action: invoke.event == ProtocolHookEvent.onPermissionRequest
          ? HookAction.ask
          : HookAction.continueAction,
      error: error,
    );
  }

  /// Unregisters listener and awaits bounded Rust session eviction or deletion
  /// on close (single-flight memoized by `SessionController.close`).
  Future<void> close({bool deleteInEngine = false}) async {
    _deleteOnClose = deleteInEngine;
    _observedTerminalToolCallIds.clear();
    final engine = _host.acpdEngine;
    if (engine == null) return;
    engine.unregisterSessionListener(_host.state.id);
    final inFlight = _rustSessionInitFuture;
    final hadSession = _rustSessionRegistered || inFlight != null;
    _rustSessionRegistered = false;
    final budget = AcpdSessionBridgePort.defaultTeardownRpcTimeout;
    final elapsed = Stopwatch()..start();
    if (inFlight != null) {
      try {
        await inFlight.timeout(budget);
      } on TimeoutException {
        _closeWaitExpired = true;
        return;
      } catch (_) {
        // Init failed; proceed to best-effort engine cleanup if deleting.
      }
    }
    if (!hadSession && !deleteInEngine) return;
    final remaining = budget - elapsed.elapsed;
    if (remaining <= Duration.zero) {
      _closeWaitExpired = true;
      return;
    }
    await _evictOrDeleteInEngine(engine, _host.state.id, timeout: remaining);
  }

  Future<void> _evictOrDeleteInEngine(
    AcpdSessionBridgePort engine,
    String sessionId, {
    Duration? timeout,
  }) => _deleteOnClose
      ? engine.deleteSession(sessionId, timeout: timeout)
      : engine.disconnectSession(sessionId, evict: true, timeout: timeout);
}
