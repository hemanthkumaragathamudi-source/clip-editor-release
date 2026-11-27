import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'package:clip_editor/editor/theme/editor_theme.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_ruler.dart';
import 'package:clip_editor/services/media_player_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

class InstrumentedAudioPlayer implements MediaPlayerService {
  final List<String> operationLog = [];
  final List<Duration> seekHistory = [];
  final List<double> volumeHistory = [];
  Duration currentPosition = Duration.zero;
  double _volume = 1.0;
  double _rate = 1.0;
  bool isDisposed = false;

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
  }

  @override
  void pause() {
    operationLog.add('pause');
  }

  @override
  void seek(Duration position) {
    operationLog.add('seek:${position.inMilliseconds}');
    seekHistory.add(position);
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
  group('Phase 6A.4.1 Batch 1: Audio Playback Lifecycle Tests', () {
    late TimelineController timelineController;
    late MockMediaPlayerService primaryVideoPlayer;
    late InstrumentedAudioPlayer audioPlayer;

    setUp(() {
      timelineController = TimelineController();
      primaryVideoPlayer = MockMediaPlayerService();
      audioPlayer = InstrumentedAudioPlayer();
    });

    test('1. Audio player open() precedes volume application on asset change', () {
      final project = EditorProject(
        id: 'proj-aud-test',
        name: 'Audio Order Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'C:/media/audio1.mp3', type: 'audio', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-aud',
            type: 'audio',
            volume: 0.8,
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                sourceStartTime: 0.0,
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

      // Verify operation order in audio player
      final openIndex = audioPlayer.operationLog.indexWhere((e) => e.startsWith('open:'));
      final volIndex = audioPlayer.operationLog.indexWhere((e) => e.startsWith('setVolume:'));

      expect(openIndex, isNonNegative, reason: 'open() must be called');
      expect(volIndex, isNonNegative, reason: 'setVolume() must be called');
      expect(openIndex, lessThan(volIndex), reason: 'open() MUST be executed BEFORE setVolume()');
      expect(audioPlayer.volume, closeTo(0.4, 0.01), reason: 'Effective volume = 0.8 * 0.5 = 0.4');

      playbackController.dispose();
      timelineController.dispose();
    });

    test('2. Missing or failed audio assets clean up without leaving orphan players', () {
      final project = EditorProject(
        id: 'proj-missing-aud',
        name: 'Missing Audio Test',
        mediaAssets: [
          MediaAsset(id: 'a-missing', path: 'C:/media/nonexistent.mp3', type: 'audio', isMissing: true),
        ],
        tracks: [
          TimelineTrack(
            id: 't-aud',
            type: 'audio',
            clips: [
              TimelineClip(
                id: 'c-missing',
                mediaAssetId: 'a-missing',
                sourceDuration: 5.0,
                timelineStartTime: 0.0,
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

      // No audio player should be allocated or retained for missing asset
      expect(playbackController.audioTrackPlayers.containsKey('t-aud'), isFalse);
      expect(audioPlayer.operationLog.contains('open:C:/media/nonexistent.mp3'), isFalse);

      playbackController.dispose();
      timelineController.dispose();
    });

    test('3. Audio startup buffering guard suppresses hard drift seeks during initial load', () {
      final project = EditorProject(
        id: 'proj-startup-test',
        name: 'Startup Buffer Guard Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'C:/media/audio1.mp3', type: 'audio', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-aud',
            type: 'audio',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
                timelineStartTime: 0.0,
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

      // Audio player position reports Duration.zero (still buffering)
      audioPlayer.currentPosition = Duration.zero;

      // Start playback
      playbackController.play();

      // Audio player is in startup buffering; hard seeks must not be spammed
      expect(playbackController.hardSeekCount, equals(0));

      playbackController.pause();
      playbackController.dispose();
      timelineController.dispose();
    });
  });

  group('Phase 6A.4.1 Batch 2: Timeline Ruler Interaction & Alignment Tests', () {
    late TimelineController timelineController;

    setUp(() {
      timelineController = TimelineController();
      final project = EditorProject(
        id: 'ruler-align-test',
        name: 'Ruler Align Test',
        mediaAssets: [],
        tracks: [
          TimelineTrack(id: 't-vid', type: 'video', clips: []),
          TimelineTrack(id: 't-aud', type: 'audio', clips: []),
        ],
      );
      timelineController.setProject(project);
    });

    tearDown(() {
      timelineController.dispose();
    });

    testWidgets('1. TimelineRuler includes header offset matching track headers', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InteractiveTimeline(controller: timelineController),
          ),
        ),
      );

      // Find TRACKS header corner container
      final headerCorner = find.text('TRACKS');
      expect(headerCorner, findsOneWidget);

      // The corner container must have width matching trackHeaderWidth
      final cornerRender = tester.renderObject(headerCorner);
      expect(cornerRender, isNotNull);

      // Find TimelineRuler widget
      final rulerFinder = find.byType(TimelineRuler);
      expect(rulerFinder, findsOneWidget);

      // Verify the ruler starts at exactly x = trackHeaderWidth
      final rulerTopLeft = tester.getTopLeft(rulerFinder);
      expect(rulerTopLeft.dx, equals(TimelineTheme.trackHeaderWidth));
    });

    testWidgets('2. Tapping on TimelineRuler seeks playhead to exact time', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              height: 400,
              child: InteractiveTimeline(controller: timelineController),
            ),
          ),
        ),
      );

      final rulerFinder = find.byType(TimelineRuler);
      expect(rulerFinder, findsOneWidget);

      // Ruler starts at trackHeaderWidth. At zoom 1.0 (pixelsPerSecond = 100),
      // tapping at screen x = trackHeaderWidth + 200 means local dx = 200 => time = 2.0s
      await tester.tapAt(Offset(TimelineTheme.trackHeaderWidth + 200, 15));
      await tester.pumpAndSettle();

      expect(timelineController.playheadPosition, closeTo(2.0, 0.05));
    });

    testWidgets('3. Dragging on TimelineRuler scrubs playhead continuously', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              height: 400,
              child: InteractiveTimeline(controller: timelineController),
            ),
          ),
        ),
      );

      // Tap on ruler at screen x = trackHeaderWidth + 100 (local dx = 100 => 1.0s)
      await tester.tapAt(Offset(TimelineTheme.trackHeaderWidth + 100, 15));
      await tester.pumpAndSettle();
      expect(timelineController.playheadPosition, closeTo(1.0, 0.05));

      // Drag on ruler from screen x = trackHeaderWidth + 100 to + 300 (scrubs playhead forward)
      await tester.dragFrom(Offset(TimelineTheme.trackHeaderWidth + 100, 15), const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(timelineController.playheadPosition, greaterThan(2.5));
    });
  });

  group('Phase 6A.4.1 Batch 3: Workspace Layout & Transport Bar Tests', () {
    late MockMediaPlayerService mockMediaPlayerService;

    setUp(() {
      mockMediaPlayerService = MockMediaPlayerService();
    });

    tearDown(() {
      mockMediaPlayerService.dispose();
    });

    testWidgets('1. Preview transport bar renders beneath video canvas with timecode and controls', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(mediaPlayerService: mockMediaPlayerService),
        ),
      );
      await tester.pumpAndSettle();

      // Check transport bar controls
      expect(find.byTooltip('Previous Frame (Left Arrow)'), findsOneWidget);
      expect(find.byTooltip('Play/Pause (Space)'), findsOneWidget);
      expect(find.byTooltip('Next Frame (Right Arrow)'), findsOneWidget);

      // Check timecode format displays SMPTE format (e.g. 00:00:00:00) and seconds
      expect(find.textContaining('00:00:00:00'), findsOneWidget);
      expect(find.textContaining('0.00s / 0.00s'), findsOneWidget);
    });

    testWidgets('2. Timeline toolbar strip is positioned with editing tools and snapping toggle', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(mediaPlayerService: mockMediaPlayerService),
        ),
      );
      await tester.pumpAndSettle();

      // Editing tools in timeline toolbar
      expect(find.byTooltip('Undo (Ctrl+Z)'), findsOneWidget);
      expect(find.byTooltip('Redo (Ctrl+Y)'), findsOneWidget);
      expect(find.byTooltip('Split at Playhead (Ctrl+B)'), findsOneWidget);
      expect(find.byTooltip('Duplicate (Ctrl+D)'), findsOneWidget);
      expect(find.byTooltip('Delete (Del)'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Add Text'), findsOneWidget);
      expect(find.byTooltip('Captions & Subtitles'), findsOneWidget);
      expect(find.byTooltip('Fit Timeline'), findsOneWidget);

      // Snapping toggle
      final snapButton = find.byTooltip('Snapping Enabled (Click to Disable)');
      expect(snapButton, findsOneWidget);
      await tester.tap(snapButton);
      await tester.pumpAndSettle();

      // Verify tooltip updates
      expect(find.byTooltip('Snapping Disabled (Click to Enable)'), findsOneWidget);
    });

    testWidgets('3. Step Frame buttons navigate timeline by exact frame duration', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final projectWithClip = EditorProject(
        id: 'proj-step-frame',
        name: 'Step Frame Project',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'C:/media/test.mp4', type: 'video', durationSeconds: 10.0),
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
                sourceDuration: 10.0,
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
            initialProject: projectWithClip,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final nextFrameBtn = find.byTooltip('Next Frame (Right Arrow)');
      expect(nextFrameBtn, findsOneWidget);

      // Initial state: 00:00:00:00
      expect(find.textContaining('00:00:00:00'), findsOneWidget);

      // Tap next frame (1 frame at 30fps = 0.033s => 00:00:00:01)
      await tester.tap(nextFrameBtn);
      await tester.pumpAndSettle();
      expect(find.textContaining('00:00:00:01'), findsOneWidget);

      // Tap previous frame
      final prevFrameBtn = find.byTooltip('Previous Frame (Left Arrow)');
      await tester.tap(prevFrameBtn);
      await tester.pumpAndSettle();
      expect(find.textContaining('00:00:00:00'), findsOneWidget);
    });
  });

  group('Phase 6A.4.1 Batch 4: Project Save/Reopen State Invalidation Tests', () {
    late Directory tempDir;
    late ProjectStorageService storageService;
    late TimelineController timelineController;
    late MockMediaPlayerService mockPlayer;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('phase6a41_test_');
      storageService = ProjectStorageService();
      timelineController = TimelineController();
      mockPlayer = MockMediaPlayerService();
    });

    tearDown(() async {
      timelineController.dispose();
      mockPlayer.dispose();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('1. Empty timeline with imported media assets serializes and restores cleanly', () async {
      final project = EditorProject(
        id: 'proj-empty-timeline',
        name: 'Empty Timeline Project',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'C:/assets/vid1.mp4', type: 'video', durationSeconds: 15.0),
          MediaAsset(id: 'a2', path: 'C:/assets/aud1.mp3', type: 'audio', durationSeconds: 30.0),
        ],
        tracks: [
          TimelineTrack(id: 't-vid', type: 'video', clips: []),
          TimelineTrack(id: 't-aud', type: 'audio', clips: []),
        ],
      );

      await storageService.saveProject(project, tempDir.path);
      final loaded = await storageService.loadProject(tempDir.path);

      expect(loaded, isNotNull);
      expect(loaded!.mediaAssets.length, equals(2));
      expect(loaded.tracks.length, equals(2));
      expect(loaded.tracks[0].clips.isEmpty, isTrue);
      expect(loaded.tracks[1].clips.isEmpty, isTrue);
    });

    test('2. Playback controller safely resets stale caches when new project is loaded', () {
      final project1 = EditorProject(
        id: 'proj-1',
        name: 'Project 1',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'C:/assets/vid1.mp4', type: 'video', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(id: 'c1', mediaAssetId: 'a1', sourceDuration: 10.0, timelineStartTime: 0.0),
            ],
          ),
        ],
      );

      timelineController.setProject(project1);
      final playback = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: mockPlayer,
      );

      expect(playback.currentlyLoadedAssetPath, equals('C:/assets/vid1.mp4'));

      // Now create and load an empty project
      final project2 = EditorProject(
        id: 'proj-2',
        name: 'Project 2',
        mediaAssets: [],
        tracks: [
          TimelineTrack(id: 't-vid', type: 'video', clips: []),
        ],
      );

      timelineController.setProject(project2);

      // Stale loaded asset path must be cleared
      expect(playback.currentlyLoadedAssetPath, isNull);
      expect(playback.activeClip, isNull);

      playback.dispose();
    });
  });
}
