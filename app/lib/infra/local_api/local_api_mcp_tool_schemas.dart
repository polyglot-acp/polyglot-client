import 'package:acp/acp.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../local_mcp_extension.dart';

/// Fallback MCP protocol version used when a client omits `protocolVersion`
/// during `initialize` and Rust `acpd-ffi` is unavailable.
const String kFallbackLocalApiMcpProtocolVersion = '2025-06-18';

const String _kDesktopUiModeExtensionToolName = 'polyglot_set_ui_mode';

const String _kDesktopChildWakeupGuidance =
    'Delegated turns automatically wake the parent session via '
    'orchestration.child_completed upon completion; do not poll with timers.';

const Map<String, Object?> _kFallbackNodeIdPropertySchema = <String, Object?>{
  'type': 'string',
  'description':
      'Optional remote Polyglot node ID (from polyglot_list_nodes). Omit to '
      'run locally on this desktop; set to execute on the specified remote '
      'desktop over the Relay Hub.',
};

/// Additive Desktop-only orchestration parameters supported by Desktop's
/// `LocalApiMcpExecutor` / `PolyglotLocalApiService` that are not yet exported
/// by `polyglot-acpd v0.1.0-pre.2` (`putIfAbsent` ensures Rust SoT always wins
/// once upstream adds them).
const Map<String, Map<String, Object?>> _kDesktopCreateSessionExtraProperties =
    <String, Map<String, Object?>>{
      'initialPrompt': <String, Object?>{
        'type': 'string',
        'description':
            'Optional first user prompt to dispatch atomically immediately '
            'after creating the session. Omit to create an empty session shell.',
      },
      'reasoningEffort': <String, Object?>{
        'type': 'string',
        'description':
            'Optional initial reasoning/thinking effort level (e.g. "low", '
            '"medium", "high", "xhigh") applied before dispatching '
            'initialPrompt.',
      },
      'notifyParentOnComplete': <String, Object?>{
        'type': 'boolean',
        'description':
            'Automatically wakes the calling parent session via '
            'orchestration.child_completed when initialPrompt finishes '
            '(defaults to true when invoked from a parent session).',
      },
    };

const Map<String, Map<String, Object?>> _kDesktopSendToSessionExtraProperties =
    <String, Map<String, Object?>>{
      'notifyParentOnComplete': <String, Object?>{
        'type': 'boolean',
        'description':
            'Automatically wakes the calling parent session via '
            'orchestration.child_completed when the delegated turn finishes '
            '(defaults to true when waitForTurn is false).',
      },
    };

/// Builds the full MCP `tools/list` catalog exposed by `PolyglotLocalApiServer`
/// from the resolved Rust `acpd-core` protocol specification [spec] (`ADR 0005`),
/// mounting Desktop's built-in `polyglot_set_ui_mode` standard extension and
/// any registered [extensions] with optional `nodeId` remote-forwarding
/// parameter injection.
List<Map<String, Object?>> buildLocalApiMcpToolDefinitions(
  AcpdMcpProtocolSpec? spec, {
  List<LocalMcpExtensionProvider> extensions =
      const <LocalMcpExtensionProvider>[],
  bool includeExternalMcpTools = false,
}) {
  final nodeIdSchema = _resolveCanonicalNodeIdSchema(spec);
  final out = <Map<String, Object?>>[];
  final seenNames = <String>{};

  if (spec != null) {
    for (final tool in spec.copyCoreTools()) {
      final name = tool['name'] as String?;
      if (name == null || !seenNames.add(name)) continue;
      _applyDesktopCoreOverlay(name, tool);
      out.add(tool);
    }

    final uiModeTool = spec.standardExtensionTool(
      _kDesktopUiModeExtensionToolName,
    );
    if (uiModeTool != null && seenNames.add(_kDesktopUiModeExtensionToolName)) {
      _ensureNodeIdProperty(uiModeTool, nodeIdSchema);
      out.add(uiModeTool);
    }
  }

  if (includeExternalMcpTools) {
    // Preserve exact PLG-8/PLG-9 schemas (`additionalProperties: false`, zero
    // `apiKey`/`nodeId`/`bypassPermissions`/`approvalToken` fields).
    for (final fallbackTool in buildExternalMcpToolDefinitions()) {
      final name = fallbackTool['name']! as String;
      if (!seenNames.add(name)) continue;
      final canonical = spec?.standardExtensionTool(name) ?? fallbackTool;
      out.add(_deepCopyJsonMap(canonical));
    }
  }

  for (final ext in extensions) {
    for (final rawTool in ext.toolDefinitions) {
      final tool = _deepCopyJsonMap(rawTool);
      final name = tool['name'] as String?;
      if (name == null || !seenNames.add(name)) continue;
      _ensureNodeIdProperty(tool, nodeIdSchema);
      out.add(tool);
    }
  }

  return out;
}

Map<Object?, Object?> _resolveCanonicalNodeIdSchema(AcpdMcpProtocolSpec? spec) {
  if (spec != null) {
    for (final tool in spec.coreTools) {
      final schema = tool['inputSchema'];
      if (schema is! Map<Object?, Object?>) continue;
      final props = schema['properties'];
      if (props is! Map<Object?, Object?>) continue;
      final nodeId = props['nodeId'];
      if (nodeId is Map<Object?, Object?>) {
        return nodeId;
      }
    }
  }
  return _kFallbackNodeIdPropertySchema;
}

void _applyDesktopCoreOverlay(String toolName, Map<String, Object?> tool) {
  final Map<String, Map<String, Object?>>? extraProps = switch (toolName) {
    'polyglot_create_session' => _kDesktopCreateSessionExtraProperties,
    'polyglot_send_to_session' => _kDesktopSendToSessionExtraProperties,
    _ => null,
  };
  if (extraProps == null) return;

  final currentDesc = (tool['description'] as String?) ?? '';
  if (!currentDesc.contains('orchestration.child_completed')) {
    tool['description'] = currentDesc.isEmpty
        ? _kDesktopChildWakeupGuidance
        : '$currentDesc $_kDesktopChildWakeupGuidance';
  }

  final props = _ensureInputSchemaProperties(tool);
  for (final MapEntry(:key, :value) in extraProps.entries) {
    props.putIfAbsent(key, () => _deepCopyJsonMap(value));
  }
}

void _ensureNodeIdProperty(
  Map<String, Object?> tool,
  Map<Object?, Object?> nodeIdSchema,
) {
  final props = _ensureInputSchemaProperties(tool);
  props.putIfAbsent('nodeId', () => _deepCopyJsonMap(nodeIdSchema));
}

Map<String, Object?> _ensureInputSchemaProperties(Map<String, Object?> tool) {
  final rawSchema = tool['inputSchema'];
  final schema = rawSchema is Map<String, Object?>
      ? rawSchema
      : (tool['inputSchema'] = <String, Object?>{'type': 'object'});
  final rawProps = schema['properties'];
  return rawProps is Map<String, Object?>
      ? rawProps
      : (schema['properties'] = <String, Object?>{});
}

Map<String, Object?> _deepCopyJsonMap(Map<Object?, Object?> source) =>
    <String, Object?>{
      for (final MapEntry(:key, :value) in source.entries)
        if (key is String) key: _deepCopyJsonValue(value),
    };

Object? _deepCopyJsonValue(Object? value) {
  if (value is Map<Object?, Object?>) {
    return _deepCopyJsonMap(value);
  }
  if (value is List<Object?>) {
    return List<Object?>.of(value.map(_deepCopyJsonValue));
  }
  return value;
}
