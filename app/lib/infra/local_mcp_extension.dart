import 'local_api/local_api_contracts.dart';

/// Opt-in host MCP extension tool provider mounted onto `PolyglotLocalApiServer`
/// (`ADR 0005` / `ADR 0016`).
///
/// Decouples optional tool families (such as `polyglot_taxonomy_*`) from the
/// core loopback server while preserving unified `/mcp` discovery, remote
/// `nodeId` forwarding, and `node.mcp.call` Hub dispatch.
abstract interface class LocalMcpExtensionProvider {
  /// JSON-Schema MCP tool definitions exposed in `tools/list`.
  List<Map<String, Object?>> get toolDefinitions;

  /// Returns `true` when [toolName] is owned by this extension.
  bool handlesTool(String toolName);

  /// Executes [toolName] locally and returns a [LocalApiResponse], or `null`
  /// when [toolName] is not owned by this provider.
  Future<LocalApiResponse?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  });
}
