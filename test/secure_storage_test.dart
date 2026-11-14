import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/screens/clip_editor_screen.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:clip_editor/services/mock_secure_storage_service.dart';

void main() {
  setUp(() {
    // Reset static state before each test
    MockSecureStorageService.clear();
  });

  testWidgets('Clip Editor loads API keys from storage on startup', (
    WidgetTester tester,
  ) async {
    final mockStorage = MockSecureStorageService(
      initialKey: 'test-api-key',
      initialGeminiKey: 'test-gemini-key',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ClipEditorScreen(
          mediaPlayerService: MockMediaPlayerService(),
          secureStorageService: mockStorage,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final groqField = find.byKey(const Key('groq_api_key_field'));
    final geminiField = find.byKey(const Key('gemini_api_key_field'));
    expect(groqField, findsOneWidget);
    expect(geminiField, findsOneWidget);
    expect(
      (tester.widget(groqField) as TextField).controller?.text,
      'test-api-key',
    );
    expect(
      (tester.widget(geminiField) as TextField).controller?.text,
      'test-gemini-key',
    );
  });

  testWidgets('Clip Editor saves Groq API key on focus change', (
    WidgetTester tester,
  ) async {
    final mockStorage = MockSecureStorageService();

    await tester.pumpWidget(
      MaterialApp(
        home: ClipEditorScreen(
          mediaPlayerService: MockMediaPlayerService(),
          secureStorageService: mockStorage,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final groqField = find.byKey(const Key('groq_api_key_field'));
    await tester.enterText(groqField, 'new-api-key');

    // Change focus to another node to ensure _onApiKeyFocusChanged is fired.
    final textFieldWidget = tester.widget(groqField) as TextField;
    textFieldWidget.focusNode?.unfocus();
    await tester.pumpAndSettle();

    final savedKey = await mockStorage.readApiKey();
    expect(savedKey, 'new-api-key');
  });

  testWidgets('Clip Editor saves Gemini API key on focus change', (
    WidgetTester tester,
  ) async {
    final mockStorage = MockSecureStorageService();

    await tester.pumpWidget(
      MaterialApp(
        home: ClipEditorScreen(
          mediaPlayerService: MockMediaPlayerService(),
          secureStorageService: mockStorage,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final geminiField = find.byKey(const Key('gemini_api_key_field'));
    await tester.enterText(geminiField, 'new-gemini-key');
    await tester.pump();

    // Verify key is NOT written on keystroke
    expect(await mockStorage.readGeminiApiKey(), isNull);

    final textFieldWidget = tester.widget(geminiField) as TextField;
    textFieldWidget.focusNode?.unfocus();
    await tester.pumpAndSettle();

    final savedKey = await mockStorage.readGeminiApiKey();
    expect(savedKey, 'new-gemini-key');
  });

  testWidgets('Clip Editor saves Gemini API key on submission', (
    WidgetTester tester,
  ) async {
    final mockStorage = MockSecureStorageService();

    await tester.pumpWidget(
      MaterialApp(
        home: ClipEditorScreen(
          mediaPlayerService: MockMediaPlayerService(),
          secureStorageService: mockStorage,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final geminiField = find.byKey(const Key('gemini_api_key_field'));
    await tester.enterText(geminiField, 'submitted-gemini-key');
    await tester.pump();

    // Not saved on keystroke
    expect(await mockStorage.readGeminiApiKey(), isNull);

    // Save on field submission
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(await mockStorage.readGeminiApiKey(), 'submitted-gemini-key');
  });

  testWidgets('Clip Editor clears Groq API key when clear button is pressed', (
    WidgetTester tester,
  ) async {
    final mockStorage = MockSecureStorageService(
      initialKey: 'initial-key',
      initialGeminiKey: 'initial-gemini-key',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ClipEditorScreen(
          mediaPlayerService: MockMediaPlayerService(),
          secureStorageService: mockStorage,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify initial state
    final groqField = find.byKey(const Key('groq_api_key_field'));
    expect(
      (tester.widget(groqField) as TextField).controller?.text,
      'initial-key',
    );

    // Tap Groq clear button
    final clearButton = find.byKey(const Key('clear_groq_api_key_button'));
    expect(clearButton, findsOneWidget);
    await tester.tap(clearButton);
    await tester.pumpAndSettle();

    // Verify UI is cleared and Gemini key remains intact
    expect((tester.widget(groqField) as TextField).controller?.text, isEmpty);
    expect(await mockStorage.readApiKey(), isNull);
    expect(await mockStorage.readGeminiApiKey(), 'initial-gemini-key');
  });

  testWidgets(
    'Clip Editor clears Gemini API key when clear button is pressed',
    (WidgetTester tester) async {
      final mockStorage = MockSecureStorageService(
        initialKey: 'initial-key',
        initialGeminiKey: 'initial-gemini-key',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ClipEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            secureStorageService: mockStorage,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final geminiField = find.byKey(const Key('gemini_api_key_field'));
      expect(
        (tester.widget(geminiField) as TextField).controller?.text,
        'initial-gemini-key',
      );

      final clearButton = find.byKey(const Key('clear_gemini_api_key_button'));
      expect(clearButton, findsOneWidget);
      await tester.tap(clearButton);
      await tester.pumpAndSettle();

      expect(
        (tester.widget(geminiField) as TextField).controller?.text,
        isEmpty,
      );
      expect(await mockStorage.readGeminiApiKey(), isNull);
      expect(await mockStorage.readApiKey(), 'initial-key');
    },
  );

  testWidgets('Clip Editor recreated mock storage retains both keys', (
    WidgetTester tester,
  ) async {
    final mockStorage = MockSecureStorageService();
    await mockStorage.writeApiKey('saved-key');
    await mockStorage.writeGeminiApiKey('saved-gemini-key');
    final recreatedStorage = MockSecureStorageService();
    expect(await recreatedStorage.readApiKey(), 'saved-key');
    expect(await recreatedStorage.readGeminiApiKey(), 'saved-gemini-key');
  });
}
