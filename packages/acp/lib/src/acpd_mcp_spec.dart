import 'json_helpers.dart';

/// Canonical `polyglot_app` MCP protocol specification loaded from Rust
/// `polyglot-acpd` (`acpd_mcp_protocol_spec_json`, `ADR 0005`).
///
/// Invariant: All maps and lists exposed by this specification are deeply
/// unmodifiable snapshots of the Rust Single Source of Truth so process-wide
/// caches cannot be mutated by callers.
final class AcpdMcpProtocolSpec {
  AcpdMcpProtocolSpec({
    required this.serverName,
    required this.defaultProtocolVersion,
    required this.instructions,
    required List<Map<String, Object?>> coreTools,
    required Map<String, Map<String, Object?>> standardExtensionTools,
  }) : coreTools = List<Map<String, Object?>>.unmodifiable(
         coreTools.map(_freezeJsonMap),
       ),
       standardExtensionTools = Map<String, Map<String, Object?>>.unmodifiable(
         <String, Map<String, Object?>>{
           for (final MapEntry(:key, :value) in standardExtensionTools.entries)
             key: _freezeJsonMap(value),
         },
       );

  /// Deserializes the `spec` payload from `acpd_mcp_protocol_spec_json`.
  factory AcpdMcpProtocolSpec.fromJson(Map<String, Object?> json) {
    final serverName = requireString(
      json,
      'serverName',
      context: 'AcpdMcpProtocolSpec',
    );
    final defaultProtocolVersion = requireString(
      json,
      'defaultProtocolVersion',
      context: 'AcpdMcpProtocolSpec',
    );
    final instructions = requireString(
      json,
      'instructions',
      context: 'AcpdMcpProtocolSpec',
    );
    final coreTools = optionalList<Map<String, Object?>>(
      json,
      'coreTools',
      (raw) => requireJsonMap(raw, context: 'AcpdMcpProtocolSpec.coreTools[]'),
    );
    final rawExtensions =
        optionalJsonMap(
          json['standardExtensionTools'],
          context: 'AcpdMcpProtocolSpec.standardExtensionTools',
        ) ??
        const <String, Object?>{};
    final standardExtensionTools = <String, Map<String, Object?>>{
      for (final MapEntry(:key, :value) in rawExtensions.entries)
        key: requireJsonMap(
          value,
          context: 'AcpdMcpProtocolSpec.standardExtensionTools.$key',
        ),
    };
    return AcpdMcpProtocolSpec(
      serverName: serverName,
      defaultProtocolVersion: defaultProtocolVersion,
      instructions: instructions,
      coreTools: coreTools,
      standardExtensionTools: standardExtensionTools,
    );
  }

  /// Canonical MCP server name (e.g. `polyglot_app`).
  final String serverName;

  /// Default MCP protocol version advertised when a client omits `protocolVersion`.
  final String defaultProtocolVersion;

  /// Authoritative `initialize.instructions` guidance from Rust `acpd-core::mcp`.
  final String instructions;

  /// Canonical cross-platform core orchestration tool schemas (18 tools).
  final List<Map<String, Object?>> coreTools;

  /// Opt-in canonical first-party extension tool schemas keyed by tool name.
  final Map<String, Map<String, Object?>> standardExtensionTools;

  /// Returns deep mutable copies of all [coreTools] schemas.
  List<Map<String, Object?>> copyCoreTools() =>
      coreTools.map(_deepCopyJsonMap).toList(growable: true);

  /// Returns a deep mutable copy of the standard extension schema for [name],
  /// or `null` if [name] is not in [standardExtensionTools].
  Map<String, Object?>? standardExtensionTool(String name) {
    final tool = standardExtensionTools[name];
    return tool == null ? null : _deepCopyJsonMap(tool);
  }
}

/// Validation and canonicalization outcome returned by Rust
/// `acpd_mcp_validate_tool_call_json` /
/// `acpd_mcp_validate_tool_call_with_extensions_json` (`ADR 0005`).
final class AcpdMcpToolValidationResult {
  AcpdMcpToolValidationResult({
    required this.ok,
    this.canonicalToolName,
    this.isCore = false,
    Map<String, Object?> normalizedArguments = const <String, Object?>{},
    this.code,
    this.error,
    this.field,
  }) : normalizedArguments = Map<String, Object?>.unmodifiable(
         normalizedArguments,
       );

  factory AcpdMcpToolValidationResult.fromJson(Map<String, Object?> json) {
    final ok = optionalBool(json, 'ok') ?? false;
    final normalized =
        optionalJsonMap(
          json['normalizedArguments'],
          context: 'AcpdMcpToolValidationResult.normalizedArguments',
        ) ??
        const <String, Object?>{};
    return AcpdMcpToolValidationResult(
      ok: ok,
      canonicalToolName: optionalString(json, 'canonicalToolName'),
      isCore: optionalBool(json, 'isCore') ?? false,
      normalizedArguments: normalized,
      code: optionalInt(json, 'code'),
      error: optionalString(json, 'error'),
      field: optionalString(json, 'field'),
    );
  }

  /// Whether the tool name and arguments passed Rust schema validation.
  final bool ok;

  /// Canonicalized tool name when [ok] is `true`.
  final String? canonicalToolName;

  /// Whether the validated tool belongs to the 18 core orchestration tools.
  final bool isCore;

  /// Normalized JSON arguments map returned by Rust when [ok] is `true`.
  final Map<String, Object?> normalizedArguments;

  /// JSON-RPC error code (e.g. `-32602`) when [ok] is `false`.
  final int? code;

  /// Human-readable validation error message when [ok] is `false`.
  final String? error;

  /// Failing argument or protocol field name when [ok] is `false`.
  final String? field;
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

Map<String, Object?> _freezeJsonMap(Map<Object?, Object?> source) =>
    Map<String, Object?>.unmodifiable(<String, Object?>{
      for (final MapEntry(:key, :value) in source.entries)
        if (key is String) key: _freezeJsonValue(value),
    });

Object? _freezeJsonValue(Object? value) {
  if (value is Map<Object?, Object?>) {
    return _freezeJsonMap(value);
  }
  if (value is List<Object?>) {
    return List<Object?>.unmodifiable(value.map(_freezeJsonValue));
  }
  return value;
}
