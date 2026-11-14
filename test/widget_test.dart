import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:clip_editor/services/mock_secure_storage_service.dart';
import 'package:clip_editor/screens/clip_editor_screen.dart';

void main() {
  testWidgets('Clip Editor UI initial state smoke test', (
    WidgetTester tester,
  ) async {
    // Build our app and trigger a frame using the Mock player.
    await tester.pumpWidget(
      MaterialApp(
        home: ClipEditorScreen(
          mediaPlayerService: MockMediaPlayerService(),
          secureStorageService: MockSecureStorageService(),
        ),
      ),
    );

    // Verify app title
    expect(find.text('Clip Editor'), findsOneWidget);

    // Verify initial empty states
    expect(find.text('No video selected. (Placeholder UI)'), findsOneWidget);
    expect(find.text('No transcriptions available.'), findsOneWidget);
    expect(find.text('0 clips selected'), findsOneWidget);
    expect(find.text('No clips exported yet.'), findsOneWidget);

    // Verify Select Video button and API Key fields are present
    expect(find.widgetWithText(ElevatedButton, 'Select Video'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Groq API Key'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Gemini API Key'), findsOneWidget);

    // Analyze Highlights button shouldn't be there yet (no video/transcript)
    expect(
      find.widgetWithText(ElevatedButton, 'Analyze Highlights'),
      findsNothing,
    );
  });
}
