import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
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

  testWidgets('VideoEditorScreen AppBar does not overflow inside HomeScreen at 800x600 and keeps New Project accessible', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final mockMediaPlayer = MockMediaPlayerService();
    final fakeBackend = _FakeNoopBackendService();

    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          mediaPlayerService: mockMediaPlayer,
          backendService: fakeBackend,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Video Editor'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Import Media'), findsOneWidget);

    final newProjectBtn = find.byKey(const ValueKey('new_project_button'));
    final exportBtn = find.byKey(const ValueKey('export_video_button'));
    expect(newProjectBtn, findsOneWidget);
    expect(find.byTooltip('Load Project'), findsOneWidget);
    expect(find.byTooltip('Save Project (Ctrl+S)'), findsOneWidget);
    expect(find.byTooltip('Save Project As...'), findsOneWidget);
    expect(exportBtn, findsOneWidget);

    // Confirm trailing actions stay within the 800px viewport and New Project is tappable
    expect(tester.getTopRight(exportBtn).dx, lessThanOrEqualTo(800.0));
    await tester.tap(newProjectBtn);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('project_title_text')), findsOneWidget);
  });

  testWidgets('Phase 3B-6: Caller-injected MediaPlayerService is not disposed by HomeScreen or VideoEditorScreen', (
    WidgetTester tester,
  ) async {
    final spyPlayer = _DisposeCountingMediaPlayer();
    final fakeBackend = _FakeNoopBackendService();

    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          mediaPlayerService: spyPlayer,
          backendService: fakeBackend,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Unmount HomeScreen
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();

    expect(spyPlayer.disposeCount, equals(0));
  });

  testWidgets('Phase 3B-6: Standalone VideoEditorScreen disposes primary player once via coordinator', (
    WidgetTester tester,
  ) async {
    final spyPlayer = _DisposeCountingMediaPlayer();
    final fakeBackend = _FakeNoopBackendService();

    await tester.pumpWidget(
      MaterialApp(
        home: VideoEditorScreen(
          mediaPlayerService: spyPlayer,
          backendService: fakeBackend,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Unmount VideoEditorScreen
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();

    expect(spyPlayer.disposeCount, equals(1));
  });

  testWidgets('Phase 3B-8: App exit request stops owned BackendService and returns exit', (
    WidgetTester tester,
  ) async {
    final mockMediaPlayer = MockMediaPlayerService();
    final spyBackend = _SpyBackendService();

    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          mediaPlayerService: mockMediaPlayer,
          backendService: spyBackend,
          ownsBackendForTesting: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final response = await tester.binding.handleRequestAppExit();
    expect(response, equals(ui.AppExitResponse.exit));
    expect(spyBackend.stopCallCount, equals(1));

    // Unmounting afterward calls stopBackend cleanly without duplicating issues
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();
    expect(spyBackend.stopCallCount, equals(2));
  });

  testWidgets('Phase 3B-8: App exit request does not stop externally injected BackendService', (
    WidgetTester tester,
  ) async {
    final mockMediaPlayer = MockMediaPlayerService();
    final spyBackend = _SpyBackendService();

    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          mediaPlayerService: mockMediaPlayer,
          backendService: spyBackend,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final response = await tester.binding.handleRequestAppExit();
    expect(response, equals(ui.AppExitResponse.exit));
    expect(spyBackend.stopCallCount, equals(0));
  });
}

class _SpyBackendService extends BackendService {
  int stopCallCount = 0;

  @override
  Future<void> initBackend({
    int defaultExternalPort = 8000,
    bool checkExisting = true,
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    ProcessStarter? processStarter,
    http.Client? httpClient,
  }) async {}

  @override
  Future<void> stopBackend() async {
    stopCallCount++;
  }

  @override
  bool get isHealthy => true;
}

class _DisposeCountingMediaPlayer extends MockMediaPlayerService {
  int disposeCount = 0;

  @override
  void dispose() {
    disposeCount++;
    super.dispose();
  }
}

class _FakeNoopBackendService extends BackendService {
  @override
  Future<void> initBackend({
    int defaultExternalPort = 8000,
    bool checkExisting = true,
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    ProcessStarter? processStarter,
    http.Client? httpClient,
  }) async {}

  @override
  Future<void> stopBackend() async {}

  @override
  bool get isHealthy => true;
}
