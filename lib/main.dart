import 'package:flutter/material.dart';
import 'screens/clip_editor_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ClipEditorApp());
}

class ClipEditorApp extends StatelessWidget {
  const ClipEditorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Clip Editor',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      home: const ClipEditorScreen(),
    );
  }
}
