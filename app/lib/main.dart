import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'infra/app_paths.dart';
import 'infra/desktop_window.dart';
import 'infra/http_client_factory.dart';
import 'infra/json_store.dart';
import 'infra/process_runner.dart';
import 'infra/quick_prompt_ipc.dart';
import 'infra/third_party_licenses.dart';
import 'services/app_settings.dart';
import 'ui/features/quick_prompt/quick_prompt_panel_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerPolyglotThirdPartyLicenses();
  DesktopWindow.configureInitialWindow();
  await DesktopShellEnvironment.loadMacOsLoginShellEnvironment();
  PolyglotHttpClient.defaultEnvironmentProvider =
      () => DesktopShellEnvironment.effectiveEnvironment;

  final paths = AppPaths.resolve();
  final settingsService = SettingsService(
    store: JsonStore(filePath: paths.settingsFilePath),
  );
  await settingsService.load();

  runApp(PolyglotApp(settingsService: settingsService));
}

/// Entrypoint for the dedicated frameless, transparent floating Quick-Prompt
/// desktop window:
/// - Windows: runs inside an isolated child process (`--quick-prompt-panel`)
///   communicating with the main process over authenticated loopback TCP IPC.
/// - macOS: runs inside a lazily created borderless floating `NSPanel` hosted
///   by `MainFlutterWindow.swift`.
@pragma('vm:entry-point')
void quickPromptMain(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  final childArgs = QuickPromptChildArgs.parse(args);
  runApp(
    QuickPromptPanelApp(
      ipcPort: childArgs?.port,
      ipcToken: childArgs?.token,
    ),
  );
}
