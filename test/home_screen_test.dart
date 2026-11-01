import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/screens/home_screen.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

void main() {
  testWidgets('HomeScreen navigation switches workspaces', (
    WidgetTester tester,
  ) async {
    final mockMediaPlayer = MockMediaPlayerService();

    await tester.pumpWidget(
      MaterialApp(home: HomeScreen(mediaPlayerService: mockMediaPlayer)),
    );

    // Initial state: AI Clip Studio should be visible (ClipEditorScreen content)
    expect(find.text('AI Clip Studio'), findsOneWidget);

    // Check for some known text from ClipEditorScreen

    // Tap on Video Editor navigation rail item
    await tester.tap(find.text('Video Editor'));
    await tester.pumpAndSettle();

    // Verify VideoEditorScreen content is shown
    expect(find.text('Import Media'), findsOneWidget);
  });
}
