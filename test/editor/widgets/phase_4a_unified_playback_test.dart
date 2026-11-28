import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:clip_editor/services/native_media_player_service.dart';

class FakeBackendService extends BackendService {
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

class TrackingMediaPlayerService extends MockMediaPlayerService {
  int playCallCount = 0;
  int pauseCallCount = 0;
  int openCallCount = 0;
  int seekCallCount = 0;
  String? lastOpenedPath;
  Duration? lastSeekPosition;
  bool _mockIsPlaying = false;

  bool get mockIsPlaying => _mockIsPlaying;

  @override
  void play() {
    playCallCount++;
    _mockIsPlaying = true;
  }

  @override
  void pause() {
    pauseCallCount++;
    _mockIsPlaying = false;
  }

  @override
  void open(String path) {
    openCallCount++;
    lastOpenedPath = path;
  }

  @override
  void seek(Duration pos) {
    seekCallCount++;
    lastSeekPosition = pos;
    position = pos;
  }
}

EditorProject _createTestProject() {
  return EditorProject(
    id: 'proj-phase-4a',
    name: 'Phase 4A Test Project',
    mediaAssets: [
      MediaAsset(
        id: 'asset-video-1',
        path: 'C:/media/test_video.mp4',
        type: 'video',
        durationSeconds: 10.0,
      ),
      MediaAsset(
        id: 'asset-video-2',
        path: 'C:/media/test_video_2.mp4',
        type: 'video',
        durationSeconds: 10.0,
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 'track-v1',
        type: 'video',
        clips: [
          TimelineClip(
            id: 'clip-v1',
            mediaAssetId: 'asset-video-1',
            timelineStartTime: 0.0,
            sourceStartTime: 0.0,
            sourceDuration: 5.0,
          ),
          TimelineClip(
            id: 'clip-v2',
            mediaAssetId: 'asset-video-2',
            timelineStartTime: 5.0,
            sourceStartTime: 0.0,
            sourceDuration: 5.0,
          ),
        ],
      ),
      TimelineTrack(
        id: 'track-a1',
        type: 'audio',
        clips: [],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 4A: Unified Preview & Playback Unit Tests', () {
    test('1. Paused scrubbing does not set _isSeeking and leaves primary player paused', () async {
      final project = _createTestProject();
      final timelineController = TimelineController()..setProject(project);
      final trackingPlayer = TrackingMediaPlayerService();

      final playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: trackingPlayer,
      );

      // Initially paused
      expect(playbackController.isPlaying, isFalse);
      expect(trackingPlayer.playCallCount, equals(0));

      // Scrub timeline while paused from 0.0s to 3.5s
      timelineController.setPlayheadPosition(3.5);
      expect(playbackController.playbackPositionNotifier.value, equals(3.5));

      // Check tracking player received seek but NOT play
      expect(trackingPlayer.seekCallCount, greaterThanOrEqualTo(1));
      expect(trackingPlayer.lastSeekPosition, equals(const Duration(milliseconds: 3500)));
      expect(trackingPlayer.playCallCount, equals(0));
      expect(trackingPlayer.pauseCallCount, greaterThanOrEqualTo(1));

      // Scrub across clip boundary into clip-v2 (starts at 5.0s, maps to source 1.0s at timeline 6.0s)
      timelineController.setPlayheadPosition(6.0);
      expect(playbackController.playbackPositionNotifier.value, equals(6.0));

      // Allow 60ms scrub debounce timer to dispatch
      await Future<void>.delayed(const Duration(milliseconds: 75));

      expect(trackingPlayer.lastOpenedPath, equals('C:/media/test_video_2.mp4'));
      expect(trackingPlayer.lastSeekPosition, equals(const Duration(milliseconds: 1000)));
      // Still must never auto-play
      expect(trackingPlayer.playCallCount, equals(0));
      expect(trackingPlayer.pauseCallCount, greaterThanOrEqualTo(2));

      playbackController.dispose();
      timelineController.dispose();
    });

    test('2. Playback starts cleanly immediately after paused scrub without seek freeze', () {
      final project = _createTestProject();
      final timelineController = TimelineController()..setProject(project);
      final trackingPlayer = TrackingMediaPlayerService();

      final playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: trackingPlayer,
      );

      // Scrub while paused
      timelineController.setPlayheadPosition(2.0);
      expect(playbackController.isPlaying, isFalse);

      // Play immediately
      playbackController.play();
      expect(playbackController.isPlaying, isTrue);
      expect(trackingPlayer.playCallCount, equals(1));
      expect(trackingPlayer.mockIsPlaying, isTrue);

      playbackController.pause();
      expect(playbackController.isPlaying, isFalse);

      playbackController.dispose();
      timelineController.dispose();
    });

    test('3. NativeMediaPlayerService buildVideoWidget returns SizedBox.shrink when uninitialized', () {
      final nativeService = NativeMediaPlayerService(enableVideo: true);
      // When uninitialized / controller is null, returns SizedBox.shrink() safely
      final widget = nativeService.buildVideoWidget();
      expect(widget, isA<SizedBox>());
    });
  });

  group('Phase 4A: VideoEditorScreen Focus & Preview Tap Widget Tests', () {
    testWidgets('4. VideoEditorScreen initializes with explicit editorFocusNode focused', (
      WidgetTester tester,
    ) async {
      final mockPlayer = MockMediaPlayerService();
      final fakeBackend = FakeBackendService();
      final project = _createTestProject();

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockPlayer,
            backendService: fakeBackend,
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(VideoEditorScreen));
      final FocusNode focusNode = state.editorFocusNode as FocusNode;

      expect(focusNode, isNotNull);
      expect(focusNode.debugLabel, equals('EditorRootFocus'));
      expect(focusNode.hasFocus, isTrue);

      mockPlayer.dispose();
    });

    testWidgets('5. Tapping video preview requests focus and toggles play/pause', (
      WidgetTester tester,
    ) async {
      final trackingPlayer = TrackingMediaPlayerService();
      final fakeBackend = FakeBackendService();
      final project = _createTestProject();

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: trackingPlayer,
            backendService: fakeBackend,
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(VideoEditorScreen));
      final FocusNode focusNode = state.editorFocusNode as FocusNode;
      final TimelinePlaybackController playbackController =
          state.playbackController as TimelinePlaybackController;

      expect(playbackController.isPlaying, isFalse);

      // Find the video preview area
      final previewFinder = find.byType(AspectRatio).first;
      expect(previewFinder, findsOneWidget);

      // Tap video preview -> Should toggle to playing and keep/request focus
      await tester.tap(previewFinder);
      await tester.pump();

      expect(playbackController.isPlaying, isTrue);
      expect(trackingPlayer.playCallCount, equals(1));
      expect(focusNode.hasFocus, isTrue);

      // Tap video preview again -> Should toggle back to paused
      await tester.tap(previewFinder);
      await tester.pump();

      expect(playbackController.isPlaying, isFalse);
      expect(trackingPlayer.pauseCallCount, greaterThanOrEqualTo(1));
      expect(focusNode.hasFocus, isTrue);

      trackingPlayer.dispose();
    });

    testWidgets('6. Spacebar toggles playback through TimelinePlaybackController sole authority', (
      WidgetTester tester,
    ) async {
      final trackingPlayer = TrackingMediaPlayerService();
      final fakeBackend = FakeBackendService();
      final project = _createTestProject();

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: trackingPlayer,
            backendService: fakeBackend,
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(VideoEditorScreen));
      final TimelinePlaybackController playbackController =
          state.playbackController as TimelinePlaybackController;

      expect(playbackController.isPlaying, isFalse);

      // Press Spacebar -> Plays
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      expect(playbackController.isPlaying, isTrue);
      expect(trackingPlayer.playCallCount, equals(1));

      // Press Spacebar again -> Pauses
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      expect(playbackController.isPlaying, isFalse);
      expect(trackingPlayer.pauseCallCount, greaterThanOrEqualTo(1));

      trackingPlayer.dispose();
    });
  });
}
