import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../agents/agent_adapter.dart';
import '../hub_session_mapper.dart';
import '../transcript_models.dart';
import 'session_runtime_host.dart';

/// Coordinates session configuration options (`model`, `thought_level`,
/// `speed`, `mode`, `collaboration_mode`), bypass/auto-approve rules, and
/// per-model compaction policy synchronization with Rust `acpd-core`.
///
/// Origin: ADR 0009 v2 / ADR 0010 (Phase 2b) — extracted from `SessionController`.
final class SessionConfigCoordinator {
  SessionConfigCoordinator(
    this._host, {
    this.preferredModelId,
    this.preferredThoughtLevel,
    this.preferredModeId,
  });

  final SessionRuntimeHost _host;

  /// User-preferred model ID tracked across provider switches and reconnects.
  String? preferredModelId;

  /// User-preferred thought/reasoning effort level.
  String? preferredThoughtLevel;

  /// User-preferred execution mode ID (including `bypass-permissions`).
  String? preferredModeId;

  /// Projects cached capability options onto a newly constructed session
  /// snapshot, honoring preferred model, thought level, and mode choices.
  static List<ConfigOption> projectInitialConfigOptions(
    AgentCapabilityProfile? cachedCapabilities, {
    String? preferredModelId,
    String? preferredThoughtLevel,
    String? preferredModeId,
  }) {
    if (cachedCapabilities == null ||
        cachedCapabilities.configOptions.isEmpty) {
      return const <ConfigOption>[];
    }
    var opts = cachedCapabilities.configOptionsForModel(preferredModelId);
    final hasThoughtPref =
        preferredThoughtLevel != null && preferredThoughtLevel.isNotEmpty;
    final hasModePref =
        preferredModeId != null &&
        preferredModeId.isNotEmpty &&
        preferredModeId != SessionSnapshot.bypassPermissionsModeId;
    if (!hasThoughtPref && !hasModePref) {
      return opts;
    }
    final thoughtOpt = AgentAdapter.findOptionForSlot(
      opts,
      AgentConfigSlot.thoughtLevel,
    );
    final modeOpt = AgentAdapter.findOptionForSlot(opts, AgentConfigSlot.mode);
    opts = opts
        .map((opt) {
          if (hasThoughtPref &&
              thoughtOpt != null &&
              opt.id == thoughtOpt.id &&
              opt.options.any((c) => c.value == preferredThoughtLevel)) {
            return opt.copyWith(currentValue: preferredThoughtLevel);
          }
          if (hasModePref &&
              modeOpt != null &&
              opt.id == modeOpt.id &&
              opt.options.any((c) => c.value == preferredModeId)) {
            return opt.copyWith(currentValue: preferredModeId);
          }
          return opt;
        })
        .toList(growable: false);
    return List<ConfigOption>.unmodifiable(opts);
  }

  /// Picks the highest-precedence allow option when auto-approving a permission
  /// request under bypass or accept-edits mode.
  static PermissionOption? pickBypassAllowOption(
    List<PermissionOption> options,
  ) {
    for (final opt in options) {
      if (opt.kind == 'allow_always') return opt;
    }
    for (final opt in options) {
      if (opt.kind == 'allow_once') return opt;
    }
    for (final opt in options) {
      final id = opt.optionId.toLowerCase();
      final name = opt.name.toLowerCase();
      if ((id.contains('allow') ||
              id.contains('approve') ||
              name.contains('allow') ||
              name.contains('approve')) &&
          !id.contains('reject') &&
          !id.contains('deny')) {
        return opt;
      }
    }
    return null;
  }

  /// Returns `true` when [modeId] permits automatic approval of [request]
  /// (edit tool calls under canonical `acceptEdits`-tier modes such as
  /// `accept-edits`, `auto-edit`, `workspace-write`, and `workspace-access`,
  /// failing closed on unknown/custom mode IDs).
  static bool shouldAutoApproveForMode(
    String? modeId,
    PermissionRequest request,
  ) {
    if (!isCanonicalEditAutoApproveModeId(modeId)) return false;
    final kind = (request.toolCall['kind'] as String?)?.toLowerCase() ?? '';
    return kind == 'edit';
  }

  /// Resolves the per-model compaction policy JSON for the currently active
  /// provider and model (`ADR 0004`, `ADR 0009 v2`).
  Map<String, Object?>? resolvedCompactionPolicyJson({
    String? modelIdOverride,
    bool allowFallbackToState = true,
  }) {
    final settings = _host.agentRegistry?.settingsService.settings;
    if (settings == null) return null;
    final state = _host.state;
    final activeModelId =
        modelIdOverride ??
        (allowFallbackToState
            ? (state.modelConfigOption?.currentValue ??
                  state.models?.currentModelId)
            : null) ??
        preferredModelId;
    return settings.toCompactionPolicyJson(
      agentId: _host.profile.id,
      modelId: activeModelId,
    );
  }

  /// Syncs the active model's compaction policy into Rust `acpd-core` (the sole
  /// authority for `SessionUsage.effectiveCompactLimit`, `ADR 0009 v2`).
  ///
  /// By default (`allowColdHydrate: false`), only pushes to sessions already
  /// registered in `acpd-core` so browsing or editing settings never eagerly
  /// hydrates cold historical sessions or defeats `tailOnly: true` lazy loading.
  Future<void> syncActiveCompactionPolicy({
    String? modelIdOverride,
    bool allowColdHydrate = false,
  }) async {
    if (_host.isDisposed ||
        _host.remoteDelegate != null ||
        !_host.isRustEngineBacked) {
      return;
    }
    final policyJson = resolvedCompactionPolicyJson(
      modelIdOverride: modelIdOverride,
    );
    if (policyJson == null) return;
    if (!_host.isRustSessionRegistered) {
      if (!allowColdHydrate) return;
      final usage = _host.state.usage;
      if (usage.contextSize > 0 || usage.contextUsed > 0) {
        try {
          await _host.ensureRustEngineHydrated();
        } catch (error) {
          debugPrint(
            'SessionController(Rust).syncActiveCompactionPolicy hydrate failed: $error',
          );
          return;
        }
        // `ensureRustEngineHydrated()` already hydrated with the latest policy
        // unless a specific `modelIdOverride` was requested.
        if (modelIdOverride == null) return;
      } else {
        return;
      }
    }
    await syncCompactionPolicy(policyJson);
  }

  /// Pushes updated dual-track compaction policy into live Rust `acpd-core` (`ADR 0004`).
  Future<void> syncCompactionPolicy(Map<String, Object?> policyJson) async {
    if (_host.isDisposed ||
        !_host.isRustEngineBacked ||
        !_host.isRustSessionRegistered) {
      return;
    }
    try {
      await _host.acpdEngine!.updateSession(
        sessionId: _host.state.id,
        compactionPolicy: policyJson,
      );
    } catch (error) {
      debugPrint('SessionController(Rust).syncCompactionPolicy failed: $error');
    }
  }

  /// Updates an ACP session configuration option (`model`, `thought_level`,
  /// `speed`, `mode`, `collaboration_mode`).
  Future<bool> setConfigOption(
    String configId,
    String value, {
    AgentCapabilityProfile? cachedCapabilities,
  }) async {
    final remote = _host.remoteDelegate;
    if (remote != null) {
      return remote.onSetConfigOption(configId: configId, value: value);
    }
    if (_host.isDisposed) return false;
    final isModel =
        configId == _host.state.modelConfigOption?.id || configId == 'model';
    _applyLocalConfigChoice(
      configId,
      value,
      cachedCapabilities: cachedCapabilities,
    );
    if (_host.isRustEngineBacked && _host.isRustSessionRegistered) {
      try {
        await _host.acpdEngine!.setConfigOption(
          sessionId: _host.state.id,
          configId: configId,
          value: value,
        );
        if (isModel) {
          await syncActiveCompactionPolicy(modelIdOverride: value);
        }
        return true;
      } catch (error) {
        debugPrint(
          'SessionController(Rust).setConfigOption($configId=$value) failed: $error',
        );
        return false;
      }
    }
    if (isModel) {
      unawaited(syncActiveCompactionPolicy(modelIdOverride: value));
    }
    return true;
  }

  void _applyLocalConfigChoice(
    String configId,
    String value, {
    AgentCapabilityProfile? cachedCapabilities,
  }) {
    final state = _host.state;
    final isModel = configId == state.modelConfigOption?.id;
    var updated = state.configOptions
        .map(
          (opt) => opt.id == configId ? opt.copyWith(currentValue: value) : opt,
        )
        .toList(growable: false);
    if (isModel) {
      preferredModelId = value;
      if (cachedCapabilities != null &&
          cachedCapabilities.hasThoughtLevelMetadataForModel(value)) {
        final boundThought = cachedCapabilities.thoughtLevelForModel(value);
        final existingThought = state.thoughtLevelConfigOption;
        final next = <ConfigOption>[];
        var replaced = false;
        for (final opt in updated) {
          if (existingThought != null && opt.id == existingThought.id) {
            if (boundThought != null) {
              final nextLevel =
                  (preferredThoughtLevel != null &&
                      boundThought.options.any(
                        (c) => c.value == preferredThoughtLevel,
                      ))
                  ? preferredThoughtLevel!
                  : boundThought.currentValue;
              next.add(boundThought.copyWith(currentValue: nextLevel));
              preferredThoughtLevel = nextLevel;
              replaced = true;
            } else {
              preferredThoughtLevel = null;
            }
          } else {
            next.add(opt);
          }
        }
        if (!replaced && boundThought != null) {
          final nextLevel =
              (preferredThoughtLevel != null &&
                  boundThought.options.any(
                    (c) => c.value == preferredThoughtLevel,
                  ))
              ? preferredThoughtLevel!
              : boundThought.currentValue;
          final modelIdx = next.indexWhere((o) => o.id == configId);
          final toInsert = boundThought.copyWith(currentValue: nextLevel);
          if (modelIdx >= 0) {
            next.insert(modelIdx + 1, toInsert);
          } else {
            next.add(toInsert);
          }
          preferredThoughtLevel = nextLevel;
        }
        updated = List<ConfigOption>.unmodifiable(next);
      }
    }
    if (configId == state.thoughtLevelConfigOption?.id) {
      preferredThoughtLevel = value;
    }
    if (configId == state.modeConfigOption?.id && !state.bypassPermissions) {
      preferredModeId = value;
    }
    var nextState = state.copyWith(configOptions: updated);
    if (isModel) {
      nextState = HubSessionMapper.updatePendingHandoffModel(
        nextState,
        modelLabel: nextState.currentModelLabel,
      );
      if (_host.isRustEngineBacked &&
          _host.isRustSessionRegistered &&
          nextState.entries.isNotEmpty &&
          nextState.entries.last is ProviderHandoffEntry &&
          !identical(nextState.entries, state.entries)) {
        unawaited(
          _host.acpdEngine!.appendHostEntry(
            sessionId: state.id,
            entry: nextState.entries.last,
            upsert: true,
          ),
        );
      }
    }
    _host.updateState(nextState);
    _host.onMetadataChanged?.call();
  }

  /// Switches the active model. When a turn is busy, `acpd-core` stages the
  /// update cleanly for subsequent queued/steered prompts and defers the live
  /// ACP RPC to the next turn boundary (ADR-0002).
  Future<void> selectModel(
    String modelId, {
    AgentCapabilityProfile? cachedCapabilities,
  }) async {
    final remote = _host.remoteDelegate;
    if (remote != null) {
      await remote.onSetConfigOption(
        configId: _host.state.modelConfigOption?.id ?? 'model',
        value: modelId,
        modelId: modelId,
      );
      return;
    }
    preferredModelId = modelId;
    final prevThought = preferredThoughtLevel;
    final state = _host.state;
    final modelOption = state.modelConfigOption;
    if (modelOption == null && state.models != null) {
      _host.updateState(
        state.copyWith(models: state.models!.copyWith(currentModelId: modelId)),
      );
    }
    await setConfigOption(
      modelOption?.id ?? 'model',
      modelId,
      cachedCapabilities: cachedCapabilities,
    );
    final boundThoughtOpt = _host.state.thoughtLevelConfigOption;
    final nextThought = preferredThoughtLevel;
    if (boundThoughtOpt != null &&
        nextThought != null &&
        nextThought != prevThought) {
      await setConfigOption(boundThoughtOpt.id, nextThought);
    }
  }

  /// Switches the active model's thinking effort (`low`, `medium`, `high`, ...).
  Future<void> selectThoughtLevel(String level) async {
    final remote = _host.remoteDelegate;
    if (remote != null) {
      await remote.onSetConfigOption(
        configId: _host.state.thoughtLevelConfigOption?.id ?? 'thought_level',
        value: level,
      );
      return;
    }
    preferredThoughtLevel = level;
    final thoughtOption = _host.state.thoughtLevelConfigOption;
    if (thoughtOption == null || _host.isDisposed) return;
    if (!thoughtOption.options.any((choice) => choice.value == level)) return;
    await setConfigOption(thoughtOption.id, level);
  }

  /// Toggles fast / priority speed mode when advertised (e.g. Codex `fast-mode`).
  Future<void> setFastMode(bool enabled) async {
    final speedOpt = _host.state.speedConfigOption;
    if (speedOpt == null || _host.isDisposed) return;
    String? match;
    for (final choice in speedOpt.options) {
      final v = choice.value.toLowerCase().trim();
      final isOnVal = v == 'on' || v == 'true' || v == 'fast' || v == 'enabled';
      if (isOnVal == enabled) {
        match = choice.value;
        break;
      }
    }
    if (match != null) {
      await setConfigOption(speedOpt.id, match);
    }
  }

  /// Toggles Codex's separate `collaboration_mode` (`Default` vs `Plan`).
  Future<void> setCollaborationPlanMode(bool enabled) async {
    final collabOpt = _host.state.collaborationModeConfigOption;
    if (collabOpt == null || _host.isDisposed) return;
    String? match;
    for (final choice in collabOpt.options) {
      final isPlan = choice.value.toLowerCase().contains('plan');
      if (isPlan == enabled) {
        match = choice.value;
        break;
      }
    }
    if (match != null) {
      await setConfigOption(collabOpt.id, match);
    }
  }

  /// Switches the active execution mode (`default`, `accept-edits`, `auto`,
  /// `bypass-permissions`, `plan`, `read-only`, `auto-review`, `full-access`, ...).
  Future<void> selectMode(String modeId) async {
    final remote = _host.remoteDelegate;
    if (remote != null) {
      await remote.onSetConfigOption(
        configId: _host.state.modeConfigOption?.id ?? 'mode',
        value: modeId,
        modeId: modeId,
      );
      return;
    }
    preferredModeId = modeId;

    if (modeId == SessionSnapshot.bypassPermissionsModeId) {
      if (!_host.state.bypassPermissions) {
        _host.updateState(_host.state.copyWith(bypassPermissions: true));
        _host.onMetadataChanged?.call();
      }
      final pending = _host.state.pendingPermission;
      if (pending != null) {
        final allow = pickBypassAllowOption(pending.request.options);
        if (allow != null) {
          _host.respondToPermission(PermissionSelected(allow.optionId));
        }
      }
      if (_host.isRustEngineBacked && _host.isRustSessionRegistered) {
        await _host.acpdEngine!.setConfigOption(
          sessionId: _host.state.id,
          configId: 'mode',
          value: SessionSnapshot.bypassPermissionsModeId,
        );
      }
      return;
    }

    if (_host.state.bypassPermissions) {
      _host.updateState(_host.state.copyWith(bypassPermissions: false));
      _host.onMetadataChanged?.call();
    }

    final pending = _host.state.pendingPermission;
    if (pending != null && shouldAutoApproveForMode(modeId, pending.request)) {
      final allow = pickBypassAllowOption(pending.request.options);
      if (allow != null) {
        _host.respondToPermission(PermissionSelected(allow.optionId));
      }
    }

    await setConfigOption(_host.state.modeConfigOption?.id ?? 'mode', modeId);
  }

  /// Applies the user's preferred model, thought level, and mode onto a freshly
  /// created Rust session once live capabilities are available.
  Future<void> applyPreferredDefaults() async {
    final prefModel = preferredModelId;
    if (prefModel != null && prefModel.isNotEmpty) {
      final modelOpt = _host.state.modelConfigOption;
      if (modelOpt != null &&
          modelOpt.currentValue != prefModel &&
          modelOpt.options.any((o) => o.value == prefModel)) {
        await selectModel(prefModel);
      }
    }
    final prefThought = preferredThoughtLevel;
    if (prefThought != null && prefThought.isNotEmpty) {
      final thoughtOpt = _host.state.thoughtLevelConfigOption;
      final resolvedThought = AgentAdapter.resolvePreferredThoughtLevel(
        thoughtOpt,
        prefThought,
      );
      if (thoughtOpt != null &&
          resolvedThought != null &&
          thoughtOpt.currentValue != resolvedThought) {
        await selectThoughtLevel(resolvedThought);
      }
    }
    final prefMode = preferredModeId;
    if (prefMode == SessionSnapshot.bypassPermissionsModeId) {
      await selectMode(SessionSnapshot.bypassPermissionsModeId);
    } else if (prefMode != null && prefMode.isNotEmpty) {
      final modeOpt = _host.state.modeConfigOption;
      final resolvedMode = AgentAdapter.resolvePreferredModeId(
        modeOpt,
        prefMode,
      );
      if (modeOpt != null &&
          resolvedMode != null &&
          modeOpt.currentValue != resolvedMode) {
        await selectMode(resolvedMode);
      }
    }
  }
}
