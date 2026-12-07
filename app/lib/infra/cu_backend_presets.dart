import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'cu_stdio_mcp_proxy.dart';
import 'process_runner.dart';

/// Selectable execution backend for Cross-Platform Computer Use (`M4-K`
/// Follow-Up PR C).
enum ComputerUseBackendId {
  auto('auto', 'Auto (Best Available)'),
  terminator('terminator', 'Terminator'),
  peekaboo('peekaboo', 'Peekaboo'),
  cua('cua', 'CUA'),
  builtin('builtin', 'Built-in Fallback'),
  custom('custom', 'Custom MCP');

  const ComputerUseBackendId(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static ComputerUseBackendId fromWire(String? value) => switch (value) {
    'terminator' => ComputerUseBackendId.terminator,
    'peekaboo' => ComputerUseBackendId.peekaboo,
    'cua' => ComputerUseBackendId.cua,
    'builtin' => ComputerUseBackendId.builtin,
    'custom' => ComputerUseBackendId.custom,
    _ => ComputerUseBackendId.auto,
  };
}

/// Connection target mode for the CUA (`trycua/cua`) backend preset.
enum CuaConnectionMode {
  /// Connects `cua mcp` to a local or cloud CUA Sandbox (container / QEMU / Lume VM).
  sandbox('sandbox', 'Sandbox'),

  /// Connects `cua mcp` to an existing host/remote desktop via `cua-spacesd`
  /// (`cua host setup`, `direct:<addr>`, or `cua do switch host`).
  direct('direct', 'Direct Host / Remote');

  const CuaConnectionMode(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static CuaConnectionMode fromWire(String? value) => switch (value) {
    'direct' => CuaConnectionMode.direct,
    _ => CuaConnectionMode.sandbox,
  };
}

/// Persisted connection configuration for the CUA (`trycua/cua`) preset,
/// supporting both isolated **Sandbox** targets and **Direct** host/remote
/// connections cleanly.
@immutable
final class CuaBackendConfig {
  const CuaBackendConfig({
    this.mode = CuaConnectionMode.sandbox,
    this.sandboxName = '',
    this.directUrl = '',
    this.directTarget = '',
    this.directToken = '',
  });

  final CuaConnectionMode mode;
  final String sandboxName;
  final String directUrl;
  final String directTarget;
  final String directToken;

  /// Default loopback `cua-spacesd` target used when Direct mode is selected
  /// with no custom host specified (`cua host setup --direct 127.0.0.1:3211`).
  static const String defaultLocalDirectTarget = 'direct:127.0.0.1:3211';

  /// Effective `sandbox` / target identifier passed to `cua mcp --sandbox`
  /// and `computer_*` tool calls, if configured.
  ///
  /// In [CuaConnectionMode.direct], leaving [directTarget] blank automatically
  /// targets this local computer (`direct:127.0.0.1:3211`), and bare
  /// `host:port` or `http(s)://host:port` values are normalized to
  /// `direct:<host:port>` as required by `cua mcp`.
  String get effectiveTarget {
    if (mode != CuaConnectionMode.direct) {
      return sandboxName.trim();
    }
    final raw = directTarget.trim();
    if (raw.isEmpty) {
      return defaultLocalDirectTarget;
    }
    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      final stripped = raw
          .replaceFirst(RegExp(r'^https?://'), '')
          .replaceAll(RegExp(r'/+$'), '');
      return stripped.isEmpty ? defaultLocalDirectTarget : 'direct:$stripped';
    }
    if (raw.startsWith('direct:') ||
        raw.startsWith('local:') ||
        raw.startsWith('relay:')) {
      return raw;
    }
    if (raw.contains(':')) {
      return 'direct:$raw';
    }
    return raw;
  }
}

/// Availability status of an external Computer Use MCP preset on this machine.
enum ComputerUseBackendStatus {
  installed,
  runnableViaNpx,
  notInstalled,
  unsupportedPlatform,
}

/// Static specification of a first-class third-party Computer Use MCP preset.
@immutable
final class ComputerUseBackendPreset {
  const ComputerUseBackendPreset({
    required this.id,
    required this.name,
    required this.roleLabel,
    required this.tagline,
    required this.license,
    required this.supportedPlatforms,
    required this.binaryCandidates,
    required this.binaryArgsMap,
    required this.installCommandWindows,
    required this.installCommandMacOs,
    required this.docsUrl,
    this.npxPackage,
    this.npxArgs = const <String>[],
  });

  final ComputerUseBackendId id;
  final String name;
  final String roleLabel;
  final String tagline;
  final String license;
  final List<String> supportedPlatforms;
  final List<String> binaryCandidates;
  final Map<String, List<String>> binaryArgsMap;
  final String installCommandWindows;
  final String installCommandMacOs;
  final String docsUrl;
  final String? npxPackage;
  final List<String> npxArgs;

  bool supportsPlatform(String platform) =>
      supportedPlatforms.contains(platform);

  String installCommandFor(String platform) =>
      platform == 'macos' ? installCommandMacOs : installCommandWindows;
}

/// Live detection report for a single Computer Use backend preset.
@immutable
final class ComputerUseBackendDetection {
  const ComputerUseBackendDetection({
    required this.preset,
    required this.status,
    required this.detail,
    this.resolvedExecutable,
    this.resolvedArguments = const <String>[],
  });

  final ComputerUseBackendPreset preset;
  final ComputerUseBackendStatus status;
  final String detail;
  final String? resolvedExecutable;
  final List<String> resolvedArguments;

  bool get isInstalled => status == ComputerUseBackendStatus.installed;
  bool get isRunnable =>
      status == ComputerUseBackendStatus.installed ||
      status == ComputerUseBackendStatus.runnableViaNpx;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': preset.id.wireValue,
    'name': preset.name,
    'role': preset.roleLabel,
    'status': status.name,
    'detail': detail,
    if (resolvedExecutable != null) 'executable': resolvedExecutable,
    if (resolvedArguments.isNotEmpty) 'arguments': resolvedArguments,
  };
}

/// Resolved launch configuration for an external `stdio` MCP backend.
@immutable
final class ComputerUseLaunchSpec {
  const ComputerUseLaunchSpec({
    required this.backendId,
    required this.label,
    required this.executable,
    required this.arguments,
    this.environment = const <String, String>{},
  });

  final ComputerUseBackendId backendId;
  final String label;
  final String executable;
  final List<String> arguments;
  final Map<String, String> environment;
}

/// Mapped upstream MCP tool invocation produced by [ComputerUseToolMapper].
@immutable
final class MappedMcpToolCall {
  const MappedMcpToolCall({
    required this.toolName,
    required this.arguments,
  });

  final String toolName;
  final Map<String, Object?> arguments;
}

/// Registry and auto-detector for Polyglot's 3 first-class third-party Computer
/// Use MCP presets (`Terminator`, `Peekaboo`, `CUA`).
final class ComputerUseBackendRegistry {
  ComputerUseBackendRegistry({
    ProcessRunner? processRunner,
    String? platformOverride,
  }) : _runner = processRunner ?? const IoProcessRunner(),
       _platformOverride = platformOverride?.trim();

  final ProcessRunner _runner;
  final String? _platformOverride;

  String get platform =>
      _platformOverride ??
      (Platform.isWindows
          ? 'windows'
          : (Platform.isMacOS ? 'macos' : 'linux'));

  /// The 3 first-class built-in third-party Computer Use MCP presets.
  static const List<ComputerUseBackendPreset> presets =
      <ComputerUseBackendPreset>[
        ComputerUseBackendPreset(
          id: ComputerUseBackendId.terminator,
          name: 'Terminator',
          roleLabel: 'Windows Host · UIA',
          tagline:
              'Native Rust Windows UI Automation tree, semantic locators (Invoke/Value patterns) & fast screen capture.',
          license: 'MIT',
          supportedPlatforms: <String>['windows'],
          binaryCandidates: <String>['terminator-mcp-agent'],
          binaryArgsMap: <String, List<String>>{
            'terminator-mcp-agent': <String>[],
          },
          npxPackage: 'terminator-mcp-agent@latest',
          installCommandWindows: 'npm install -g terminator-mcp-agent',
          installCommandMacOs: 'Windows primary host preset (use Peekaboo on macOS)',
          docsUrl: 'https://github.com/mediar-ai/terminator',
        ),
        ComputerUseBackendPreset(
          id: ComputerUseBackendId.peekaboo,
          name: 'Peekaboo',
          roleLabel: 'macOS Host · AX + ScreenCaptureKit',
          tagline:
              'Native Swift AXUIElement trees, indexed element IDs (B1/T1), ScreenCaptureKit capture & CGEvent input.',
          license: 'MIT',
          supportedPlatforms: <String>['macos'],
          binaryCandidates: <String>['peekaboo'],
          binaryArgsMap: <String, List<String>>{
            'peekaboo': <String>['mcp'],
          },
          npxPackage: '@steipete/peekaboo',
          npxArgs: <String>['mcp'],
          installCommandWindows: 'macOS primary host preset (use Terminator on Windows)',
          installCommandMacOs: 'brew install openclaw/tap/peekaboo',
          docsUrl: 'https://github.com/openclaw/Peekaboo',
        ),
        ComputerUseBackendPreset(
          id: ComputerUseBackendId.cua,
          name: 'CUA',
          roleLabel: 'Cross-Platform · Sandboxes & Opt-In Host',
          tagline:
              'Sandbox-first MCP server (180+ tools). Create a sandbox (`cua sb create linux --name dev`) or grant local host consent (`cua do-host-consent && cua do switch host`). Use Terminator for instant Windows host control.',
          license: 'MIT',
          supportedPlatforms: <String>['windows', 'macos'],
          binaryCandidates: <String>['cua', 'cua-driver', 'cua-mcp-server'],
          binaryArgsMap: <String, List<String>>{
            'cua': <String>['mcp'],
            'cua-driver': <String>['mcp'],
            'cua-mcp-server': <String>[],
          },
          npxPackage: '@trycua/cua',
          npxArgs: <String>['mcp'],
          installCommandWindows: 'npm install -g @trycua/cua',
          installCommandMacOs: 'npm install -g @trycua/cua',
          docsUrl: 'https://github.com/trycua/cua',
        ),
      ];

  static ComputerUseBackendPreset? presetById(ComputerUseBackendId id) {
    for (final preset in presets) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  List<String> _extraSearchPaths() {
    if (platform == 'macos') {
      final home = Platform.environment['HOME'] ?? '';
      return <String>[
        '/opt/homebrew/bin',
        '/usr/local/bin',
        if (home.isNotEmpty) p.join(home, '.local', 'bin'),
        if (home.isNotEmpty) p.join(home, '.cua', 'bin'),
        if (home.isNotEmpty) p.join(home, '.npm-global', 'bin'),
      ];
    }
    if (platform == 'windows') {
      final userProfile = Platform.environment['USERPROFILE'] ?? '';
      final appData = Platform.environment['APPDATA'] ?? '';
      final localAppData = Platform.environment['LOCALAPPDATA'] ?? '';
      return <String>[
        if (appData.isNotEmpty) p.join(appData, 'npm'),
        if (userProfile.isNotEmpty) p.join(userProfile, '.cua', 'bin'),
        if (localAppData.isNotEmpty) p.join(localAppData, 'cua', 'bin'),
        if (userProfile.isNotEmpty) p.join(userProfile, '.cargo', 'bin'),
      ];
    }
    return const <String>[];
  }

  /// Detects all 3 first-class presets on disk / PATH with zero child process
  /// execution (`~0%` idle CPU).
  Future<List<ComputerUseBackendDetection>> detectAll() async {
    final extraPaths = _extraSearchPaths();
    final npxPath = await _runner.findExecutable(
      'npx',
      extraSearchPaths: extraPaths,
    );
    final results = <ComputerUseBackendDetection>[];

    for (final preset in presets) {
      if (!preset.supportsPlatform(platform)) {
        results.add(
          ComputerUseBackendDetection(
            preset: preset,
            status: ComputerUseBackendStatus.unsupportedPlatform,
            detail:
                'Targets ${preset.supportedPlatforms.join('/')} (current OS: $platform).',
          ),
        );
        continue;
      }

      String? foundExe;
      String? matchedName;
      for (final candidate in preset.binaryCandidates) {
        final hit = await _runner.findExecutable(
          candidate,
          extraSearchPaths: extraPaths,
        );
        if (hit != null) {
          foundExe = hit;
          matchedName = candidate;
          break;
        }
      }

      if (foundExe != null && matchedName != null) {
        results.add(
          ComputerUseBackendDetection(
            preset: preset,
            status: ComputerUseBackendStatus.installed,
            detail: 'Installed at $foundExe',
            resolvedExecutable: foundExe,
            resolvedArguments:
                preset.binaryArgsMap[matchedName] ?? const <String>[],
          ),
        );
        continue;
      }

      if (preset.npxPackage != null && npxPath != null) {
        results.add(
          ComputerUseBackendDetection(
            preset: preset,
            status: ComputerUseBackendStatus.runnableViaNpx,
            detail:
                'Runnable on demand via npx (${preset.npxPackage}); install globally for instant startup.',
            resolvedExecutable: npxPath,
            resolvedArguments: <String>[
              '-y',
              preset.npxPackage!,
              ...preset.npxArgs,
            ],
          ),
        );
        continue;
      }

      results.add(
        ComputerUseBackendDetection(
          preset: preset,
          status: ComputerUseBackendStatus.notInstalled,
          detail: 'Not installed. Run: ${preset.installCommandFor(platform)}',
        ),
      );
    }

    return List<ComputerUseBackendDetection>.unmodifiable(results);
  }

  /// Resolves the concrete external [ComputerUseLaunchSpec] for [selected],
  /// returning `null` when the Built-in Fallback engine should be used.
  ///
  /// In [ComputerUseBackendId.auto] mode, only directly installed native
  /// binaries are auto-selected (avoiding surprise `npx` downloads). Explicitly
  /// selecting [ComputerUseBackendId.terminator] or
  /// [ComputerUseBackendId.peekaboo] allows `npx` fallback when available.
  ComputerUseLaunchSpec? resolveLaunchSpec({
    required ComputerUseBackendId selected,
    required List<ComputerUseBackendDetection> detections,
    String customCommand = '',
    String customArgs = '',
    CuaBackendConfig cuaConfig = const CuaBackendConfig(),
  }) {
    if (selected == ComputerUseBackendId.builtin) return null;

    if (selected == ComputerUseBackendId.custom) {
      final exe = customCommand.trim();
      if (exe.isEmpty) return null;
      return ComputerUseLaunchSpec(
        backendId: ComputerUseBackendId.custom,
        label: 'Custom MCP ($exe)',
        executable: exe,
        arguments: splitCommandLineArgs(customArgs),
      );
    }

    if (selected == ComputerUseBackendId.auto) {
      final preferredOrder = platform == 'macos'
          ? const <ComputerUseBackendId>[
              ComputerUseBackendId.peekaboo,
              ComputerUseBackendId.cua,
            ]
          : const <ComputerUseBackendId>[
              ComputerUseBackendId.terminator,
              ComputerUseBackendId.cua,
            ];
      for (final id in preferredOrder) {
        final det = _findDetection(detections, id);
        if (det != null &&
            det.isInstalled &&
            det.resolvedExecutable != null) {
          return _buildPresetLaunchSpec(
            id: id,
            detection: det,
            cuaConfig: cuaConfig,
          );
        }
      }
      return null;
    }

    final det = _findDetection(detections, selected);
    if (det != null && det.isRunnable && det.resolvedExecutable != null) {
      return _buildPresetLaunchSpec(
        id: selected,
        detection: det,
        cuaConfig: cuaConfig,
      );
    }
    return null;
  }

  ComputerUseLaunchSpec _buildPresetLaunchSpec({
    required ComputerUseBackendId id,
    required ComputerUseBackendDetection detection,
    required CuaBackendConfig cuaConfig,
  }) {
    if (id == ComputerUseBackendId.terminator) {
      return ComputerUseLaunchSpec(
        backendId: id,
        label: detection.preset.name,
        executable: detection.resolvedExecutable!,
        arguments: detection.resolvedArguments,
        environment: const <String, String>{
          // Disable Terminator's intrusive center-screen "Pressing key" /
          // "Clicking" action HUD overlay — Polyglot owns the click-through
          // screen border & OS-global kill-switch indicator.
          'TERMINATOR_ACTION_OVERLAY': '0',
          // Stop Terminator from writing unsolicited _window.jpg files into
          // %LOCALAPPDATA%\mediar\executions on every click/action.
          'TERMINATOR_DISABLE_EXECUTION_LOGS': '1',
        },
      );
    }

    if (id != ComputerUseBackendId.cua) {
      return ComputerUseLaunchSpec(
        backendId: id,
        label: detection.preset.name,
        executable: detection.resolvedExecutable!,
        arguments: detection.resolvedArguments,
      );
    }

    final args = List<String>.of(detection.resolvedArguments);
    final env = <String, String>{};
    final target = cuaConfig.effectiveTarget;

    if (cuaConfig.mode == CuaConnectionMode.direct) {
      final url = cuaConfig.directUrl.trim();
      if (url.isNotEmpty) {
        args.addAll(<String>['--daemon', url]);
        env['CUA_DAEMON'] = url;
      }
      final token = cuaConfig.directToken.trim();
      if (token.isNotEmpty) {
        // Pass secrets strictly via environment variables (never CLI args).
        env['CUA_DAEMON_TOKEN'] = token;
        env['CUA_ENV_TOKEN'] = token;
      }
    }

    if (target.isNotEmpty) {
      args.addAll(<String>['--sandbox', target]);
      env['CUA_SANDBOX'] = target;
    }

    final modeTag = cuaConfig.mode == CuaConnectionMode.direct
        ? 'Direct'
        : 'Sandbox';
    final label =
        cuaConfig.mode == CuaConnectionMode.direct &&
            cuaConfig.directTarget.trim().isEmpty
        ? 'CUA (Direct: This PC)'
        : (target.isNotEmpty ? 'CUA ($modeTag: $target)' : 'CUA ($modeTag)');

    return ComputerUseLaunchSpec(
      backendId: ComputerUseBackendId.cua,
      label: label,
      executable: detection.resolvedExecutable!,
      arguments: List<String>.unmodifiable(args),
      environment: Map<String, String>.unmodifiable(env),
    );
  }

  ComputerUseBackendDetection? _findDetection(
    List<ComputerUseBackendDetection> list,
    ComputerUseBackendId id,
  ) {
    for (final d in list) {
      if (d.preset.id == id) return d;
    }
    return null;
  }

  /// Splits a whitespace-delimited CLI argument string while preserving
  /// single- or double-quoted segments.
  static List<String> splitCommandLineArgs(String raw) {
    final input = raw.trim();
    if (input.isEmpty) return const <String>[];
    final out = <String>[];
    final buf = StringBuffer();
    String? quote;
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (quote != null) {
        if (ch == quote) {
          quote = null;
        } else {
          buf.write(ch);
        }
      } else if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (ch == ' ' || ch == '\t') {
        if (buf.isNotEmpty) {
          out.add(buf.toString());
          buf.clear();
        }
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) {
      out.add(buf.toString());
    }
    return List<String>.unmodifiable(out);
  }
}

/// Maps Polyglot's normalized Computer Use actions onto the actual tool names
/// and argument schemas discovered via `tools/list` on Terminator, Peekaboo,
/// CUA, or Custom `stdio` MCP servers.
final class ComputerUseToolMapper {
  const ComputerUseToolMapper._();

  static McpToolDescriptor? _matchTool(
    List<McpToolDescriptor> tools,
    List<String> preferredNames,
  ) {
    final byLower = <String, McpToolDescriptor>{
      for (final t in tools) t.name.toLowerCase(): t,
    };
    for (final candidate in preferredNames) {
      final exact = byLower[candidate.toLowerCase()];
      if (exact != null) return exact;
    }
    for (final candidate in preferredNames) {
      final needle = candidate.toLowerCase();
      for (final t in tools) {
        if (t.name.toLowerCase().contains(needle)) return t;
      }
    }
    return null;
  }

  static Set<String> _schemaProps(McpToolDescriptor tool) {
    final props = tool.inputSchema['properties'];
    if (props is Map<Object?, Object?>) {
      return props.keys.whereType<String>().toSet();
    }
    return const <String>{};
  }

  static Set<String> _schemaRequired(McpToolDescriptor tool) {
    final req = tool.inputSchema['required'];
    if (req is List<Object?>) {
      return req.whereType<String>().toSet();
    }
    return const <String>{};
  }

  static String? _schemaPropType(McpToolDescriptor tool, String prop) {
    final props = tool.inputSchema['properties'];
    if (props is! Map<Object?, Object?>) return null;
    final entry = props[prop];
    if (entry is! Map<Object?, Object?>) return null;
    final type = entry['type'];
    return type is String ? type.toLowerCase() : null;
  }

  static List<String> _schemaPropEnum(McpToolDescriptor tool, String prop) {
    final props = tool.inputSchema['properties'];
    if (props is! Map<Object?, Object?>) return const <String>[];
    final entry = props[prop];
    if (entry is! Map<Object?, Object?>) return const <String>[];
    final raw = entry['enum'];
    if (raw is! List<Object?>) return const <String>[];
    return raw.whereType<String>().toList(growable: false);
  }

  static bool _isNumericProp(McpToolDescriptor tool, String prop) {
    final type = _schemaPropType(tool, prop);
    return type == 'integer' || type == 'number';
  }

  static String? _normalizeTerminatorProcessName(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final stripped = trimmed.replaceFirst(
      RegExp(r'\.exe$', caseSensitive: false),
      '',
    );
    return stripped.isEmpty ? null : stripped;
  }

  /// Populates Terminator's required safety/verification defaults whenever the
  /// discovered upstream tool schema explicitly requires them, and suppresses
  /// unsolicited Terminator screen overlays / per-action disk screenshots.
  static void _fillTerminatorRequiredDefaults(
    McpToolDescriptor tool,
    Map<String, Object?> args, {
    String? processName,
  }) {
    final req = _schemaRequired(tool);
    final props = _schemaProps(tool);
    if (req.contains('process') && !args.containsKey('process')) {
      args['process'] =
          _normalizeTerminatorProcessName(processName) ?? 'explorer';
    } else if (args['process'] is String) {
      final normalized = _normalizeTerminatorProcessName(
        args['process']! as String,
      );
      if (normalized != null) {
        args['process'] = normalized;
      }
    }
    if (req.contains('verify_element_exists')) {
      args.putIfAbsent('verify_element_exists', () => '');
    }
    if (req.contains('verify_element_not_exists')) {
      args.putIfAbsent('verify_element_not_exists', () => '');
    }
    if (req.contains('highlight_before_action') ||
        props.contains('highlight_before_action')) {
      args.putIfAbsent('highlight_before_action', () => false);
    }
    if (req.contains('ui_diff_before_after')) {
      args.putIfAbsent('ui_diff_before_after', () => false);
    }
    if (req.contains('include_tree_after_action')) {
      args.putIfAbsent('include_tree_after_action', () => false);
    }
    if (req.contains('clear_before_typing')) {
      args.putIfAbsent('clear_before_typing', () => false);
    }
    if (props.contains('include_window_screenshot')) {
      args.putIfAbsent('include_window_screenshot', () => false);
    }
    if (props.contains('include_monitor_screenshots')) {
      args.putIfAbsent('include_monitor_screenshots', () => false);
    }
    if (props.contains('show_overlay')) {
      args.putIfAbsent('show_overlay', () => false);
    }
  }

  static void _attachCuaSandboxIfPresent(
    McpToolDescriptor tool,
    Map<String, Object?> args,
    String? cuaSandbox,
  ) {
    final target = cuaSandbox?.trim();
    if (target == null || target.isEmpty) return;
    if (_schemaProps(tool).contains('sandbox')) {
      args.putIfAbsent('sandbox', () => target);
    }
  }

  static MappedMcpToolCall? mapListWindows({
    required ComputerUseBackendId backendId,
    required List<McpToolDescriptor> tools,
    String? app,
    String? cuaSandbox,
  }) {
    final trimmedApp = app?.trim();
    final hasApp = trimmedApp != null && trimmedApp.isNotEmpty;
    final candidates = switch (backendId) {
      ComputerUseBackendId.terminator => const <String>[
        'get_applications_and_windows_list',
      ],
      // Peekaboo 4.9+ exposes `window` (action: "list", requires `app`) while
      // older releases exposed `list`. When no app filter is passed and only
      // `window` exists, return null so `ComputerUseService` uses the fixed
      // macOS window enumerator across all visible apps.
      ComputerUseBackendId.peekaboo =>
        hasApp ? const <String>['window', 'list'] : const <String>['list'],
      ComputerUseBackendId.cua => const <String>['computer_window_list'],
      _ => const <String>[
        'cu_list_windows',
        'get_applications_and_windows_list',
        'computer_window_list',
        'list_windows',
      ],
    };
    final tool = _matchTool(tools, candidates);
    if (tool == null) return null;
    final props = _schemaProps(tool);
    final args = <String, Object?>{};
    if (tool.name == 'window' && props.contains('action')) {
      args['action'] = 'list';
    }
    if (hasApp) {
      if (props.contains('app')) {
        args['app'] = trimmedApp;
      } else if (props.contains('process')) {
        args['process'] = trimmedApp;
      }
    }
    _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
    return MappedMcpToolCall(toolName: tool.name, arguments: args);
  }

  static MappedMcpToolCall? mapInspectUiTree({
    required ComputerUseBackendId backendId,
    required List<McpToolDescriptor> tools,
    String? windowTitle,
    int? windowId,
    String? processName,
    String? cuaSandbox,
  }) {
    final candidates = switch (backendId) {
      ComputerUseBackendId.terminator => const <String>[
        'get_window_tree',
        'get_focused_window_tree',
        'ui_tree',
      ],
      ComputerUseBackendId.peekaboo => const <String>[
        'inspect_ui',
        'see',
        'ui_tree',
      ],
      ComputerUseBackendId.cua => const <String>[
        'computer_get_accessibility_tree',
        'get_accessibility_tree',
        'screen_snapshot',
        'snapshot',
        'ui_tree',
      ],
      _ => const <String>[
        'cu_ui_tree',
        'get_window_tree',
        'computer_get_accessibility_tree',
        'get_accessibility_tree',
        'inspect_ui',
        'see',
        'snapshot',
        'ui_tree',
      ],
    };
    final tool = _matchTool(tools, candidates);
    if (tool == null) return null;

    final props = _schemaProps(tool);
    final args = <String, Object?>{};
    if (windowId != null && props.contains('window_id')) {
      args['window_id'] = windowId;
    }
    final trimmed = windowTitle?.trim();
    if (backendId == ComputerUseBackendId.terminator) {
      final resolvedProc = _normalizeTerminatorProcessName(
        processName ?? trimmed,
      );
      if (resolvedProc != null && props.contains('process')) {
        args['process'] = resolvedProc;
      }
      if (trimmed != null && trimmed.isNotEmpty) {
        final normalizedTrimmed = _normalizeTerminatorProcessName(trimmed);
        final matchesProcessName =
            resolvedProc != null &&
            normalizedTrimmed != null &&
            normalizedTrimmed.toLowerCase() == resolvedProc.toLowerCase();
        // Only apply a `title` filter when the caller passed a real window
        // title rather than the process name (e.g., passing "msedge" as title
        // misses windows titled "Bilibili - Microsoft Edge").
        if (props.contains('title') &&
            (!props.contains('process') || !matchesProcessName)) {
          args['title'] = trimmed;
        }
      }
    } else if (trimmed != null && trimmed.isNotEmpty) {
      if (props.contains('windowTitle')) {
        args['windowTitle'] = trimmed;
      } else if (props.contains('title')) {
        args['title'] = trimmed;
      } else if (props.contains('app_target')) {
        args['app_target'] = trimmed;
      } else if (props.contains('app')) {
        args['app'] = trimmed;
      } else if (props.contains('process')) {
        args['process'] = trimmed;
      } else if (props.contains('window_id') && !args.containsKey('window_id')) {
        if (_isNumericProp(tool, 'window_id')) {
          final parsedId = int.tryParse(trimmed);
          if (parsedId != null) {
            args['window_id'] = parsedId;
          }
        } else {
          args['window_id'] = trimmed;
        }
      } else if (props.isEmpty) {
        args['windowTitle'] = trimmed;
      }
    }
    _fillTerminatorRequiredDefaults(
      tool,
      args,
      processName: processName ?? trimmed,
    );
    _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
    return MappedMcpToolCall(toolName: tool.name, arguments: args);
  }

  static MappedMcpToolCall? mapScreenshot({
    required ComputerUseBackendId backendId,
    required List<McpToolDescriptor> tools,
    String? windowTitle,
    int? windowId,
    String? processName,
    String? cuaSandbox,
  }) {
    final candidates = switch (backendId) {
      ComputerUseBackendId.terminator => const <String>[
        'capture_screenshot',
        'screenshot',
      ],
      ComputerUseBackendId.peekaboo => const <String>['image', 'screenshot'],
      ComputerUseBackendId.cua => const <String>[
        'computer_screenshot',
        'screenshot',
        'capture_screenshot',
        'screen_capture',
      ],
      _ => const <String>[
        'cu_screenshot',
        'computer_screenshot',
        'capture_screenshot',
        'screenshot',
        'image',
      ],
    };
    final tool = _matchTool(tools, candidates);
    if (tool == null) return null;
    final props = _schemaProps(tool);
    final args = <String, Object?>{};
    // Peekaboo's `image` tool saves to a temporary file unless `format: "data"`
    // is explicitly requested, which returns an inline MCP image block.
    // Request logical 1x scaling capped at 1440px when supported so inline
    // captures stay compact instead of overflowing client inline limits.
    if (props.contains('format')) {
      final formatEnum = _schemaPropEnum(tool, 'format');
      if (formatEnum.contains('data') ||
          (backendId == ComputerUseBackendId.peekaboo && formatEnum.isEmpty)) {
        args['format'] = 'data';
        if (backendId == ComputerUseBackendId.peekaboo) {
          if (props.contains('scale')) {
            args['scale'] = 'logical';
          }
          if (props.contains('max_dimension')) {
            args['max_dimension'] = 1440;
          }
        }
      }
    }
    final hasExactWindowId = windowId != null && props.contains('window_id');
    if (hasExactWindowId) {
      args['window_id'] = windowId;
    }
    final trimmed = windowTitle?.trim();
    if (backendId == ComputerUseBackendId.terminator) {
      if (props.contains('max_dimension')) {
        args['max_dimension'] = 1440;
      }
      final hasExplicitTarget =
          (trimmed != null && trimmed.isNotEmpty) || windowId != null;
      if (!hasExplicitTarget) {
        // Capture the full monitor instead of silently screenshotting Polyglot
        // when no specific target window was requested.
        if (props.contains('entire_monitor')) {
          args['entire_monitor'] = true;
        }
      } else if (props.contains('process')) {
        final resolvedProc = _normalizeTerminatorProcessName(
          processName ?? trimmed,
        );
        if (resolvedProc != null) {
          args['process'] = resolvedProc;
        }
      }
    } else {
      // Peekaboo's `image` tool accepts an exact `window_id` alone; omitting
      // `app_target` when `window_id` is provided avoids localized-name
      // mismatches on non-English macOS (e.g. "Finder" vs "访达").
      final skipAppTarget =
          hasExactWindowId && backendId == ComputerUseBackendId.peekaboo;
      if (!skipAppTarget && trimmed != null && trimmed.isNotEmpty) {
        if (props.contains('app_target')) {
          args['app_target'] = trimmed;
        } else if (props.contains('windowTitle')) {
          args['windowTitle'] = trimmed;
        } else if (props.contains('title')) {
          args['title'] = trimmed;
        } else if (props.contains('app')) {
          args['app'] = trimmed;
        } else if (props.contains('process')) {
          args['process'] = trimmed;
        }
      }
    }
    _fillTerminatorRequiredDefaults(
      tool,
      args,
      processName: processName ?? trimmed,
    );
    _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
    return MappedMcpToolCall(toolName: tool.name, arguments: args);
  }

  static MappedMcpToolCall? mapClick({
    required ComputerUseBackendId backendId,
    required List<McpToolDescriptor> tools,
    int? x,
    int? y,
    String? elementId,
    String? processName,
    String? cuaSandbox,
    String button = 'left',
    bool doubleClick = false,
  }) {
    final hasElement = elementId != null && elementId.trim().isNotEmpty;
    final candidates = switch (backendId) {
      ComputerUseBackendId.terminator => const <String>[
        'click_element',
        'mouse_click',
        'click',
      ],
      ComputerUseBackendId.peekaboo => const <String>['click'],
      ComputerUseBackendId.cua => hasElement
          ? const <String>[
              'computer_accessibility_act',
              'computer_click',
              'click',
            ]
          : (doubleClick
                ? const <String>[
                    'computer_double_click',
                    'computer_click',
                    'click',
                  ]
                : const <String>['computer_click', 'click', 'left_click']),
      _ => const <String>[
        'cu_click',
        'computer_click',
        'click_element',
        'mouse_click',
        'click',
      ],
    };
    final tool = _matchTool(tools, candidates);
    if (tool == null) return null;

    final props = _schemaProps(tool);
    final args = <String, Object?>{};
    if (tool.name == 'computer_accessibility_act' && hasElement) {
      args['element_id'] = elementId.trim();
      args['action'] = doubleClick
          ? 'double_click'
          : (button == 'right' ? 'right_click' : 'click');
      _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
      return MappedMcpToolCall(toolName: tool.name, arguments: args);
    }
    if (hasElement) {
      final cleanId = elementId.trim();
      if (props.contains('selector')) {
        args['selector'] = cleanId;
      } else if (props.contains('on')) {
        args['on'] = cleanId;
      } else if (props.contains('element_id')) {
        args['element_id'] = cleanId;
      } else {
        args['elementId'] = cleanId;
      }
    }
    if (x != null && y != null) {
      if (props.contains('coords') && !props.contains('x')) {
        args['coords'] = '$x,$y';
        // Peekaboo 4.9+ requires either a fresh exact-window snapshot or
        // `foreground: true` for raw global-point coordinate clicks.
        if (backendId == ComputerUseBackendId.peekaboo &&
            !hasElement &&
            props.contains('foreground')) {
          args['foreground'] = true;
        }
      } else {
        args['x'] = x;
        args['y'] = y;
        if (backendId == ComputerUseBackendId.terminator &&
            !hasElement &&
            props.contains('restore_cursor')) {
          args['restore_cursor'] = false;
        }
      }
    }
    if (props.contains('click_type')) {
      args['click_type'] = doubleClick
          ? 'double'
          : (button == 'right' ? 'right' : 'left');
    } else {
      if (button == 'right' && props.contains('right')) {
        args['right'] = true;
      } else if (button == 'middle' && props.contains('middle')) {
        args['middle'] = true;
      } else if (button != 'left' &&
          (props.isEmpty || props.contains('button'))) {
        args['button'] = button;
      }
      if (doubleClick && tool.name != 'computer_double_click') {
        if (props.contains('double')) {
          args['double'] = true;
        } else if (props.isEmpty || props.contains('doubleClick')) {
          args['doubleClick'] = true;
        }
      }
    }
    _fillTerminatorRequiredDefaults(tool, args, processName: processName);
    _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
    return MappedMcpToolCall(toolName: tool.name, arguments: args);
  }

  static MappedMcpToolCall? mapDrag({
    required ComputerUseBackendId backendId,
    required List<McpToolDescriptor> tools,
    required int fromX,
    required int fromY,
    required int toX,
    required int toY,
    String? processName,
    String? cuaSandbox,
  }) {
    final candidates = switch (backendId) {
      ComputerUseBackendId.terminator => const <String>[
        'mouse_drag',
        'drag_and_drop',
        'drag',
      ],
      ComputerUseBackendId.peekaboo => const <String>['drag'],
      ComputerUseBackendId.cua => const <String>[
        'computer_drag',
        'drag',
        'mouse_drag',
      ],
      _ => const <String>['cu_drag', 'computer_drag', 'mouse_drag', 'drag'],
    };
    final tool = _matchTool(tools, candidates);
    if (tool == null) return null;

    final props = _schemaProps(tool);
    final args = props.contains('from_coords') && props.contains('to_coords')
        ? <String, Object?>{
            'from_coords': '$fromX,$fromY',
            'to_coords': '$toX,$toY',
          }
        : (props.contains('start_x')
              ? <String, Object?>{
                  'start_x': fromX,
                  'start_y': fromY,
                  'end_x': toX,
                  'end_y': toY,
                }
              : <String, Object?>{
                  'fromX': fromX,
                  'fromY': fromY,
                  'toX': toX,
                  'toY': toY,
                });
    _fillTerminatorRequiredDefaults(tool, args, processName: processName);
    _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
    return MappedMcpToolCall(toolName: tool.name, arguments: args);
  }

  static MappedMcpToolCall? mapTypeText({
    required ComputerUseBackendId backendId,
    required List<McpToolDescriptor> tools,
    required String text,
    String? elementId,
    String? processName,
    String? cuaSandbox,
  }) {
    final hasElement = elementId != null && elementId.trim().isNotEmpty;
    final candidates = switch (backendId) {
      ComputerUseBackendId.terminator => const <String>[
        'type_into_element',
        'type_text',
        'type',
      ],
      ComputerUseBackendId.peekaboo => const <String>['type'],
      ComputerUseBackendId.cua => hasElement
          ? const <String>['computer_accessibility_act', 'computer_type']
          : const <String>['computer_type', 'type_text', 'type'],
      _ => const <String>[
        'cu_type',
        'computer_type',
        'type_into_element',
        'type_text',
        'type',
      ],
    };
    final tool = _matchTool(tools, candidates);
    if (tool == null) return null;

    if (tool.name == 'computer_accessibility_act' && hasElement) {
      final actArgs = <String, Object?>{
        'element_id': elementId.trim(),
        'action': 'set_value',
        'value': text,
      };
      _attachCuaSandboxIfPresent(tool, actArgs, cuaSandbox);
      return MappedMcpToolCall(toolName: tool.name, arguments: actArgs);
    }

    final props = _schemaProps(tool);
    final args = <String, Object?>{
      if (props.contains('text_to_type')) 'text_to_type': text else 'text': text,
    };
    if (hasElement) {
      final cleanId = elementId.trim();
      if (props.contains('selector')) {
        args['selector'] = cleanId;
      } else if (props.contains('on')) {
        args['on'] = cleanId;
      } else {
        args['elementId'] = cleanId;
      }
    }
    _fillTerminatorRequiredDefaults(tool, args, processName: processName);
    _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
    return MappedMcpToolCall(toolName: tool.name, arguments: args);
  }

  static MappedMcpToolCall? mapHotkey({
    required ComputerUseBackendId backendId,
    required List<McpToolDescriptor> tools,
    required String keys,
    String? processName,
    String? cuaSandbox,
  }) {
    final candidates = switch (backendId) {
      ComputerUseBackendId.terminator => const <String>[
        'press_key_global',
        'press_key',
        'hotkey',
      ],
      ComputerUseBackendId.peekaboo => const <String>['hotkey', 'press'],
      ComputerUseBackendId.cua => const <String>[
        'computer_hotkey',
        'computer_key',
        'hotkey',
        'key',
      ],
      _ => const <String>[
        'cu_hotkey',
        'computer_hotkey',
        'press_key_global',
        'hotkey',
        'press_key',
        'press',
        'key',
      ],
    };
    final tool = _matchTool(tools, candidates);
    if (tool == null) return null;

    final props = _schemaProps(tool);
    final args = <String, Object?>{};
    if (props.contains('key') && !props.contains('keys')) {
      args['key'] = keys;
    } else if (_schemaPropType(tool, 'keys') == 'array') {
      args['keys'] = <String>[keys];
    } else {
      args['keys'] = keys;
    }
    _fillTerminatorRequiredDefaults(tool, args, processName: processName);
    _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
    return MappedMcpToolCall(toolName: tool.name, arguments: args);
  }

  static MappedMcpToolCall? mapScroll({
    required ComputerUseBackendId backendId,
    required List<McpToolDescriptor> tools,
    required int deltaY,
    int deltaX = 0,
    int? x,
    int? y,
    String? processName,
    String? cuaSandbox,
  }) {
    final candidates = switch (backendId) {
      ComputerUseBackendId.terminator => const <String>[
        'scroll_element',
        'scroll',
      ],
      ComputerUseBackendId.peekaboo => const <String>['scroll'],
      ComputerUseBackendId.cua => const <String>['computer_scroll', 'scroll'],
      _ => const <String>[
        'cu_scroll',
        'computer_scroll',
        'scroll_element',
        'scroll',
      ],
    };
    final tool = _matchTool(tools, candidates);
    if (tool == null) return null;

    final props = _schemaProps(tool);
    final args = <String, Object?>{};
    if (props.contains('direction')) {
      if (deltaY != 0) {
        args['direction'] = deltaY > 0 ? 'down' : 'up';
        args[props.contains('ticks') ? 'ticks' : 'amount'] = deltaY.abs();
      } else {
        args['direction'] = deltaX > 0 ? 'right' : 'left';
        args[props.contains('ticks') ? 'ticks' : 'amount'] = deltaX.abs();
      }
    } else {
      args['deltaY'] = deltaY;
      if (deltaX != 0) args['deltaX'] = deltaX;
    }
    if (x != null && y != null && props.contains('x') && props.contains('y')) {
      args['x'] = x;
      args['y'] = y;
    }
    _fillTerminatorRequiredDefaults(tool, args, processName: processName);
    _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
    return MappedMcpToolCall(toolName: tool.name, arguments: args);
  }

  static MappedMcpToolCall? mapFocusWindow({
    required ComputerUseBackendId backendId,
    required List<McpToolDescriptor> tools,
    String? windowTitle,
    String? processName,
    int? pid,
    String? cuaSandbox,
  }) {
    final candidates = switch (backendId) {
      ComputerUseBackendId.terminator => const <String>[
        'activate_element',
        'focus_window',
        'open_application',
      ],
      ComputerUseBackendId.peekaboo => const <String>['window', 'focus'],
      ComputerUseBackendId.cua => const <String>[
        'computer_window_focus',
        'focus_window',
        'focus',
      ],
      _ => const <String>[
        'cu_focus_window',
        'computer_window_focus',
        'activate_element',
        'focus_window',
        'focus',
      ],
    };
    final tool = _matchTool(tools, candidates);
    if (tool == null) return null;

    final props = _schemaProps(tool);
    // Peekaboo 4.9+ `window` tool runs in background-only mode and explicitly
    // omits "focus" from its action enum; fall back to built-in OS focus.
    if (tool.name == 'window' && props.contains('action')) {
      final actions = _schemaPropEnum(tool, 'action');
      if (actions.isNotEmpty && !actions.contains('focus')) {
        return null;
      }
    }
    final args = <String, Object?>{};
    if (tool.name == 'window' && props.contains('action')) {
      args['action'] = 'focus';
    }
    final title = windowTitle?.trim();
    final proc = processName?.trim();
    if (backendId == ComputerUseBackendId.terminator) {
      final resolvedProc = _normalizeTerminatorProcessName(proc ?? title);
      if (resolvedProc != null && props.contains('process')) {
        args['process'] = resolvedProc;
      }
      if (props.contains('bring_to_front')) {
        args['bring_to_front'] = true;
      }
      if (title != null && title.isNotEmpty) {
        if (props.contains('windowTitle')) {
          args['windowTitle'] = title;
        } else if (props.contains('title')) {
          args['title'] = title;
        }
      }
    } else {
      if (title != null && title.isNotEmpty) {
        if (props.contains('windowTitle')) {
          args['windowTitle'] = title;
        } else if (props.contains('title')) {
          args['title'] = title;
        } else if (props.contains('app')) {
          args['app'] = title;
        } else if (props.contains('window_id')) {
          if (_isNumericProp(tool, 'window_id')) {
            final parsedId = int.tryParse(title);
            if (parsedId != null) {
              args['window_id'] = parsedId;
            }
          } else {
            args['window_id'] = title;
          }
        } else {
          args['windowTitle'] = title;
        }
      }
      if (proc != null && proc.isNotEmpty) {
        if (props.contains('process')) {
          args['process'] = proc;
        } else if (props.contains('processName')) {
          args['processName'] = proc;
        } else if (props.contains('app') && !args.containsKey('app')) {
          args['app'] = proc;
        }
      }
    }
    if (pid != null && (props.isEmpty || props.contains('pid'))) {
      args['pid'] = pid;
    }
    _fillTerminatorRequiredDefaults(
      tool,
      args,
      processName: proc ?? title,
    );
    _attachCuaSandboxIfPresent(tool, args, cuaSandbox);
    return MappedMcpToolCall(toolName: tool.name, arguments: args);
  }
}
