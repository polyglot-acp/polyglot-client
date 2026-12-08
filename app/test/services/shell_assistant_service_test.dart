import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/shell_assistant_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/composer/composer_overlays.dart';
import 'package:polyglot/ui/features/composer/markdown_text_controller.dart';
import 'package:polyglot/ui/features/transcript/ansi_text.dart';

/// Fake [ProcessRunner] simulating both one-shot `git` invocations and the
/// persistent NUL-delimited headless `zsh` highlight bridge.
final class _FakeShellProcessRunner implements ProcessRunner {
  _FakeShellProcessRunner({
    this.gitBranchesStdout = '',
    this.gitStatusStdout = '',
    this.bridgeHasHighlighter = true,
    this.bridgeAliases = const <String, String>{},
    this.bridgeFunctions = const <String>{},
    this.bridgeStartupDelay = Duration.zero,
    this.highlightResponder,
  });

  final String gitBranchesStdout;
  final String gitStatusStdout;
  final bool bridgeHasHighlighter;
  final Map<String, String> bridgeAliases;
  final Set<String> bridgeFunctions;
  final Duration bridgeStartupDelay;
  final List<String> Function(String buffer, String? cwd)? highlightResponder;

  int startCalls = 0;
  String? lastCwdSent;
  bool bridgeKilled = false;
  final List<(String exe, List<String> args)> startedCommands =
      <(String, List<String>)>[];

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async {
    if (executable == 'git' && arguments.isNotEmpty) {
      if (arguments.first == 'for-each-ref') {
        return CommandOutput(
          exitCode: 0,
          stdout: gitBranchesStdout,
          stderr: '',
        );
      }
      if (arguments.first == 'status') {
        return CommandOutput(
          exitCode: 0,
          stdout: gitStatusStdout,
          stderr: '',
        );
      }
    }
    return const CommandOutput(exitCode: 1, stdout: '', stderr: '');
  }

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => null;

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    startCalls++;
    startedCommands.add((executable, List<String>.unmodifiable(arguments)));
    final proc = _FakeZshBridgeProcess(
      hasHighlighter: bridgeHasHighlighter,
      aliases: bridgeAliases,
      functions: bridgeFunctions,
      startupDelay: bridgeStartupDelay,
      highlightResponder: highlightResponder,
      onCwd: (cwd) => lastCwdSent = cwd,
      onKill: () => bridgeKilled = true,
    );
    return proc;
  }
}

final class _FakeZshBridgeProcess implements ManagedProcess {
  _FakeZshBridgeProcess({
    required this.hasHighlighter,
    required this.aliases,
    required this.functions,
    this.startupDelay = Duration.zero,
    required this.highlightResponder,
    required this.onCwd,
    required this.onKill,
  }) {
    _stdinController.stream.listen(_onStdinBytes);
    if (startupDelay > Duration.zero) {
      Timer(startupDelay, _emitStartup);
    } else {
      scheduleMicrotask(_emitStartup);
    }
  }

  final bool hasHighlighter;
  final Map<String, String> aliases;
  final Set<String> functions;
  final Duration startupDelay;
  final List<String> Function(String buffer, String? cwd)? highlightResponder;
  final ValueChanged<String> onCwd;
  final VoidCallback onKill;

  final StreamController<List<int>> _stdoutController =
      StreamController<List<int>>();
  final StreamController<List<int>> _stderrController =
      StreamController<List<int>>();
  final StreamController<List<int>> _stdinController =
      StreamController<List<int>>();
  final Completer<int> _exitCompleter = Completer<int>();
  late final IOSink _stdinSink = IOSink(_stdinController.sink);

  final List<int> _buffer = <int>[];
  String? _cwd;

  void _emitLine(String line) {
    if (!_stdoutController.isClosed) {
      _stdoutController.add(utf8.encode('$line\n'));
    }
  }

  void _emitStartup() {
    _emitLine('__POLYGLOT_INDEX_BEGIN__');
    for (final entry in aliases.entries) {
      _emitLine('A\t${entry.key}\t${entry.value}');
    }
    for (final fn in functions) {
      _emitLine('F\t$fn');
    }
    _emitLine('B\techo');
    _emitLine('__POLYGLOT_INDEX_END__');
    _emitLine('__POLYGLOT_READY__:${hasHighlighter ? 1 : 0}');
    if (!hasHighlighter) {
      _finish(0);
    }
  }

  void _onStdinBytes(List<int> chunk) {
    for (final byte in chunk) {
      if (byte == 0) {
        final msg = utf8.decode(_buffer, allowMalformed: true);
        _buffer.clear();
        _handleMessage(msg);
      } else {
        _buffer.add(byte);
      }
    }
  }

  void _handleMessage(String msg) {
    if (msg == 'Q') {
      _finish(0);
      return;
    }
    if (msg.startsWith('C\t')) {
      _cwd = msg.substring(2);
      onCwd(_cwd!);
      return;
    }
    if (msg.startsWith('H\t')) {
      final rest = msg.substring(2);
      final tab = rest.indexOf('\t');
      if (tab < 0) return;
      final seq = rest.substring(0, tab);
      final buf = rest.substring(tab + 1);
      final lines =
          highlightResponder?.call(buf, _cwd) ?? const <String>[];
      _emitLine('__POLYGLOT_H_BEGIN__ $seq');
      for (final line in lines) {
        _emitLine(line);
      }
      _emitLine('__POLYGLOT_H_END__ $seq');
    }
  }

  void _finish(int code) {
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(code);
    }
    if (!_stdoutController.isClosed) {
      unawaited(_stdoutController.close());
    }
    if (!_stderrController.isClosed) {
      unawaited(_stderrController.close());
    }
  }

  @override
  int get pid => 99999;

  @override
  IOSink get stdin => _stdinSink;

  @override
  Stream<List<int>> get stdout => _stdoutController.stream;

  @override
  Stream<List<int>> get stderr => _stderrController.stream;

  @override
  Future<int> get exitCode => _exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    onKill();
    _finish(0);
    return true;
  }
}

void main() {
  group('ShellHighlightSpan.parseZshRegionHighlight', () {
    test('parses colors, bold/underline, overlaps, memo, and none resets', () {
      const text = "echo 'hello' | badcmd";
      final spans = ShellHighlightSpan.parseZshRegionHighlight(text, const [
        '0 4 fg=green memo=zsh-syntax-highlighting',
        '5 12 fg=yellow',
        '15 21 fg=red,bold',
        '15 18 underline',
        '18 21 none',
      ]);

      expect(spans, hasLength(3));
      expect(spans[0], const ShellHighlightSpan(start: 0, end: 4, fg: 'green'));
      expect(spans[1], const ShellHighlightSpan(start: 5, end: 12, fg: 'yellow'));
      expect(
        spans[2],
        const ShellHighlightSpan(
          start: 15,
          end: 18,
          fg: 'red',
          bold: true,
          underline: true,
        ),
      );
      // Last range 18..21 was reset to `none` so it is omitted cleanly.
    });

    test('maps zsh code-point indices accurately onto Dart UTF-16 offsets with emojis', () {
      // 'echo 🚀 hi' -> code points: e(0)c(1)h(2)o(3) (4)🚀(5) (6)h(7)i(8)
      // UTF-16 offsets: 🚀 occupies 5..7 (surrogate pair), 'hi' occupies 8..10.
      const text = 'echo 🚀 hi';
      final spans = ShellHighlightSpan.parseZshRegionHighlight(text, const [
        '0 4 fg=green',
        '5 6 fg=yellow',
        '7 9 fg=cyan',
      ]);

      expect(spans, hasLength(3));
      expect(text.substring(spans[0].start, spans[0].end), 'echo');
      expect(text.substring(spans[1].start, spans[1].end), '🚀');
      expect(text.substring(spans[2].start, spans[2].end), 'hi');
    });
  });

  group('MarkdownTextEditingController shell highlight mode', () {
    testWidgets(
      'renders plain monospace with zero Markdown formatting when no plugin spans exist, and exact 1:1 spans when provided',
      (tester) async {
        final ctrl = MarkdownTextEditingController(
          text: 'echo **not-bold** | bad',
        );
        addTearDown(ctrl.dispose);

        late TextSpan built;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Builder(
              builder: (context) {
                built = ctrl.buildTextSpan(
                  context: context,
                  style: PolyglotTypography.mono(context.colors.textPrimary),
                  withComposing: false,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        // Normal Markdown mode produces multiple styled spans for `**not-bold**`.
        expect((built.children?.length ?? 0), greaterThan(1));

        // Shell mode with NO spans: single plain monospace span (zero fake highlighting).
        ctrl.setShellHighlight(active: true);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Builder(
              builder: (context) {
                built = ctrl.buildTextSpan(
                  context: context,
                  style: PolyglotTypography.mono(context.colors.textPrimary),
                  withComposing: false,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(built.toPlainText(), ctrl.text);
        expect(built.children, hasLength(1));

        // Shell mode WITH real plugin spans preserves 1:1 text and applies colors.
        ctrl.setShellHighlight(
          active: true,
          text: ctrl.text,
          spans: const [
            ShellHighlightSpan(start: 0, end: 4, fg: 'green'),
            ShellHighlightSpan(start: 20, end: 23, fg: 'red', bold: true),
          ],
        );
        late PolyglotColors darkColors;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Builder(
              builder: (context) {
                darkColors = context.colors;
                built = ctrl.buildTextSpan(
                  context: context,
                  style: PolyglotTypography.mono(context.colors.textPrimary),
                  withComposing: false,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(built.toPlainText(), ctrl.text);
        final children = built.children!.cast<TextSpan>();
        expect(children.first.text, 'echo');
        expect(children.first.style?.color, darkColors.statusOk);
        expect(children.last.text, 'bad');
        expect(children.last.style?.color, darkColors.statusDanger);
        expect(children.last.style?.fontWeight, FontWeight.w600);
      },
    );

    test(
      'projectShellSpans preserves prefix, stretches inside quotes/tokens, shifts suffix, and avoids white flicker across edits',
      () {
        // 1. Typing space + args after `git` keeps `git` green without flashing.
        final afterSpace = MarkdownTextEditingController.projectShellSpans(
          oldText: 'git',
          newText: 'git ',
          oldSpans: const [ShellHighlightSpan(start: 0, end: 3, fg: 'green')],
        );
        expect(afterSpace, const [
          ShellHighlightSpan(start: 0, end: 3, fg: 'green'),
        ]);

        final afterArgs = MarkdownTextEditingController.projectShellSpans(
          oldText: 'git status',
          newText: 'git status --short',
          oldSpans: const [ShellHighlightSpan(start: 0, end: 3, fg: 'green')],
        );
        expect(afterArgs, const [
          ShellHighlightSpan(start: 0, end: 3, fg: 'green'),
        ]);

        // 2. Typing non-whitespace extends touching token smoothly until zsh replies.
        final typingToken = MarkdownTextEditingController.projectShellSpans(
          oldText: 'gi',
          newText: 'git',
          oldSpans: const [
            ShellHighlightSpan(start: 0, end: 2, fg: 'red', bold: true),
          ],
        );
        expect(typingToken, const [
          ShellHighlightSpan(start: 0, end: 3, fg: 'red', bold: true),
        ]);

        // 3. Editing inside a quoted string stretches the string span cleanly.
        final insideQuote = MarkdownTextEditingController.projectShellSpans(
          oldText: "echo 'hi'",
          newText: "echo 'hi there'",
          oldSpans: const [
            ShellHighlightSpan(start: 0, end: 4, fg: 'green'),
            ShellHighlightSpan(start: 5, end: 9, fg: 'yellow'),
          ],
        );
        expect(insideQuote, const [
          ShellHighlightSpan(start: 0, end: 4, fg: 'green'),
          ShellHighlightSpan(start: 5, end: 15, fg: 'yellow'),
        ]);

        // 4. Inserting a flag before a highlighted path shifts the suffix span.
        final insertMiddle = MarkdownTextEditingController.projectShellSpans(
          oldText: 'ls README.md',
          newText: 'ls -la README.md',
          oldSpans: const [
            ShellHighlightSpan(start: 0, end: 2, fg: 'green'),
            ShellHighlightSpan(start: 3, end: 12, underline: true),
          ],
        );
        expect(insertMiddle, const [
          ShellHighlightSpan(start: 0, end: 2, fg: 'green'),
          ShellHighlightSpan(start: 7, end: 16, underline: true),
        ]);
      },
    );
  });

  group('ShellAssistantService command analysis & bridge protocol', () {
    test('extractCommandPositionWords and needsRcForCommand handle pipelines & wrappers', () {
      expect(
        ShellAssistantService.extractCommandPositionWords(
          "FOO=1 sudo ll | grep 'foo;bar' && my_helper --flag; echo done",
        ),
        const ['ll', 'grep', 'my_helper', 'echo'],
      );

      final service = ShellAssistantService(
        enableZshBridge: false,
        isWindowsOverride: false,
        initialIndex: const ShellCommandIndex(
          aliases: {'ll': 'ls -lh'},
          functions: {'my_helper'},
        ),
      );
      addTearDown(service.dispose);

      expect(service.needsRcForCommand('git status'), isFalse);
      expect(service.needsRcForCommand('ll -a'), isTrue);
      expect(service.needsRcForCommand('echo hi | my_helper'), isTrue);
      expect(
        ShellAssistantService.buildZshRcCommand("ll 'a b'"),
        contains("eval -- 'll '\\''a b'\\'''"),
      );
    });

    test('zsh bridge READY:0 cleanly disables syntax highlighting and kills helper', () async {
      final runner = _FakeShellProcessRunner(
        bridgeHasHighlighter: false,
        bridgeAliases: const {'gs': 'git status'},
      );
      final service = ShellAssistantService(
        processRunner: runner,
        enableZshBridge: true,
        isWindowsOverride: false,
        zshExecutableOverride: '/bin/zsh',
        environmentOverride: const {'PATH': ''},
      );
      addTearDown(service.dispose);

      await service.ensureReady();
      expect(service.hasSyntaxHighlighter, isFalse);
      expect(service.index.aliases['gs'], 'git status');
      expect(runner.bridgeKilled, isTrue);

      final spans = await service.highlight('git status');
      expect(spans, isEmpty);
    });

    test('zsh bridge READY:1 loads .zshrc index and queries real region_highlight', () async {
      final tempDir = await Directory.systemTemp.createTemp('polyglot_zsh_bridge_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });

      final runner = _FakeShellProcessRunner(
        bridgeHasHighlighter: true,
        bridgeAliases: const {'ll': 'ls -lh'},
        bridgeFunctions: const {'mkcd'},
        highlightResponder: (buf, cwd) {
          if (buf == 'll README.md') {
            return const ['0 2 fg=green', '3 12 underline'];
          }
          return const <String>[];
        },
      );
      final service = ShellAssistantService(
        processRunner: runner,
        enableZshBridge: true,
        isWindowsOverride: false,
        zshExecutableOverride: '/bin/zsh',
        environmentOverride: const {'PATH': ''},
      );
      addTearDown(service.dispose);

      final spans = await service.highlight('ll README.md', cwd: tempDir.path);
      expect(service.hasSyntaxHighlighter, isTrue);
      expect(service.needsRcForCommand('ll'), isTrue);
      expect(service.needsRcForCommand('mkcd foo'), isTrue);
      expect(runner.lastCwdSent, tempDir.path);
      expect(spans, const [
        ShellHighlightSpan(start: 0, end: 2, fg: 'green'),
        ShellHighlightSpan(start: 3, end: 12, underline: true),
      ]);
    });

    test(
      'SessionController.runLocalShellCommand sources ~/.zshrc via eval only when command uses a discovered alias or function',
      () async {
        final runner = _FakeShellProcessRunner(bridgeHasHighlighter: false);
        final assistant = ShellAssistantService(
          enableZshBridge: false,
          isWindowsOverride: false,
          initialIndex: const ShellCommandIndex(
            aliases: {'ll': 'ls -lh'},
            functions: {'mkcd'},
          ),
        );
        final bus = AgentStateEventBus();
        final controller = SessionController(
          id: 'shell-rc-test',
          profile: AgentPresets.agy(),
          workspacePath: Directory.current.path,
          eventBus: bus,
          connectAgent: ({
            required profile,
            required workingDirectory,
            executableOverride,
            onPermissionRequest,
          }) => throw UnimplementedError(),
          processRunner: runner,
          shellAssistant: assistant,
        );
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          await bus.dispose();
          assistant.dispose();
        });

        await controller.runLocalShellCommand('echo hi', sharedWithAgent: true);
        await controller.runLocalShellCommand('ll -a', sharedWithAgent: false);

        expect(runner.startedCommands, hasLength(2));
        expect(runner.startedCommands[0].$2.last, 'echo hi');
        final envShell = Platform.environment['SHELL'] ?? '';
        if (p.basename(envShell).toLowerCase() == 'zsh') {
          expect(
            runner.startedCommands[1].$2.last,
            ShellAssistantService.buildZshRcCommand('ll -a'),
          );
        }
      },
      skip: Platform.isWindows,
    );

    test(
      'SessionController.runLocalShellCommand awaits cold zsh bridge startup before evaluating aliases like kl',
      () async {
        final bridgeRunner = _FakeShellProcessRunner(
          bridgeHasHighlighter: false,
          bridgeAliases: const {'kl': 'kubectl logs'},
          bridgeStartupDelay: const Duration(milliseconds: 60),
        );
        final execRunner = _FakeShellProcessRunner(bridgeHasHighlighter: false);
        final assistant = ShellAssistantService(
          processRunner: bridgeRunner,
          enableZshBridge: true,
          isWindowsOverride: false,
          zshExecutableOverride: '/bin/zsh',
          environmentOverride: const {'PATH': ''},
        );
        final bus = AgentStateEventBus();
        final controller = SessionController(
          id: 'shell-cold-alias-test',
          profile: AgentPresets.agy(),
          workspacePath: Directory.current.path,
          eventBus: bus,
          connectAgent: ({
            required profile,
            required workingDirectory,
            executableOverride,
            onPermissionRequest,
          }) => throw UnimplementedError(),
          processRunner: execRunner,
          shellAssistant: assistant,
        );
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          await bus.dispose();
          assistant.dispose();
        });

        // Do NOT call assistant.ensureReady() beforehand: runLocalShellCommand
        // must wait for cold startup so `kl` is discovered and wrapped with rc.
        await controller.runLocalShellCommand('kl', sharedWithAgent: true);

        expect(execRunner.startedCommands, hasLength(1));
        final envShell = Platform.environment['SHELL'] ?? '';
        if (p.basename(envShell).toLowerCase() == 'zsh') {
          expect(
            execRunner.startedCommands.first.$2.last,
            ShellAssistantService.buildZshRcCommand('kl'),
          );
        }
      },
      skip: Platform.isWindows,
    );
  });

  group('AnsiText rendering & LocalShellEntry ANSI stripping', () {
    testWidgets(
      'renders 16-color, 256-color, and 24-bit truecolor SGR while stripping non-SGR CSI/OSC sequences',
      (tester) async {
        const raw =
            '\x1B[?1049h\x1B]11;?\x07\x1B[2;1H'
            '\x1B[32mPASS\x1B[0m '
            '\x1B[38;5;81m<Enter>\x1B[m '
            '\x1B[38;2;255;128;0morange\x1B[0m';

        late PolyglotColors darkColors;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  darkColors = context.colors;
                  return const AnsiText(data: raw, selectable: false);
                },
              ),
            ),
          ),
        );

        final rich = tester.widget<Text>(find.byType(Text));
        final rootSpan = rich.textSpan! as TextSpan;
        expect(rootSpan.toPlainText(), 'PASS <Enter> orange');
        final children = rootSpan.children!.cast<TextSpan>();
        expect(
          children.any(
            (s) => s.text == 'PASS' && s.style?.color == darkColors.statusOk,
          ),
          isTrue,
        );
        expect(
          children.any(
            (s) =>
                s.text == '<Enter>' &&
                s.style?.color == const Color.fromARGB(255, 95, 215, 255),
          ),
          isTrue,
        );
        expect(
          children.any(
            (s) =>
                s.text == 'orange' &&
                s.style?.color == const Color.fromARGB(255, 255, 128, 0),
          ),
          isTrue,
        );

        expect(AnsiText.stripAllAnsi(raw), 'PASS <Enter> orange');

        final shellEntry = LocalShellEntry(
          id: 'sh-ansi-1',
          timestamp: DateTime(2026, 12, 8),
          command: 'vim',
          workingDirectory: '/tmp',
          stdout: raw,
          stderr: '\x1B[31mVim: Warning\x1B[0m',
          exitCode: 0,
        );
        final xml = shellEntry.formatForAgentContext();
        expect(xml, contains('PASS <Enter> orange'));
        expect(xml, contains('Vim: Warning'));
        expect(xml, isNot(contains('\x1B')));
      },
    );
  });

  group('ShellAssistantService cross-platform Tab completion', () {
    test('ranks aliases > functions > commands and computes LCP', () async {
      final service = ShellAssistantService(
        enableZshBridge: false,
        isWindowsOverride: false,
        environmentOverride: const {'PATH': ''},
        initialIndex: const ShellCommandIndex(
          aliases: {'gs': 'git status'},
          functions: {'gshow'},
          pathExecutables: {'git', 'grep'},
        ),
      );
      addTearDown(service.dispose);

      final res = await service.complete('g', cursorOffset: 1);
      expect(res.replaceStart, 0);
      expect(res.replaceEnd, 1);
      expect(res.items.map((e) => e.label).toList(), ['gs', 'gshow', 'git', 'grep']);
      expect(res.items.first.kind, ShellCompletionKind.alias);
      expect(res.items.first.detail, 'git status');
      expect(res.commonPrefix, 'g');

      // Empty prefix ranks standard lowercase commands ahead of macOS CamelCase/numeric utilities.
      final serviceMixed = ShellAssistantService(
        enableZshBridge: false,
        isWindowsOverride: false,
        environmentOverride: const {'PATH': ''},
        initialIndex: const ShellCommandIndex(
          pathExecutables: {
            '2to3-3.12',
            'AssetCacheLocatorUtil',
            'BTLEServer',
            'git',
            'awk',
          },
        ),
      );
      addTearDown(serviceMixed.dispose);
      final emptyRes = await serviceMixed.complete('', cursorOffset: 0);
      final labels = emptyRes.items.map((e) => e.label).toList();
      expect(labels.indexOf('awk'), lessThan(labels.indexOf('AssetCacheLocatorUtil')));
      expect(labels.indexOf('git'), lessThan(labels.indexOf('2to3-3.12')));
    });

    test('completes workspace directories, files, space escaping, git branches, git status files, and npm scripts', () async {
      final tempDir = await Directory.systemTemp.createTemp('polyglot_tab_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });

      await Directory(p.join(tempDir.path, 'src')).create();
      await File(p.join(tempDir.path, 'src', 'main.dart')).writeAsString('');
      await File(p.join(tempDir.path, 'my report.txt')).writeAsString('');
      await File(p.join(tempDir.path, 'package.json')).writeAsString(
        jsonEncode({
          'scripts': {'build': 'vite build', 'build:web': 'vite build --web'},
        }),
      );

      final runner = _FakeShellProcessRunner(
        gitBranchesStdout: 'main\nfeat/shell-tab\norigin/main\n',
        gitStatusStdout: ' M src/main.dart\n?? notes.md\n',
      );
      final unixService = ShellAssistantService(
        processRunner: runner,
        enableZshBridge: false,
        isWindowsOverride: false,
        environmentOverride: const {'PATH': ''},
      );
      addTearDown(unixService.dispose);

      // 1. Directory completion appends `/` and does NOT append trailing space.
      final dirRes = await unixService.complete(
        'ls sr',
        cursorOffset: 5,
        cwd: tempDir.path,
      );
      expect(dirRes.items, hasLength(1));
      expect(dirRes.items.first.value, 'src/');
      expect(dirRes.items.first.kind, ShellCompletionKind.directory);
      expect(dirRes.items.first.appendSpaceOnComplete, isFalse);

      // 2. Unix escapes spaces with `\ `.
      final spaceUnix = await unixService.complete(
        'cat my',
        cursorOffset: 6,
        cwd: tempDir.path,
      );
      expect(spaceUnix.items.first.value, r'my\ report.txt');
      expect(spaceUnix.items.first.appendSpaceOnComplete, isTrue);

      // 3. Git branch completion.
      final gitBranchRes = await unixService.complete(
        'git checkout fe',
        cursorOffset: 15,
        cwd: tempDir.path,
      );
      expect(gitBranchRes.items.first.value, 'feat/shell-tab');
      expect(gitBranchRes.items.first.kind, ShellCompletionKind.branch);

      // 4. Git changed file completion (`git add`).
      final gitAddRes = await unixService.complete(
        'git add no',
        cursorOffset: 10,
        cwd: tempDir.path,
      );
      expect(gitAddRes.items.first.value, 'notes.md');
      expect(gitAddRes.items.first.detail, 'git ??');

      // 5. package.json script completion (`npm run`) + LCP calculation.
      final npmRes = await unixService.complete(
        'npm run bu',
        cursorOffset: 10,
        cwd: tempDir.path,
      );
      expect(npmRes.items.map((e) => e.value).toList(), ['build', 'build:web']);
      expect(npmRes.commonPrefix, 'build');
      expect(npmRes.items.first.kind, ShellCompletionKind.script);

      // 6. Windows PATH + PATHEXT stripping & space quoting (`"..."`).
      final winBinDir = await Directory(p.join(tempDir.path, 'winbin')).create();
      await File(p.join(winBinDir.path, 'flutter.bat')).writeAsString('');
      await File(p.join(winBinDir.path, 'rg.exe')).writeAsString('');
      await File(p.join(winBinDir.path, 'readme.txt')).writeAsString('');
      final winService = ShellAssistantService(
        enableZshBridge: false,
        isWindowsOverride: true,
        environmentOverride: {
          'PATH': winBinDir.path,
          'PATHEXT': '.EXE;.BAT;.CMD',
        },
      );
      addTearDown(winService.dispose);

      final winCmds = await winService.complete('fl', cursorOffset: 2);
      expect(winCmds.items.map((e) => e.value), contains('flutter'));
      final winSpace = await winService.complete(
        'type my',
        cursorOffset: 7,
        cwd: tempDir.path,
      );
      expect(winSpace.items.first.value, '"my report.txt"');
      final winBuiltin = await winService.complete('findst', cursorOffset: 6);
      expect(winBuiltin.items.first.value, 'findstr');
    });
  });

  group('ComposerBar shell Tab completion & live highlighting widget flow', () {
    testWidgets(
      'Tab single-match completes inline; multi-match expands LCP, shows ShellCompletionPopover, and accepts on Enter without losing focus',
      (tester) async {
        final ctrl = MarkdownTextEditingController();
        final focusNode = FocusNode();
        final runner = _FakeShellProcessRunner(
          bridgeHasHighlighter: true,
          bridgeAliases: const {'git-st': 'git status', 'git-sw': 'git switch'},
          highlightResponder: (buf, _) =>
              buf.startsWith('git') ? const ['0 3 fg=green'] : const [],
        );
        final assistant = ShellAssistantService(
          processRunner: runner,
          enableZshBridge: true,
          isWindowsOverride: false,
          zshExecutableOverride: '/bin/zsh',
          environmentOverride: const {'PATH': ''},
          initialIndex: const ShellCommandIndex(
            pathExecutables: {'python3'},
          ),
        );
        addTearDown(ctrl.dispose);
        addTearDown(focusNode.dispose);
        addTearDown(assistant.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 680,
                  child: ComposerBar(
                    controller: ctrl,
                    focusNode: focusNode,
                    heroMode: false,
                    agentId: 'agy',
                    agentName: 'Antigravity',
                    providerKind: AgentProviderKind.antigravity,
                    isAgentReady: true,
                    isBusy: false,
                    workspacePath: '',
                    recentWorkspaces: const [],
                    onSubmit: (_, _) {},
                    onStop: () {},
                    onRunShellCommand: (_, {required sharedWithAgent}) {},
                    shellAssistant: assistant,
                  ),
                ),
              ),
            ),
          ),
        );

        final tfFinder = find.byType(TextField);
        await tester.tap(tfFinder);
        await tester.pump();

        // Enter `!` shell mode.
        await tester.enterText(tfFinder, '!');
        await tester.pumpAndSettle();
        expect(find.text('! Shell'), findsOneWidget);
        expect(ctrl.isShellModeActive, isTrue);

        // Single-match Tab completion (`py` -> `python3 `).
        await tester.enterText(tfFinder, 'py');
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'python3 ');
        expect(focusNode.hasFocus, isTrue);
        expect(find.byType(ShellCompletionPopover), findsNothing);

        // Multi-match Tab completion (`git` -> expands LCP `git-s`, opens popover).
        await tester.enterText(tfFinder, 'git');
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'git-s');
        expect(find.byType(ShellCompletionPopover), findsOneWidget);
        expect(find.text('git-st'), findsOneWidget);
        expect(find.text('git-sw'), findsOneWidget);

        // Verify trailing kind pill stays compact (never vertically stretched to row height).
        final aliasPillFinder = find.ancestor(
          of: find.text('alias').first,
          matching: find.byType(Container),
        );
        final pillSize = tester.getSize(aliasPillFinder.first);
        expect(pillSize.height, lessThanOrEqualTo(22.0));

        // ArrowDown + Enter picks `git-sw ` without losing focus.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'git-sw ');
        expect(find.byType(ShellCompletionPopover), findsNothing);
        expect(focusNode.hasFocus, isTrue);

        // First Esc closes popover (if open); Esc on no popover exits shell mode.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('! Shell'), findsNothing);
        expect(ctrl.isShellModeActive, isFalse);
      },
    );
  });

  group('Live host zsh bridge smoke test (Unix only)', () {
    test(
      'connects cleanly to host /bin/zsh and either returns real plugin highlights or cleanly reports READY:0',
      () async {
        final service = ShellAssistantService(enableZshBridge: true);
        addTearDown(service.dispose);

        await service.ensureReady();
        if (service.hasSyntaxHighlighter) {
          final spans = await service.highlight(
            'git status | nonexistent_polyglot_cmd_999',
            cwd: Directory.current.path,
          );
          expect(spans, isNotEmpty);
          expect(spans.any((s) => s.start == 0 && s.end == 3), isTrue);
        } else {
          final spans = await service.highlight('git status');
          expect(spans, isEmpty);
        }
      },
      skip: Platform.isWindows || !File('/bin/zsh').existsSync(),
    );
  });
}
