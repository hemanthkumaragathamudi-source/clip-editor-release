import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

void main() {
  testWidgets('VideoEditorScreen initial render', (WidgetTester tester) async {
    final mockMediaPlayerService = MockMediaPlayerService();

    await tester.pumpWidget(
      MaterialApp(
        home: VideoEditorScreen(mediaPlayerService: mockMediaPlayerService),
      ),
    );

    expect(find.text('New Project'), findsOneWidget);
    expect(find.text('Import Media'), findsOneWidget);
    expect(find.text('No media selected'), findsOneWidget);

    // Check initial timeline tracks are rendered (InteractiveTimeline makes them uppercase)
    expect(find.text('VIDEO'), findsOneWidget);
    expect(find.text('AUDIO'), findsOneWidget);
    expect(find.text('CAPTION'), findsOneWidget);
    expect(find.text('TEXT'), findsOneWidget);

    // Check toolbar buttons are present
    expect(find.byTooltip('Undo (Ctrl+Z)'), findsOneWidget);
    expect(find.byTooltip('Split at Playhead (Ctrl+B)'), findsOneWidget);

    mockMediaPlayerService.dispose();
  });
}
