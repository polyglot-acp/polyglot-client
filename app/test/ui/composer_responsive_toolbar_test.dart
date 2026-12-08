import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';

void main() {
  Widget buildHeroComposerAtWidth({
    required double width,
    required TextEditingController controller,
    required FocusNode focusNode,
  }) => MaterialApp(
    theme: buildPolyglotTheme(
      brightness: Brightness.light,
      accentId: 'supernova',
    ),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: PolyglotWindowScope(
        isWindowFocused: true,
        glowEnabled: false,
        fileIconThemeId: 'catppuccin',
        accentId: 'supernova',
        child: Center(
          child: SizedBox(
            width: width,
            child: ComposerBar(
              controller: controller,
              focusNode: focusNode,
              heroMode: true,
              agentId: 'agy',
              agentName: 'Antigravity',
              providerKind: AgentProviderKind.antigravity,
              modelLabel: 'Gemini 4 Neon',
              isAgentReady: true,
              isBusy: false,
              workspacePath: '/Users/dev/worktrees/ma-89460123-daily-billing',
              recentWorkspaces: const [],
              thoughtLevelConfigOption: const ConfigOption(
                id: 'thought_level',
                name: 'Thought level',
                category: 'thought_level',
                type: 'select',
                currentValue: 'high',
                options: [
                  ConfigOptionChoice(value: 'low', name: 'Low'),
                  ConfigOptionChoice(value: 'high', name: 'High'),
                ],
              ),
              onSelectThoughtLevel: (_) {},
              currentModeId: SessionSnapshot.bypassPermissionsModeId,
              modeLabel: SessionSnapshot.bypassPermissionsModeLabel,
              availableModes: const [
                ModeInfo(id: 'default', name: 'Default'),
                ModeInfo(id: 'auto', name: 'Auto'),
              ],
              onSelectMode: (_) {},
              onSelectWorkspace: (_) {},
              onSubmit: (_, _) {},
              onStop: () {},
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets(
    'Hero composer toolbar stays single-line, truncates dynamically, and collapses labels to icon-only at narrow widths',
    (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(() {
        controller.dispose();
        focusNode.dispose();
      });

      // Tier 1 (wide): all labels shown on one single horizontal row.
      await tester.pumpWidget(
        buildHeroComposerAtWidth(
          width: 680,
          controller: controller,
          focusNode: focusNode,
        ),
      );
      await tester.pumpAndSettle();

      final modelCenter = tester.getCenter(find.text('Gemini 4 Neon'));
      final effortCenter = tester.getCenter(find.text('High'));
      final modeCenter = tester.getCenter(find.text('Bypass permissions'));
      final wsCenter = tester.getCenter(
        find.text('ma-89460123-daily-billing'),
      );
      expect((modelCenter.dy - effortCenter.dy).abs(), lessThan(4));
      expect((modelCenter.dy - modeCenter.dy).abs(), lessThan(4));
      expect((modelCenter.dy - wsCenter.dy).abs(), lessThan(4));

      // Tier 2 (medium ~520 card -> ~440 toolbar): effort collapses to icon-only;
      // model, mode, and workspace remain on the exact same line with ellipsis.
      await tester.pumpWidget(
        buildHeroComposerAtWidth(
          width: 520,
          controller: controller,
          focusNode: focusNode,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('High'), findsNothing);
      expect(find.text('Gemini 4 Neon'), findsOneWidget);
      expect(find.text('Bypass permissions'), findsOneWidget);
      expect(find.text('ma-89460123-daily-billing'), findsOneWidget);
      expect(
        (tester.getCenter(find.text('Gemini 4 Neon')).dy -
                tester.getCenter(find.text('ma-89460123-daily-billing')).dy)
            .abs(),
        lessThan(4),
      );

      // Tier 3 (narrow ~380 card -> ~300 toolbar): mode & workspace collapse to icons;
      // model label stays visible.
      await tester.pumpWidget(
        buildHeroComposerAtWidth(
          width: 380,
          controller: controller,
          focusNode: focusNode,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('High'), findsNothing);
      expect(find.text('Bypass permissions'), findsNothing);
      expect(find.text('ma-89460123-daily-billing'), findsNothing);
      expect(find.text('Gemini 4 Neon'), findsOneWidget);

      // Tier 4 (ultra-narrow ~260 card -> ~180 toolbar): all chips collapse to icons,
      // zero RenderFlex overflow.
      await tester.pumpWidget(
        buildHeroComposerAtWidth(
          width: 260,
          controller: controller,
          focusNode: focusNode,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Gemini 4 Neon'), findsNothing);
      expect(find.text('High'), findsNothing);
      expect(find.text('Bypass permissions'), findsNothing);
      expect(find.text('ma-89460123-daily-billing'), findsNothing);
      expect(
        find.byTooltip('/Users/dev/worktrees/ma-89460123-daily-billing'),
        findsOneWidget,
      );
    },
  );
}
