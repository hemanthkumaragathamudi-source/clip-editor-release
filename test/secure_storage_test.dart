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

  testWidgets('Clip Editor loads API key from storage on startup', (
    WidgetTester tester,
  ) async {
    final mockStorage = MockSecureStorageService(initialKey: 'test-api-key');

    await tester.pumpWidget(
      MaterialApp(
        home: ClipEditorScreen(
          mediaPlayerService: MockMediaPlayerService(),
          secureStorageService: mockStorage,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final textField = find.byType(TextField);
    expect(textField, findsOneWidget);
    expect(
      (tester.widget(textField) as TextField).controller?.text,
      'test-api-key',
    );
  });

  testWidgets('Clip Editor saves API key on focus change', (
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

    final textField = find.byType(TextField);
    await tester.enterText(textField, 'new-api-key');

    // Change focus to another node to ensure _onApiKeyFocusChanged is fired.
    final textFieldWidget = tester.widget(textField) as TextField;
    textFieldWidget.focusNode?.unfocus();
    await tester.pumpAndSettle();

    final savedKey = await mockStorage.readApiKey();
    expect(savedKey, 'new-api-key');
  });

  testWidgets('Clip Editor clears API key when clear button is pressed', (
    WidgetTester tester,
  ) async {
    final mockStorage = MockSecureStorageService(initialKey: 'initial-key');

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
    final textField = find.byType(TextField);
    expect(
      (tester.widget(textField) as TextField).controller?.text,
      'initial-key',
    );

    // Tap clear button
    final clearButton = find.byIcon(Icons.clear);
    expect(clearButton, findsOneWidget);
    await tester.tap(clearButton);
    await tester.pumpAndSettle();

    // Verify UI is cleared
    expect((tester.widget(textField) as TextField).controller?.text, isEmpty);

    // Verify storage is cleared
    final savedKey = await mockStorage.readApiKey();
    expect(savedKey, isNull);
  });

  testWidgets('Clip Editor recreated mock storage retains key', (
    WidgetTester tester,
  ) async {
    final mockStorage = MockSecureStorageService();
    await mockStorage.writeApiKey('saved-key');
    final recreatedStorage = MockSecureStorageService();
    final key = await recreatedStorage.readApiKey();
    expect(key, 'saved-key');
  });
}
