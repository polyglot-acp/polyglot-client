// Opt-in live per-agent ACP smoke-test runner (M4-A).
//
// Usage (run from `packages/acp` or with `--packages=packages/acp/.dart_tool/package_config.json`):
//   dart run --packages=packages/acp/.dart_tool/package_config.json scripts/smoke_acp.dart --agent agy
//   dart run --packages=packages/acp/.dart_tool/package_config.json scripts/smoke_acp.dart --agent all --cwd .
//
// Exercises the real ACP lifecycle per installed CLI:
//   1. `initialize` (protocolVersion, agentInfo, capabilities)
//   2. `session/new` (sessionId, configOptions, models)
//   3. `session/prompt` ("Reply with exactly: POLYGLOT_SMOKE_OK") + streaming chunks
//   4. `session/resume` or `session/load` check when advertised by the agent
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';

final class _AgentSpec {
  const _AgentSpec({
    required this.id,
    required this.name,
    required this.command,
    required this.args,
    this.clientMeta,
  });

  final String id;
  final String name;
  final String command;
  final List<String> args;
  final Map<String, Object?>? clientMeta;
}

const List<_AgentSpec> _builtInSpecs = <_AgentSpec>[
  _AgentSpec(
    id: 'agy',
    name: 'Antigravity',
    command: 'agy',
    args: <String>['acp'],
  ),
  _AgentSpec(
    id: 'codex',
    name: 'Codex',
    command: 'npx',
    args: <String>['-y', '@agentclientprotocol/codex-acp'],
    clientMeta: <String, Object?>{
      'terminal_output': true,
      'terminal_output_delta': true,
      'jetbrains': <String, Object?>{'air': <String, Object?>{}},
    },
  ),
  _AgentSpec(
    id: 'grok',
    name: 'Grok',
    command: 'grok',
    args: <String>['agent', 'stdio'],
  ),
];

Future<void> main(List<String> args) async {
  var target = 'all';
  var cwd = Directory.current.path;
  var skipPrompt = false;

  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--agent' when i + 1 < args.length:
        target = args[++i].trim().toLowerCase();
      case '--cwd' when i + 1 < args.length:
        cwd = Directory(args[++i]).absolute.path;
      case '--handshake-only':
        skipPrompt = true;
      case '--help' || '-h':
        _printUsage();
        return;
    }
  }

  final specs = target == 'all'
      ? _builtInSpecs
      : _builtInSpecs.where((s) => s.id == target).toList(growable: false);
  if (specs.isEmpty) {
    stderr.writeln('Unknown --agent "$target". Expected: agy, codex, grok, all.');
    exitCode = 2;
    return;
  }

  stdout.writeln('Polyglot Live ACP Smoke Runner (cwd: $cwd)');
  stdout.writeln('=' * 68);

  var failures = 0;
  for (final spec in specs) {
    final ok = await _runSmoke(spec, cwd: cwd, skipPrompt: skipPrompt);
    if (!ok) failures++;
  }

  stdout.writeln('=' * 68);
  if (failures > 0) {
    stderr.writeln('Smoke finished with $failures failure(s).');
    exitCode = 1;
  } else {
    stdout.writeln('All ${specs.length} agent smoke check(s) passed.');
  }
}

void _printUsage() {
  stdout.writeln('''
Polyglot Live ACP Smoke Runner
  --agent <agy|codex|grok|all>   Agent(s) to probe (default: all)
  --cwd <path>                   Working directory for session/new (default: .)
  --handshake-only               Verify initialize + session/new without spending tokens
''');
}

Future<bool> _runSmoke(
  _AgentSpec spec, {
  required String cwd,
  required bool skipPrompt,
}) async {
  final sw = Stopwatch()..start();
  stdout.writeln('\n[${spec.name} (${spec.id})] Launching: ${spec.command} ${spec.args.join(' ')}');

  Process? process;
  AcpClient? client;
  final stderrLines = <String>[];

  try {
    process = await Process.start(
      spec.command,
      spec.args,
      workingDirectory: cwd,
      runInShell: Platform.isWindows,
    );
    final stderrSub = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (stderrLines.length < 20) stderrLines.add(line);
        });

    client = AcpClient.fromByteStreams(
      incomingBytes: process.stdout,
      outgoingSink: process.stdin,
      onPermissionRequest: (_) async => const PermissionCancelled(),
      onElicitationRequest: (_) async => const ElicitationResponse.cancel(),
    );

    final init = await client
        .initialize(
          clientInfo: const ClientInfo(
            name: 'polyglot-smoke',
            version: '0.3.0',
            title: 'Polyglot Smoke Runner',
          ),
          clientCapabilities: ClientCapabilities(
            elicitation: const ElicitationCapabilities(form: true, url: true),
            meta: spec.clientMeta,
          ),
        )
        .timeout(const Duration(seconds: 25));

    final caps = init.agentCapabilities;
    stdout.writeln(
      '  ✓ initialize (${sw.elapsedMilliseconds}ms): '
      '${init.agentInfo?.name ?? spec.name} ${init.agentInfo?.version ?? ''} '
      '[resume=${caps.sessionCapabilities.resume}, load=${caps.loadSession || caps.sessionCapabilities.load}, '
      'image=${caps.promptCapabilities.image}]',
    );

    final created = await client
        .newSession(cwd: cwd)
        .timeout(const Duration(seconds: 25));
    stdout.writeln(
      '  ✓ session/new (${sw.elapsedMilliseconds}ms): '
      'id=${created.sessionId} (${created.configOptions.length} configOptions)',
    );

    if (!skipPrompt) {
      final streamed = StringBuffer();
      var updateCount = 0;
      final sub = client.updates.listen((ev) {
        updateCount++;
        final u = ev.update;
        if (u is AgentMessageChunkUpdate && u.content is TextContent) {
          streamed.write((u.content as TextContent).text);
        }
      });

      final promptRes = await client
          .prompt(
            sessionId: created.sessionId,
            prompt: const <ContentBlock>[
              TextContent('Reply with exactly: POLYGLOT_SMOKE_OK'),
            ],
          )
          .timeout(const Duration(seconds: 60));
      await sub.cancel();

      final reply = streamed.toString().trim().replaceAll(RegExp(r'\s+'), ' ');
      final preview = reply.length > 80 ? '${reply.substring(0, 77)}...' : reply;
      stdout.writeln(
        '  ✓ session/prompt (${sw.elapsedMilliseconds}ms): '
        'stop=${promptRes.stopReason.wireValue}, updates=$updateCount, reply="$preview"',
      );

      // Verify Tier-2 resume/load if advertised by this agent.
      if (caps.sessionCapabilities.resume) {
        await client
            .resumeSession(sessionId: created.sessionId, cwd: cwd)
            .timeout(const Duration(seconds: 20));
        stdout.writeln('  ✓ session/resume succeeded');
      } else if (caps.loadSession || caps.sessionCapabilities.load) {
        await client
            .loadSession(sessionId: created.sessionId, cwd: cwd)
            .timeout(const Duration(seconds: 20));
        stdout.writeln('  ✓ session/load succeeded');
      }
    }

    await stderrSub.cancel();
    return true;
  } catch (error) {
    stderr.writeln('  ✗ FAILED after ${sw.elapsedMilliseconds}ms: $error');
    if (stderrLines.isNotEmpty) {
      stderr.writeln('    stderr tail: ${stderrLines.take(5).join(' | ')}');
    }
    return false;
  } finally {
    try {
      await client?.close();
    } catch (_) {}
    process?.kill();
  }
}
