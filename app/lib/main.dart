import 'package:material_ui/material_ui.dart';

void main() {
  runApp(const PolyglotYingzaoApp());
}

class PolyglotYingzaoApp extends StatelessWidget {
  const PolyglotYingzaoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Polyglot Yingzao',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: const Scaffold(
        body: Center(child: Text('Polyglot Yingzao')),
      ),
    );
  }
}
