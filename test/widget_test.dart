import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:clip_editor/main.dart';

void main() {
  testWidgets('Clip Editor UI initial state smoke test', (
    WidgetTester tester,
  ) async {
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

    // Tap the 'Select Video' button and trigger a frame.
    await tester.tap(find.widgetWithText(ElevatedButton, 'Select Video'));
    await tester.pump();

    // Verify dummy data is loaded
    expect(find.text('File: example_interview.mp4'), findsOneWidget);
    expect(
      find.text('Introduction to Flutter (02:15 - 05:40)'),
      findsOneWidget,
    );
  });
}
