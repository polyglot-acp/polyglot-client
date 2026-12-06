import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'infra/app_paths.dart';
import 'infra/desktop_window.dart';
import 'infra/json_store.dart';
import 'services/app_settings.dart';
import 'ui/features/quick_prompt/quick_prompt_panel_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  DesktopWindow.configureInitialWindow();

  final paths = AppPaths.resolve();
  final settingsService = SettingsService(
    store: JsonStore(filePath: paths.settingsFilePath),
  );
  await settingsService.load();

  runApp(PolyglotApp(settingsService: settingsService));
}

/// Entrypoint for the dedicated frameless, transparent floating Quick-Prompt
/// secondary desktop window (hosted by `windows/runner/quick_prompt_window.cpp`
/// and `macos/Runner/MainFlutterWindow.swift`).
@pragma('vm:entry-point')
void quickPromptMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const QuickPromptPanelApp());
}
