import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/screens/home_screen.dart';
import 'package:clip_editor/screens/clip_editor_screen.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/services/backend_service.dart';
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

    // Tap on Video Editor navigation rail item
    await tester.tap(find.text('Video Editor'));
    await tester.pumpAndSettle();

    // Verify VideoEditorScreen content is shown
    expect(find.text('Import Media'), findsOneWidget);
  });

  testWidgets('both screens receive the same BackendService instance when injected', (
    WidgetTester tester,
  ) async {
    final mockMediaPlayer = MockMediaPlayerService();
    final sharedBackend = BackendService();

    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          mediaPlayerService: mockMediaPlayer,
          backendService: sharedBackend,
        ),
      ),
    );

    final clipEditor = tester.widget<ClipEditorScreen>(
      find.byType(ClipEditorScreen, skipOffstage: false),
    );
    final videoEditor = tester.widget<VideoEditorScreen>(
      find.byType(VideoEditorScreen, skipOffstage: false),
    );

    expect(clipEditor.backendService, isNotNull);
    expect(videoEditor.backendService, isNotNull);
    expect(identical(clipEditor.backendService, videoEditor.backendService), isTrue);
    expect(identical(clipEditor.backendService, sharedBackend), isTrue);
  });

  testWidgets('both screens receive the same BackendService instance when HomeScreen creates it', (
    WidgetTester tester,
  ) async {
    final mockMediaPlayer = MockMediaPlayerService();

    await tester.pumpWidget(
      MaterialApp(home: HomeScreen(mediaPlayerService: mockMediaPlayer)),
    );

    final clipEditor = tester.widget<ClipEditorScreen>(
      find.byType(ClipEditorScreen, skipOffstage: false),
    );
    final videoEditor = tester.widget<VideoEditorScreen>(
      find.byType(VideoEditorScreen, skipOffstage: false),
    );

    expect(clipEditor.backendService, isNotNull);
    expect(videoEditor.backendService, isNotNull);
    expect(identical(clipEditor.backendService, videoEditor.backendService), isTrue);
  });
}
