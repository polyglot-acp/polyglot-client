import 'dart:io';

import '../hub/hub_protocol_types.dart';
import 'mcp_types.dart';

/// Shared pure-Dart `polyglot_set_reasoning_effort` resolution, safe
/// lower-bound enforcement, and execution helper (`PLG-73` / `PLG-77`).
///
/// Origin: Consolidated from Mobile `PdaMcpReasoningEffort` so Desktop and
/// Mobile share identical canonical tier mapping (`low`, `medium`, `high`,
/// `xhigh`), exact choice matching, and zero/off reasoning rejection.
final class McpReasoningEffortResolver {
  const McpReasoningEffortResolver._();

  static const Set<String> _disablingExactValues = <String>{
    'none',
    'off',
    'disabled',
    'disable',
    'zero',
    'false',
    'no',
    '0',
    '0k',
    'nothink',
    'no_think',
    'nothinking',
    'no_thinking',
    'thinking_off',
    'reasoning_off',
  };

  static const Set<String> _disablingExactLabels = <String>{
    'none',
    'off',
    'disabled',
    '0',
  };

  static final RegExp _zeroUnitToken = RegExp(
    r'^0+(?:\.0+)?\s*(?:k|tokens?)?$',
  );
  static final RegExp _disablingValueSuffix = RegExp(
    r'(?:^|_)(?:0+(?:\.0+)?(?:k|tokens?)?|off|none|disabled)$',
  );
  static final RegExp _parenthesizedDisablingLabel = RegExp(
    r'\(\s*(?:0+(?:\.0+)?\s*(?:k|tokens?)?|off|none|disabled)\s*\)$',
  );

  static const Map<String, List<String>> _canonicalTierAliases =
      <String, List<String>>{
        'low': <String>['low', 'minimal', 'min'],
        'medium': <String>['medium', 'med', 'balanced'],
        'high': <String>['high'],
        'xhigh': <String>[
          'xhigh',
          'x_high',
          'extra_high',
          'extrahigh',
          'very_high',
          'max',
          'maximum',
        ],
      };

  /// Finds the primary reasoning / thought-level [HubRemoteConfigOption],
  /// preferring explicit reasoning categories before matching option IDs.
  static HubRemoteConfigOption? findReasoningEffortOption(
    List<HubRemoteConfigOption> options,
  ) {
    for (final opt in options) {
      final cat = opt.category?.trim().toLowerCase() ?? '';
      if (cat == 'thought_level' || cat == 'reasoning_effort') return opt;
    }
    for (final opt in options) {
      final cat = opt.category?.trim().toLowerCase() ?? '';
      if (cat == 'model' || cat == 'mode') continue;
      final id = opt.id.trim().toLowerCase();
      if (id.contains('thought') ||
          id.contains('think') ||
          id.contains('reason') ||
          id.contains('effort')) {
        return opt;
      }
    }
    return null;
  }

  /// Returns `true` when [rawValue] (or display [label]) represents a
  /// disabling / zero-reasoning value rejected by the safe lower bound.
  static bool isDisablingReasoningEffort(String rawValue, {String? label}) {
    final normVal = _normalizeToken(rawValue);
    if (normVal.isNotEmpty) {
      if (_disablingExactValues.contains(normVal) ||
          num.tryParse(normVal) == 0 ||
          _zeroUnitToken.hasMatch(normVal) ||
          _disablingValueSuffix.hasMatch(normVal) ||
          normVal.startsWith('no_think') ||
          normVal.startsWith('disable_') ||
          normVal.startsWith('zero_')) {
        return true;
      }
    }
    if (label != null) {
      final normLabel = label.trim().toLowerCase();
      if (_disablingExactLabels.contains(normLabel) ||
          _zeroUnitToken.hasMatch(normLabel) ||
          _parenthesizedDisablingLabel.hasMatch(normLabel)) {
        return true;
      }
    }
    return false;
  }

  /// Matches [requestedEffort] against [allowedChoices] by exact value/name
  /// first, then canonical tier aliases (`low`, `medium`, `high`, `xhigh`),
  /// then positive numeric token budgets.
  static HubRemoteConfigChoice? matchChoice(
    List<HubRemoteConfigChoice> allowedChoices,
    String requestedEffort,
  ) {
    final exact = _findExactChoice(allowedChoices, requestedEffort);
    if (exact != null) return exact;
    return _matchCanonicalChoice(allowedChoices, requestedEffort);
  }

  /// Executes `polyglot_set_reasoning_effort` against [delegate] for local
  /// [sessionId]. When [rawEffort] is `null`, operates in read-only query mode.
  static Future<McpToolResult> execute({
    required McpHostDelegate delegate,
    required String nodeId,
    required String sessionId,
    required Object? rawEffort,
  }) async {
    String? requestedEffort;
    if (rawEffort != null) {
      if ((rawEffort is num && rawEffort == 0) || rawEffort == false) {
        requestedEffort = rawEffort.toString();
      } else if (rawEffort is! String || rawEffort.trim().isEmpty) {
        return McpToolResult.codedError(
          HttpStatus.badRequest,
          'invalid_request',
          'Argument "effort" must be a non-empty string when provided.',
        );
      } else {
        requestedEffort = rawEffort.trim();
      }
    }

    final option = findReasoningEffortOption(
      delegate.sessionConfigOptionsFor(sessionId),
    );
    if (option == null) {
      return _effortError(
        statusCode: HttpStatus.unprocessableEntity,
        reason: 'unsupported',
        nodeId: nodeId,
        sessionId: sessionId,
        error:
            'Session "$sessionId" does not expose a reasoning effort config option.',
      );
    }

    final allowedChoices = option.options
        .where((c) => !isDisablingReasoningEffort(c.value, label: c.name))
        .toList(growable: false);
    final available = allowedChoices.map((c) => c.value).toList(growable: false);

    if (requestedEffort == null) {
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'nodeId': nodeId,
        'sessionId': sessionId,
        'optionId': option.id,
        'current': option.currentValue,
        'available': available,
      });
    }

    final exactAny = _findExactChoice(option.options, requestedEffort);
    if (isDisablingReasoningEffort(requestedEffort) ||
        (exactAny != null &&
            isDisablingReasoningEffort(exactAny.value, label: exactAny.name))) {
      return _effortError(
        statusCode: HttpStatus.badRequest,
        reason: 'lower_bound_rejected',
        nodeId: nodeId,
        sessionId: sessionId,
        optionId: option.id,
        current: option.currentValue,
        available: available,
        error:
            'Disabling reasoning effort ("${exactAny?.value ?? requestedEffort}") '
            'is not allowed. Choose "low" (or the lowest non-off tier) or above.',
      );
    }

    if (allowedChoices.isEmpty) {
      return _effortError(
        statusCode: HttpStatus.unprocessableEntity,
        reason: 'unsupported',
        nodeId: nodeId,
        sessionId: sessionId,
        optionId: option.id,
        error:
            'Session "$sessionId" exposes no non-off reasoning effort values.',
      );
    }

    final matched = matchChoice(allowedChoices, requestedEffort);
    if (matched == null) {
      return _effortError(
        statusCode: HttpStatus.badRequest,
        reason: 'invalid_effort',
        nodeId: nodeId,
        sessionId: sessionId,
        optionId: option.id,
        current: option.currentValue,
        available: available,
        error:
            'Unsupported reasoning effort "$requestedEffort" for option '
            '"${option.id}". Available values: ${available.join(', ')}.',
      );
    }

    final previous = option.currentValue;
    final targetValue = matched.value;
    try {
      await delegate.setSessionConfigOption(
        sessionId: sessionId,
        configId: option.id,
        value: targetValue,
      );
    } catch (err) {
      return McpToolResult.codedError(
        HttpStatus.badGateway,
        'config_update_failed',
        'Failed updating reasoning effort on "$sessionId": $err',
      );
    }

    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': nodeId,
      'sessionId': sessionId,
      'optionId': option.id,
      'previous': previous,
      'current': targetValue,
      'changed': targetValue != previous,
      'available': available,
    });
  }

  static String _normalizeToken(String raw) =>
      raw.trim().toLowerCase().replaceAll(RegExp(r'[\s\-]+'), '_');

  static HubRemoteConfigChoice? _findExactChoice(
    List<HubRemoteConfigChoice> choices,
    String requestedEffort,
  ) {
    for (final c in choices) {
      if (c.value == requestedEffort) return c;
    }
    final lower = requestedEffort.toLowerCase();
    for (final c in choices) {
      if (c.value.trim().toLowerCase() == lower) return c;
    }
    for (final c in choices) {
      if (c.name.trim().toLowerCase() == lower) return c;
    }
    return null;
  }

  static HubRemoteConfigChoice? _matchCanonicalChoice(
    List<HubRemoteConfigChoice> allowedChoices,
    String rawEffort,
  ) {
    final canonicalTier = _normalizeToken(rawEffort);
    final aliases = _canonicalTierAliases[canonicalTier];
    if (aliases == null || allowedChoices.isEmpty) return null;

    for (final alias in aliases) {
      for (final c in allowedChoices) {
        if (_normalizeToken(c.value) == alias) return c;
      }
    }
    for (final alias in aliases) {
      for (final c in allowedChoices) {
        if (_normalizeToken(c.name) == alias) return c;
      }
    }

    final numeric = <({HubRemoteConfigChoice choice, num budget})>[];
    for (final c in allowedChoices) {
      final budget = num.tryParse(c.value.trim());
      if (budget != null && budget > 0) {
        numeric.add((choice: c, budget: budget));
      }
    }
    if (numeric.isEmpty) return null;
    numeric.sort((a, b) => a.budget.compareTo(b.budget));
    final len = numeric.length;
    final index = switch (canonicalTier) {
      'low' => 0,
      'medium' => (len - 1) ~/ 2,
      'high' => len >= 4 ? len - 2 : len - 1,
      'xhigh' => len - 1,
      _ => 0,
    };
    return numeric[index].choice;
  }

  static McpToolResult _effortError({
    required int statusCode,
    required String reason,
    required String nodeId,
    required String sessionId,
    required String error,
    String? optionId,
    String? current,
    List<String>? available,
  }) => McpToolResult(
    statusCode: statusCode,
    body: <String, Object?>{
      'ok': false,
      'code': reason,
      'reason': reason,
      'nodeId': nodeId,
      'sessionId': sessionId,
      'optionId': ?optionId,
      'current': ?current,
      'available': ?available,
      'error': error,
    },
  );
}
