import 'dart:async';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import 'src/pages/chat_home_page.dart';
import 'src/shell/chat_shell_controller.dart';
import 'src/shell/provider_catalog.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = ChatShellController(
    dataDir: resolveYingzaoDataDir(),
    acpdExecutablePath: resolveAcpdExecutablePath(),
  );
  unawaited(controller.initialize());
  runApp(PolyglotYingzaoApp(controller: controller));
}

class PolyglotYingzaoApp extends StatefulWidget {
  const PolyglotYingzaoApp({super.key, required this.controller});

  final ChatShellController controller;

  @override
  State<PolyglotYingzaoApp> createState() => _PolyglotYingzaoAppState();
}

class _PolyglotYingzaoAppState extends State<PolyglotYingzaoApp> {
  late final AppLifecycleListener _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: () async {
        await widget.controller.shutdown();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Polyglot Yingzao',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF6C8CFF),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: ChatHomePage(controller: widget.controller),
    );
  }
}
