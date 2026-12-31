import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/transcript/widgets/host_turn_capsule.dart';
import 'package:polyglot/ui/features/transcript/widgets/transcript_entry_primitives.dart';

void main() {
  testWidgets(
    'HostTurnCapsule renders one collapsed pill and expands/collapses underlying entries',
    (tester) async {
      final now = DateTime.utc(2026, 12, 31, 17, 30);
      final meta = HostTurnMeta.hostPill(
        label: 'Distilled 2 knowledge cards',
        icon: 'sparkle',
        hostTurnId: 'ht-1',
      );
      final entries = <TranscriptEntry>[
        UserPromptEntry(
          id: 'u-ht-1',
          timestamp: now,
          text: 'Distill durable insights.',
          turnMeta: meta,
        ),
        ToolCallEntry(
          id: 'tc-ht-1',
          timestamp: now,
          toolCallId: 'tc-1',
          title: 'polyglot_kb_crystallize',
          status: ToolCallStatus.completed,
          turnMeta: meta,
        ),
        AssistantMessageEntry(
          id: 'a-ht-1',
          timestamp: now,
          text: 'Crystallized 2 cards.',
          isStreaming: false,
          turnMeta: meta,
        ),
      ];
      final group = HostTurnGroupDisplayRow(
        hostTurnId: 'ht-1',
        turnMeta: meta,
        entries: entries,
        firstEntryIndex: 4,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: HostTurnCapsule(
              group: group,
              buildEntry: (entry, idx) => Text('child:$idx:${entry.id}'),
            ),
          ),
        ),
      );

      expect(find.text('Distilled 2 knowledge cards'), findsOneWidget);
      expect(find.text('3 steps'), findsOneWidget);
      expect(find.text('child:4:u-ht-1'), findsNothing);

      // Expand
      await tester.tap(find.byKey(const ValueKey<String>('host-turn-toggle-ht-1')));
      await tester.pumpAndSettle();
      expect(find.text('child:4:u-ht-1'), findsOneWidget);
      expect(find.text('child:5:tc-ht-1'), findsOneWidget);
      expect(find.text('child:6:a-ht-1'), findsOneWidget);

      // Collapse
      await tester.tap(find.byKey(const ValueKey<String>('host-turn-toggle-ht-1')));
      await tester.pumpAndSettle();
      expect(find.text('child:4:u-ht-1'), findsNothing);
    },
  );

  testWidgets('HostTurnCapsule tolerates unknown icon tokens and running state', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 12, 31, 17, 31);
    final meta = HostTurnMeta.hostPill(
      label: 'Custom host check',
      icon: 'totally_unknown_future_icon',
      hostTurnId: 'ht-2',
    );
    final group = HostTurnGroupDisplayRow(
      hostTurnId: 'ht-2',
      turnMeta: meta,
      entries: <TranscriptEntry>[
        AssistantMessageEntry(
          id: 'a-ht-2',
          timestamp: now,
          text: 'Streaming...',
          isStreaming: true,
          turnMeta: meta,
        ),
      ],
      firstEntryIndex: 0,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPolyglotTheme(
          brightness: Brightness.light,
          accentId: 'supernova',
        ),
        home: Scaffold(
          body: HostTurnCapsule(
            group: group,
            buildEntry: (entry, _) => Text(entry.id),
          ),
        ),
      ),
    );

    expect(find.text('Custom host check'), findsOneWidget);
    expect(find.text('Running…'), findsOneWidget);
  });
}
