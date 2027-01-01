import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import 'local_api_contracts.dart';

/// Canonical tool name for Desktop's `polyglot_set_ui_mode` host extension.
const String kDesktopUiModeToolName = 'polyglot_set_ui_mode';

/// Desktop `McpHostExtension` mounting `polyglot_set_ui_mode` onto the shared
/// `polyglot_core` `PolyglotMcpRouter` (`PLG-75`).
///
/// Sources its JSON Schema strictly from Rust `acpd-ffi`'s
/// `standardExtensionTools["polyglot_set_ui_mode"]` (no duplicate schema) and
/// maps `"room"`/`"studio"` onto Desktop's global `showChainOfThought` setting.
final class DesktopUiModeMcpExtension implements McpHostExtension {
  const DesktopUiModeMcpExtension({
    required this.delegate,
    this.protocolSpecProvider,
  });

  final PolyglotLocalApiDelegate delegate;
  final PolyglotMcpProtocolSpec? Function()? protocolSpecProvider;

  @override
  String get id => 'desktop_ui_mode';

  @override
  String? get additionalInstructions => null;

  @override
  bool get injectNodeIdProperty => true;

  @override
  List<Map<String, Object?>> get toolDefinitions {
    final canonical = protocolSpecProvider
        ?.call()
        ?.standardExtensionTool(kDesktopUiModeToolName);
    return canonical == null
        ? const <Map<String, Object?>>[]
        : <Map<String, Object?>>[canonical];
  }

  @override
  bool handlesTool(String toolName) => toolName == kDesktopUiModeToolName;

  @override
  Future<McpToolResult?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    required McpCallContext context,
  }) async {
    if (toolName != kDesktopUiModeToolName) return null;
    final rawForce = args['force'];
    if (rawForce != null && rawForce is! bool) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Argument "force" must be a boolean when provided.',
      );
    }
    final rawMode = args['mode'];
    bool? targetVisible;
    if (rawMode != null) {
      final normalized = rawMode is String ? rawMode.trim().toLowerCase() : '';
      if (normalized == 'room') {
        targetVisible = false;
      } else if (normalized == 'studio') {
        targetVisible = true;
      } else {
        return McpToolResult.error(
          HttpStatus.badRequest,
          'Argument "mode" must be "room" or "studio" when provided.',
        );
      }
    }

    final rawResp = await delegate.setChainOfThoughtVisibility(
      visible: targetVisible,
    );
    if (!rawResp.isSuccess) return rawResp;

    final currentVisible =
        (rawResp.body['showChainOfThought'] is bool
            ? rawResp.body['showChainOfThought']! as bool
            : null) ??
        (targetVisible ?? true);
    final previousVisible =
        (rawResp.body['previous'] is bool
            ? rawResp.body['previous']! as bool
            : null) ??
        currentVisible;
    final currentMode = currentVisible ? 'studio' : 'room';
    final previousMode = previousVisible ? 'studio' : 'room';
    final changed =
        (rawResp.body['changed'] is bool
            ? rawResp.body['changed']! as bool
            : null) ??
        (currentVisible != previousVisible);
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'mode': currentMode,
      'currentMode': currentMode,
      'previousMode': previousMode,
      'applied': targetVisible != null,
      'changed': changed,
      'visible': currentVisible,
      'showChainOfThought': currentVisible,
      'previousShowChainOfThought': previousVisible,
      if (rawForce == true) 'forced': true,
    });
  }
}
