import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/services/media_player_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

/// Test mock audio player that records calls and timing for audio lifecycle verification.
class TestMockAudioPlayer implements MediaPlayerService {
  final List<String> operationLog = [];
  final List<Duration> seekHistory = [];
  final List<double> volumeHistory = [];
  Duration currentPosition = Duration.zero;
  double _volume = 1.0;
  double _rate = 1.0;
  bool isDisposed = false;
  bool isPlaying = false;

  @override
  void initialize() {
    operationLog.add('initialize');
  }

  @override
  void dispose() {
    operationLog.add('dispose');
    isDisposed = true;
  }

  @override
  void open(String path) {
    operationLog.add('open:$path');
  }

  @override
  void play() {
    operationLog.add('play');
    isPlaying = true;
  }

  @override
  void pause() {
    operationLog.add('pause');
    isPlaying = false;
  }

  @override
  void seek(Duration position) {
    operationLog.add('seek:${position.inMilliseconds}');
    seekHistory.add(position);
    currentPosition = position;
  }

  @override
  double get volume => _volume;

  @override
  void setVolume(double volume) {
    _volume = volume;
    operationLog.add('setVolume:$volume');
    volumeHistory.add(volume);
  }

  @override
  double get playbackRate => _rate;

  @override
  void setPlaybackRate(double rate) {
    _rate = rate;
    operationLog.add('setPlaybackRate:$rate');
  }

  @override
  Duration get position => currentPosition;

  @override
  Widget buildVideoWidget() => const SizedBox();

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration> get durationStream => const Stream.empty();

  @override
  Stream<bool> get isPlayingStream => const Stream.empty();
}

void main() {
  group('Phase 6A.4.2 Batch 1: Project Reset Playback Safety Tests', () {
    late TimelineController timelineController;
    late MockMediaPlayerService primaryVideoPlayer;
    late TestMockAudioPlayer audioPlayer;
    late EditorProject testProject;

    setUp(() {
      timelineController = TimelineController();
      primaryVideoPlayer = MockMediaPlayerService();
      audioPlayer = TestMockAudioPlayer();

      testProject = EditorProject(
        id: 'proj-safety-1',
        name: 'Playback Safety Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'C:/media/video.mp4', type: 'video', durationSeconds: 15.0),
          MediaAsset(id: 'a1', path: 'C:/media/audio.mp3', type: 'audio', durationSeconds: 15.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-v1',
                mediaAssetId: 'v1',
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
                timelineStartTime: 0.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't-aud',
            type: 'audio',
            volume: 0.75,
            clips: [
              TimelineClip(
                id: 'c-a1',
                mediaAssetId: 'a1',
                sourceStartTime: 2.0,
                sourceDuration: 10.0,
                timelineStartTime: 0.0,
                volume: 0.8,
              ),
            ],
          ),
        ],
      );
    });

    tearDown(() {
      timelineController.dispose();
    });

    test('1. Calling resetProjectState() while actively playing stops playback and disposes audio safely', () {
      timelineController.setProject(testProject);
      final playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryVideoPlayer,
        audioPlayerFactory: () => audioPlayer,
      );

      // Start playback
      playbackController.play();
      expect(playbackController.isPlaying, isTrue);
      expect(playbackController.audioTrackPlayers.containsKey('t-aud'), isTrue);

      // Trigger resetProjectState() while playing
      playbackController.resetProjectState();

      // Verify playback is cleanly stopped
      expect(playbackController.isPlaying, isFalse, reason: 'Playback must stop on project reset');
      expect(playbackController.audioTrackPlayers.isEmpty, isTrue, reason: 'Audio players map must be cleared');
      expect(audioPlayer.isDisposed, isTrue, reason: 'Audio player must be disposed');
      expect(audioPlayer.isPlaying, isFalse, reason: 'Audio player must be paused');

      playbackController.dispose();
    });

    test('2. Setting a new project on timelineController while playing automatically triggers safe reset', () {
      timelineController.setProject(testProject);
      final playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryVideoPlayer,
        audioPlayerFactory: () => audioPlayer,
      );

      playbackController.play();
      expect(playbackController.isPlaying, isTrue);

      final secondProject = EditorProject(
        id: 'proj-safety-2',
        name: 'Second Project',
        mediaAssets: [],
        tracks: [],
      );

      // Reassign project on timeline controller
      timelineController.setProject(secondProject);

      // Verify playback was halted and state reset
      expect(playbackController.isPlaying, isFalse);
      expect(playbackController.audioTrackPlayers.isEmpty, isTrue);
      expect(audioPlayer.isDisposed, isTrue);

      playbackController.dispose();
    });

    test('3. Repeated calls to resetProjectState() are safe and idempotent', () {
      timelineController.setProject(testProject);
      final playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryVideoPlayer,
        audioPlayerFactory: () => audioPlayer,
      );

      // Call multiple times consecutively
      expect(() {
        playbackController.resetProjectState();
        playbackController.resetProjectState();
        playbackController.resetProjectState();
      }, returnsNormally);

      expect(playbackController.isPlaying, isFalse);
      expect(playbackController.audioTrackPlayers.isEmpty, isTrue);

      playbackController.dispose();
    });
  });

  group('Phase 6A.4.2 Batch 2: Project FPS Keyboard Frame Stepping Tests', () {
    late MockMediaPlayerService mockMediaPlayerService;

    setUp(() {
      mockMediaPlayerService = MockMediaPlayerService();
    });

    tearDown(() {
      mockMediaPlayerService.dispose();
    });

    Future<void> testKeyboardSteppingForFps({
      required WidgetTester tester,
      required int fps,
      required double expectedStepSeconds,
    }) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final project = EditorProject(
        id: 'proj-fps-$fps',
        name: 'FPS $fps Project',
        exportSettings: ExportSettings(fps: fps),
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'C:/media/video.mp4', type: 'video', durationSeconds: 30.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                sourceStartTime: 0.0,
                sourceDuration: 20.0,
                timelineStartTime: 0.0,
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayerService,
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final editorState = tester.state(find.byType(VideoEditorScreen)) as dynamic;
      final TimelineController controller = editorState.timelineController;

      expect(controller.playheadPosition, equals(0.0));

      // Press Right Arrow key
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();

      expect(
        controller.playheadPosition,
        closeTo(expectedStepSeconds, 0.001),
        reason: 'Right Arrow step at $fps FPS must advance by $expectedStepSeconds seconds',
      );

      // Press Left Arrow key
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();

      expect(
        controller.playheadPosition,
        closeTo(0.0, 0.001),
        reason: 'Left Arrow step at $fps FPS must return to 0.0 seconds',
      );
    }

    testWidgets('1. Keyboard stepping at 24 FPS steps exactly 1/24 second', (tester) async {
      await testKeyboardSteppingForFps(
        tester: tester,
        fps: 24,
        expectedStepSeconds: 1.0 / 24.0,
      );
    });

    testWidgets('2. Keyboard stepping at 25 FPS steps exactly 1/25 second (0.040s)', (tester) async {
      await testKeyboardSteppingForFps(
        tester: tester,
        fps: 25,
        expectedStepSeconds: 1.0 / 25.0,
      );
    });

    testWidgets('3. Keyboard stepping at 30 FPS steps exactly 1/30 second', (tester) async {
      await testKeyboardSteppingForFps(
        tester: tester,
        fps: 30,
        expectedStepSeconds: 1.0 / 30.0,
      );
    });

    testWidgets('4. Keyboard stepping at 60 FPS steps exactly 1/60 second', (tester) async {
      await testKeyboardSteppingForFps(
        tester: tester,
        fps: 60,
        expectedStepSeconds: 1.0 / 60.0,
      );
    });
  });

  group('Phase 6A.4.2 Batch 3: Timeline Duration Boundary Tests', () {
    late TimelineController timelineController;

    setUp(() {
      timelineController = TimelineController();
    });

    tearDown(() {
      timelineController.dispose();
    });

    test('1. Forward stepping cannot move beyond actual total timeline duration', () {
      final project = EditorProject(
        id: 'proj-bound-1',
        name: 'Boundary Test',
        mediaAssets: [],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                sourceStartTime: 0.0,
                sourceDuration: 5.0,
                timelineStartTime: 0.0,
              ),
              TimelineClip(
                id: 'c2',
                mediaAssetId: 'a2',
                sourceStartTime: 0.0,
                sourceDuration: 3.0,
                timelineStartTime: 7.0, // Ends at 7.0 + 3.0 = 10.0s
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);
      expect(timelineController.totalTimelineDuration, equals(10.0));

      // Seek to near the end: 9.98s
      timelineController.setPlayheadPosition(9.98);

      // Step forward by 1 frame at 30 fps (0.0333s): 9.98 + 0.0333 = 10.0133 -> clamped to 10.0
      timelineController.stepFrame(1, fps: 30.0);
      expect(timelineController.playheadPosition, equals(10.0));

      // Repeated forward steps must remain locked at 10.0s upper boundary
      timelineController.stepFrame(1, fps: 30.0);
      timelineController.stepFrame(5, fps: 30.0);
      timelineController.stepFrame(100, fps: 30.0);
      expect(timelineController.playheadPosition, equals(10.0));
    });

    test('2. Backward stepping cannot move below 0.0 seconds', () {
      final project = EditorProject(
        id: 'proj-bound-2',
        name: 'Lower Boundary Test',
        mediaAssets: [],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                sourceStartTime: 0.0,
                sourceDuration: 5.0,
                timelineStartTime: 0.0,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);
      timelineController.setPlayheadPosition(0.02);

      // Step backward by 1 frame (0.0333s): 0.02 - 0.0333 -> clamped to 0.0
      timelineController.stepFrame(-1, fps: 30.0);
      expect(timelineController.playheadPosition, equals(0.0));

      // Repeated backward steps must remain locked at 0.0s lower boundary
      timelineController.stepFrame(-1, fps: 30.0);
      timelineController.stepFrame(-10, fps: 30.0);
      expect(timelineController.playheadPosition, equals(0.0));
    });

    test('3. Empty project frame stepping safely stays at 0.0 without errors or NaN', () {
      final emptyProject = EditorProject(
        id: 'proj-empty',
        name: 'Empty Project',
        mediaAssets: [],
        tracks: [
          TimelineTrack(id: 't1', type: 'video', clips: []),
          TimelineTrack(id: 't2', type: 'audio', clips: []),
        ],
      );

      timelineController.setProject(emptyProject);
      expect(timelineController.totalTimelineDuration, equals(0.0));

      // Stepping forward on empty project stays at 0.0
      expect(() => timelineController.stepFrame(1, fps: 30.0), returnsNormally);
      expect(timelineController.playheadPosition, equals(0.0));

      // Repeated steps forward
      timelineController.stepFrame(5, fps: 30.0);
      expect(timelineController.playheadPosition, equals(0.0));

      // Stepping backward on empty project stays at 0.0
      timelineController.stepFrame(-1, fps: 30.0);
      expect(timelineController.playheadPosition, equals(0.0));
    });

    test('4. Frame stepping with non-positive fps falls back safely to 30.0 fps', () {
      final project = EditorProject(
        id: 'proj-fps-fallback',
        name: 'FPS Fallback Project',
        mediaAssets: [],
        tracks: [
          TimelineTrack(
            id: 't1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                sourceStartTime: 0.0,
                sourceDuration: 5.0,
                timelineStartTime: 0.0,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);
      expect(() => timelineController.stepFrame(1, fps: 0), returnsNormally);
      expect(timelineController.playheadPosition, closeTo(1.0 / 30.0, 0.001));

      expect(() => timelineController.stepFrame(1, fps: -10), returnsNormally);
      expect(timelineController.playheadPosition, closeTo(2.0 / 30.0, 0.001));
    });
  });

  group('Phase 6A.4.2 Batch 4: Audio Initialization & Source Offset Tests', () {
    late TimelineController timelineController;
    late MockMediaPlayerService primaryVideoPlayer;
    late TestMockAudioPlayer audioPlayer;

    setUp(() {
      timelineController = TimelineController();
      primaryVideoPlayer = MockMediaPlayerService();
      audioPlayer = TestMockAudioPlayer();
    });

    tearDown(() {
      timelineController.dispose();
    });

    test('1. Audio player.open() receives sourceStartTime offset directly', () {
      // Audio clip has sourceStartTime = 5.5s, placed at timelineStartTime = 0.0s
      final project = EditorProject(
        id: 'proj-audio-offset',
        name: 'Audio Offset Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'C:/media/audio_track.mp3', type: 'audio', durationSeconds: 20.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-aud',
            type: 'audio',
            volume: 0.8,
            clips: [
              TimelineClip(
                id: 'c-aud1',
                mediaAssetId: 'a1',
                sourceStartTime: 5.5, // 5500ms offset
                sourceDuration: 10.0,
                timelineStartTime: 0.0,
                volume: 0.5,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);
      final playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryVideoPlayer,
        audioPlayerFactory: () => audioPlayer,
      );

      // Verify open() was called
      expect(audioPlayer.operationLog.contains('open:C:/media/audio_track.mp3'), isTrue);

      // Verify seek was called with 5500ms (sourceStartTime offset)
      expect(audioPlayer.seekHistory, isNotEmpty);
      expect(audioPlayer.seekHistory.any((s) => s.inMilliseconds == 5500), isTrue);
      expect(audioPlayer.currentPosition.inMilliseconds, equals(5500));

      playbackController.dispose();
    });

    test('2. Audio volume is retained after open() and reflects track/clip volume', () {
      final project = EditorProject(
        id: 'proj-volume-retention',
        name: 'Audio Volume Retention Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'C:/media/audio.mp3', type: 'audio', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-aud',
            type: 'audio',
            volume: 0.5,
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
                timelineStartTime: 0.0,
                volume: 0.5, // Effective = 0.5 * 0.5 = 0.25
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);
      final playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryVideoPlayer,
        audioPlayerFactory: () => audioPlayer,
      );

      // Verify volume was applied as 0.25
      expect(audioPlayer.volume, closeTo(0.25, 0.01));

      // Mute the track
      project.tracks[0].isMuted = true;
      timelineController.notifyListeners();

      // Verify muted volume 0.0 is applied
      expect(audioPlayer.volume, equals(0.0));

      playbackController.dispose();
    });

    test('3. Dynamic fade envelopes smoothly scale audio volume without interrupting decoding', () {
      final project = EditorProject(
        id: 'proj-audio-fade',
        name: 'Audio Fade Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'C:/media/audio.mp3', type: 'audio', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-aud',
            type: 'audio',
            volume: 1.0,
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
                timelineStartTime: 0.0,
                fadeInSeconds: 2.0, // Fade from 0.0 to 1.0 over 2 seconds
                volume: 1.0,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);
      final playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryVideoPlayer,
        audioPlayerFactory: () => audioPlayer,
      );

      // At t = 0.0s: volume is 0.0
      expect(playbackController.calculateEffectiveVolume(project.tracks[0], project.tracks[0].clips[0], 0.0), equals(0.0));

      // At t = 1.0s (mid-fade): volume is 0.5
      expect(playbackController.calculateEffectiveVolume(project.tracks[0], project.tracks[0].clips[0], 1.0), closeTo(0.5, 0.01));

      // At t = 2.0s (post-fade): volume is 1.0
      expect(playbackController.calculateEffectiveVolume(project.tracks[0], project.tracks[0].clips[0], 2.0), equals(1.0));

      playbackController.dispose();
    });
  });
}
