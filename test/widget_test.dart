import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'package:clip_editor/main.dart';

void main() {
  testWidgets('Clip Editor UI initial state smoke test', (
    WidgetTester tester,
  ) async {
    MediaKit.ensureInitialized();
    // Build our app and trigger a frame.
    await tester.pumpWidget(const ClipEditorApp());

    // Verify app title
    expect(find.text('Clip Editor'), findsOneWidget);

    // Verify initial empty states
    expect(find.text('No video selected. (Placeholder UI)'), findsOneWidget);
    expect(
      find.text(
        'No segments available. Select a video to see illustrative candidates.',
      ),
      findsOneWidget,
    );
    expect(find.text('0 clips selected'), findsOneWidget);
    expect(find.text('No clips exported yet.'), findsOneWidget);

    // Verify Select Video button is present
    expect(find.widgetWithText(ElevatedButton, 'Select Video'), findsOneWidget);
  });
}
