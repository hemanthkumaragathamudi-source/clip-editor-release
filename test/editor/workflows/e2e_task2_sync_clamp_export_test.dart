import 'dart:async';
import 'dart:io';

import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'package:clip_editor/editor/widgets/properties_panel.dart';
import 'package:clip_editor/editor/widgets/timeline_export_dialog.dart';
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:clip_editor/services/player_pool_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _FakePlayerService extends MockMediaPlayerService {
  final List<String> openedPaths = [];
  final List<Duration> seekPositions = [];
  final List<double> rateHistory = [];
  final List<double> volumeHistory = [];
  int playCallCount = 0;
  int pauseCallCount = 0;
  bool isPlaying = false;
  double currentRate = 1.0;
  double currentVolume = 1.0;
  Duration currentPosition = Duration.zero;
  bool disposed = false;

  @override
  void initialize() {}

  @override
  void dispose() {
    disposed = true;
  }

  @override
  void open(String path) {
    openedPaths.add(path);
  }

  @override
  Widget buildVideoWidget() => const SizedBox();

  @override
  void play() {
    playCallCount++;
    isPlaying = true;
  }

  @override
  void pause() {
    pauseCallCount++;
    isPlaying = false;
  }

  @override
  void seek(Duration position) {
    seekPositions.add(position);
    currentPosition = position;
  }

  @override
  double get volume => currentVolume;

  @override
  void setVolume(double volume) {
    currentVolume = volume.clamp(0.0, 1.0);
    volumeHistory.add(currentVolume);
  }

  @override
  Duration get position => currentPosition;

  @override
  double get playbackRate => currentRate;

  @override
  void setPlaybackRate(double rate) {
    currentRate = rate;
    rateHistory.add(rate);
  }

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration> get durationStream => const Stream.empty();

  @override
  Stream<bool> get isPlayingStream => const Stream.empty();
}

class _FakeExportBackendService extends BackendService {
  Map<String, dynamic>? lastProjectJson;
  String? lastOutputPath;
  Map<String, dynamic>? lastExportSettings;
  int renderCalls = 0;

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

  @override
  Future<Map<String, dynamic>> renderTimeline({
    required Map<String, dynamic> projectJson,
    required String outputPath,
    Map<String, dynamic>? exportSettings,
    bool overwrite = false,
  }) async {
    renderCalls++;
    lastProjectJson = projectJson;
    lastOutputPath = outputPath;
    lastExportSettings = exportSettings;
    return {
      'job_id': 'job-task2-$renderCalls',
      'status': 'completed',
      'progress': 100.0,
      'output_path': outputPath,
    };
  }

  @override
  Future<Map<String, dynamic>> getRenderJobStatus(String jobId) async {
    return {
      'job_id': jobId,
      'status': 'completed',
      'progress': 100.0,
      'output_path': lastOutputPath,
    };
  }
}

TimelineTrack _trackById(TimelineController controller, String id) {
  return controller.project!.tracks.firstWhere((t) => t.id == id);
}

Slider _findSliderForLabel(WidgetTester tester, String label) {
  final labelMatches = find.text(label);
  for (final labelElement in labelMatches.evaluate()) {
    final containerFinder = find.ancestor(
      of: find.byWidget(labelElement.widget),
      matching: find.byType(Column),
    );
    for (final element in containerFinder.evaluate()) {
      final sliderFinder = find.descendant(
        of: find.byWidget(element.widget),
        matching: find.byType(Slider),
      );
      if (sliderFinder.evaluate().length == 1) {
        return tester.widget<Slider>(sliderFinder.first);
      }
    }
  }
  fail('Could not find unique Slider for label "$label"');
}

void main() {
  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.physicalSize = const Size(1440, 900);
    binding.platformDispatcher.views.first.devicePixelRatio = 1.0;
  });

  tearDown(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.resetPhysicalSize();
    binding.platformDispatcher.views.first.resetDevicePixelRatio();
  });

  group('End-to-End Task 2A - Live Playback Synchronization', () {
    test(
      '1. Changing playbackSpeed during active playback updates video and audio players without hard seek or restart',
      () {
        final timelineController = TimelineController();
        final primaryPlayer = _FakePlayerService();
        final secondaryPlayer = _FakePlayerService();
        final audioPlayer = _FakePlayerService();
        final poolManager = PlayerPoolManager(
          playerFactory: () => secondaryPlayer,
        );

        final project = EditorProject(
          id: 'p-sync-speed',
          name: 'Sync Speed',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 20.0),
            MediaAsset(id: 'v2', path: 'v2.mp4', type: 'video', durationSeconds: 20.0),
            MediaAsset(id: 'a1', path: 'a1.mp3', type: 'audio', durationSeconds: 20.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-v1',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 15.0,
                  playbackSpeed: 1.0,
                ),
              ],
            ),
            TimelineTrack(
              id: 't-v2',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v2',
                  mediaAssetId: 'v2',
                  timelineStartTime: 0.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 15.0,
                  playbackSpeed: 1.0,
                ),
              ],
            ),
            TimelineTrack(
              id: 't-a1',
              type: 'audio',
              clips: [
                TimelineClip(
                  id: 'c-a1',
                  mediaAssetId: 'a1',
                  timelineStartTime: 0.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 15.0,
                  playbackSpeed: 1.0,
                ),
              ],
            ),
          ],
        );
        timelineController.setProject(project);

        final playback = TimelinePlaybackController(
          timelineController: timelineController,
          mediaPlayerService: primaryPlayer,
          poolManager: poolManager,
          audioPlayerFactory: () => audioPlayer,
        );

        playback.seek(2.0);
        playback.play();

        primaryPlayer.seekPositions.clear();
        secondaryPlayer.seekPositions.clear();
        audioPlayer.seekPositions.clear();
        primaryPlayer.rateHistory.clear();
        secondaryPlayer.rateHistory.clear();
        audioPlayer.rateHistory.clear();
        final primaryPlaysBefore = primaryPlayer.playCallCount;

        final v1 = _trackById(timelineController, 't-v1').clips.first;
        final v2 = _trackById(timelineController, 't-v2').clips.first;
        final a1 = _trackById(timelineController, 't-a1').clips.first;

        timelineController.selectClip('c-v1');
        timelineController.updateClipProperties(v1.copyWith(playbackSpeed: 1.5));
        timelineController.selectClip('c-v2');
        timelineController.updateClipProperties(v2.copyWith(playbackSpeed: 1.25));
        timelineController.selectClip('c-a1');
        timelineController.updateClipProperties(a1.copyWith(playbackSpeed: 1.75));

        expect(primaryPlayer.currentRate, closeTo(1.5, 0.001));
        expect(secondaryPlayer.currentRate, closeTo(1.25, 0.001));
        expect(audioPlayer.currentRate, closeTo(1.75, 0.001));

        // Same clip remains active -> no hard seek or extra play restart
        expect(primaryPlayer.seekPositions, isEmpty);
        expect(secondaryPlayer.seekPositions, isEmpty);
        expect(audioPlayer.seekPositions, isEmpty);
        expect(primaryPlayer.playCallCount, primaryPlaysBefore);
        expect(playback.isPlaying, isTrue);

        playback.dispose();
        timelineController.dispose();
      },
    );

    test(
      '2. Track hide/unhide and clip mute/volume apply immediately during active playback',
      () {
        final timelineController = TimelineController();
        final primaryPlayer = _FakePlayerService();
        final secondaryPlayer = _FakePlayerService();
        final audioPlayer = _FakePlayerService();
        final poolManager = PlayerPoolManager(
          playerFactory: () => secondaryPlayer,
        );

        final project = EditorProject(
          id: 'p-sync-hide',
          name: 'Sync Hide & Mute',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 20.0),
            MediaAsset(id: 'v2', path: 'v2.mp4', type: 'video', durationSeconds: 20.0),
            MediaAsset(id: 'a1', path: 'a1.mp3', type: 'audio', durationSeconds: 20.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-v1',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 15.0,
                  volume: 0.8,
                ),
              ],
            ),
            TimelineTrack(
              id: 't-v2',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v2',
                  mediaAssetId: 'v2',
                  timelineStartTime: 0.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 15.0,
                  volume: 0.7,
                ),
              ],
            ),
            TimelineTrack(
              id: 't-a1',
              type: 'audio',
              clips: [
                TimelineClip(
                  id: 'c-a1',
                  mediaAssetId: 'a1',
                  timelineStartTime: 0.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 15.0,
                  volume: 0.9,
                ),
              ],
            ),
          ],
        );
        timelineController.setProject(project);

        final playback = TimelinePlaybackController(
          timelineController: timelineController,
          mediaPlayerService: primaryPlayer,
          poolManager: poolManager,
          audioPlayerFactory: () => audioPlayer,
        );

        playback.seek(3.0);
        playback.play();
        expect(primaryPlayer.isPlaying, isTrue);
        expect(secondaryPlayer.isPlaying, isTrue);
        expect(audioPlayer.isPlaying, isTrue);
        expect(primaryPlayer.currentVolume, closeTo(0.8, 0.01));

        // Mute & volume change while playing
        final v1 = _trackById(timelineController, 't-v1').clips.first;
        final a1 = _trackById(timelineController, 't-a1').clips.first;
        timelineController.selectClip('c-v1');
        timelineController.updateClipProperties(v1.copyWith(isMuted: true));
        timelineController.selectClip('c-a1');
        timelineController.updateClipProperties(a1.copyWith(volume: 0.35));
        expect(primaryPlayer.currentVolume, closeTo(0.0, 0.001));
        expect(audioPlayer.currentVolume, closeTo(0.35, 0.01));

        // Unmute restores clip volume while playback continues
        timelineController.selectClip('c-v1');
        timelineController.updateClipProperties(
          _trackById(timelineController, 't-v1').clips.first.copyWith(isMuted: false),
        );
        expect(primaryPlayer.currentVolume, closeTo(0.8, 0.01));
        expect(playback.isPlaying, isTrue);

        // Hide primary, secondary, and audio tracks during playback
        timelineController.toggleTrackVisibility(_trackById(timelineController, 't-v1'));
        expect(playback.activeClip?.id, 'c-v2'); // t-v2 promoted to foreground
        expect(audioPlayer.isPlaying, isTrue);

        timelineController.toggleTrackVisibility(_trackById(timelineController, 't-v2'));
        expect(primaryPlayer.isPlaying, isFalse);
        expect(playback.activeClip, isNull);

        timelineController.toggleTrackVisibility(_trackById(timelineController, 't-a1'));
        expect(audioPlayer.isPlaying, isFalse);

        // Unhide all tracks -> resume at current playhead without restarting from 0
        audioPlayer.seekPositions.clear();
        timelineController.toggleTrackVisibility(_trackById(timelineController, 't-a1'));
        expect(audioPlayer.isPlaying, isTrue);
        expect(audioPlayer.seekPositions.isNotEmpty, isTrue);
        expect(audioPlayer.seekPositions.last.inMilliseconds, greaterThanOrEqualTo(2900));

        timelineController.toggleTrackVisibility(_trackById(timelineController, 't-v1'));
        expect(playback.activeClip?.id, 'c-v1');
        expect(primaryPlayer.isPlaying, isTrue);

        playback.dispose();
        timelineController.dispose();
      },
    );
  });

  group('End-to-End Task 2B - Property Slider Overlap Clamping', () {
    testWidgets(
      '3. Caption Start Time & Duration and Video Speed clamp against adjacent clips and support Undo/Redo',
      (WidgetTester tester) async {
        final controller = TimelineController();
        final project = EditorProject(
          id: 'p-clamp',
          name: 'Clamp Project',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 20.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-cap',
              type: 'caption',
              clips: [
                TimelineClip(
                  id: 'cap-prev',
                  mediaAssetId: '',
                  timelineStartTime: 0.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 1.0,
                  captionConfig: CaptionSegment(text: 'Prev', startOffset: 0.0, duration: 1.0),
                ),
                TimelineClip(
                  id: 'cap-mid',
                  mediaAssetId: '',
                  timelineStartTime: 2.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 2.0,
                  captionConfig: CaptionSegment(text: 'Mid', startOffset: 0.0, duration: 2.0),
                ),
                TimelineClip(
                  id: 'cap-next',
                  mediaAssetId: '',
                  timelineStartTime: 5.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 2.0,
                  captionConfig: CaptionSegment(text: 'Next', startOffset: 0.0, duration: 2.0),
                ),
              ],
            ),
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'vid-1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 4.0,
                  playbackSpeed: 1.0,
                ),
                TimelineClip(
                  id: 'vid-2',
                  mediaAssetId: 'v1',
                  timelineStartTime: 5.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 4.0,
                  playbackSpeed: 1.0,
                ),
              ],
            ),
          ],
        );
        controller.setProject(project);
        controller.markProjectSaved();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 340,
                height: 800,
                child: PropertiesPanel(controller: controller),
              ),
            ),
          ),
        );

        // Select middle caption [2.0, 4.0) between [0.0, 1.0) and [5.0, 7.0)
        controller.selectClip('cap-mid');
        await tester.pump();

        final capTrack = _trackById(controller, 't-cap');
        final startSlider = _findSliderForLabel(tester, 'Start Time');
        startSlider.onChangeStart?.call(2.0);
        startSlider.onChanged?.call(0.2); // would overlap cap-prev (ends at 1.0)
        await tester.pump();
        expect(controller.getSelectedClip()!.timelineStartTime, closeTo(1.0, 1e-6));

        startSlider.onChanged?.call(4.5); // would overlap cap-next (starts at 5.0)
        startSlider.onChangeEnd?.call(3.0);
        await tester.pump();
        var updatedMid = controller.getSelectedClip()!;
        expect(updatedMid.timelineStartTime, closeTo(3.0, 1e-6));
        expect(controller.hasOverlapOnTrack(capTrack, updatedMid), isFalse);
        expect(controller.hasUnsavedChanges, isTrue);

        // Undo reverts Start Time back to 2.0; Redo restores 3.0
        controller.undo();
        await tester.pump();
        expect(controller.getSelectedClip()!.timelineStartTime, closeTo(2.0, 1e-6));
        expect(controller.hasUnsavedChanges, isFalse);

        controller.redo();
        await tester.pump();
        expect(controller.getSelectedClip()!.timelineStartTime, closeTo(3.0, 1e-6));

        // Duration slider: clip is at [3.0, 5.0), next at 5.0 -> max duration is 2.0
        final durationSlider = _findSliderForLabel(tester, 'Duration');
        durationSlider.onChangeStart?.call(2.0);
        durationSlider.onChanged?.call(10.0);
        durationSlider.onChangeEnd?.call(2.0);
        await tester.pump();
        updatedMid = controller.getSelectedClip()!;
        expect(updatedMid.timelineDuration, closeTo(2.0, 1e-6));
        expect(updatedMid.timelineEndTime, closeTo(5.0, 1e-6));
        expect(controller.hasOverlapOnTrack(capTrack, updatedMid), isFalse);

        // Video Speed slider: vid-1 has sourceDuration=4.0 at start=0.0, vid-2 starts at 5.0.
        // Slowing below 0.8 (4.0 / 5.0) would push vid-1 end past 5.0.
        controller.selectClip('vid-1');
        await tester.pump();

        final vidTrack = _trackById(controller, 't-vid');
        final speedSlider = _findSliderForLabel(tester, 'Speed');
        speedSlider.onChangeStart?.call(1.0);
        speedSlider.onChanged?.call(0.5); // would make timelineDuration = 8.0 > 5.0
        speedSlider.onChangeEnd?.call(0.8);
        await tester.pump();

        final updatedVid1 = controller.getSelectedClip()!;
        expect(updatedVid1.playbackSpeed, closeTo(0.8, 1e-6));
        expect(updatedVid1.sourceDuration, closeTo(4.0, 1e-6));
        expect(updatedVid1.timelineDuration, closeTo(5.0, 1e-6));
        expect(controller.hasOverlapOnTrack(vidTrack, updatedVid1), isFalse);

        controller.dispose();
      },
    );

    testWidgets(
      '4. Non-placement properties such as Opacity and Volume remain unclamped across full range',
      (WidgetTester tester) async {
        final controller = TimelineController();
        final project = EditorProject(
          id: 'p-unclamped',
          name: 'Unclamped Props',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 20.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'vid-1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceStartTime: 0.0,
                  sourceDuration: 4.0,
                ),
                TimelineClip(
                  id: 'vid-2',
                  mediaAssetId: 'v1',
                  timelineStartTime: 4.0, // Zero gap
                  sourceStartTime: 0.0,
                  sourceDuration: 4.0,
                ),
              ],
            ),
          ],
        );
        controller.setProject(project);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 340,
                height: 900,
                child: PropertiesPanel(controller: controller),
              ),
            ),
          ),
        );

        controller.selectClip('vid-1');
        await tester.pump();

        final opacitySlider = _findSliderForLabel(tester, 'Opacity');
        opacitySlider.onChangeStart?.call(1.0);
        opacitySlider.onChanged?.call(0.25);
        opacitySlider.onChangeEnd?.call(0.25);
        await tester.pump();
        expect(controller.getSelectedClip()!.opacity, closeTo(0.25, 1e-6));

        final volumeSlider = _findSliderForLabel(tester, 'Volume');
        volumeSlider.onChangeStart?.call(1.0);
        volumeSlider.onChanged?.call(0.4);
        volumeSlider.onChangeEnd?.call(0.4);
        await tester.pump();
        expect(controller.getSelectedClip()!.volume, closeTo(0.4, 1e-6));

        controller.dispose();
      },
    );
  });

  group('End-to-End Task 2C - Export State Synchronization', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('e2e_task2_export_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<void> pumpEditor(
      WidgetTester tester, {
      required EditorProject project,
      required _FakeExportBackendService backendService,
      ProjectStorageService? storageService,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            initialProject: project,
            backendService: backendService,
            projectStorageService: storageService,
            mediaPlayerService: MockMediaPlayerService(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    EditorProject buildSampleProject() {
      return EditorProject(
        id: 'p-export-sync',
        name: 'Export Sync Project',
        mediaAssets: [],
        tracks: [
          TimelineTrack(
            id: 't-cap',
            type: 'caption',
            clips: [
              TimelineClip(
                id: 'c-cap',
                mediaAssetId: '',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 3.0,
                opacity: 1.0,
                captionConfig: CaptionSegment(
                  text: 'Hello',
                  startOffset: 0.0,
                  duration: 3.0,
                ),
              ),
            ],
          ),
        ],
      );
    }

    testWidgets(
      '5. Opening Export flushes pending uncommitted property edits so renderTimeline receives latest project state',
      (WidgetTester tester) async {
        final backend = _FakeExportBackendService();
        final project = buildSampleProject();
        await pumpEditor(tester, project: project, backendService: backend);

        final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
        final TimelineController controller = screenState.timelineController;
        controller.markProjectSaved();

        // Start a pending caption Duration preview without committing yet
        controller.selectClip('c-cap');
        await tester.pump();
        final durationSlider = _findSliderForLabel(tester, 'Duration');
        durationSlider.onChangeStart?.call(3.0);
        durationSlider.onChanged?.call(5.5);
        await tester.pump();
        expect(controller.canUndo, isFalse); // uncommitted preview session

        // Click Export toolbar button -> flushes pending property edit before dialog opens
        await tester.tap(find.text('Export'));
        await tester.pumpAndSettle();

        expect(find.byType(TimelineExportDialog), findsOneWidget);
        expect(controller.canUndo, isTrue);
        expect(controller.getSelectedClip()!.timelineDuration, closeTo(5.5, 1e-6));

        // Confirm export using unique output path in tempDir
        final outPath = '${tempDir.path}${Platform.pathSeparator}flushed.mp4';
        await tester.enterText(
          find.descendant(
            of: find.byType(TimelineExportDialog),
            matching: find.byType(TextField),
          ),
          outPath,
        );
        await tester.tap(
          find.descendant(
            of: find.byType(TimelineExportDialog),
            matching: find.text('Export Video'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        expect(backend.renderCalls, 1);
        final sentTracks = backend.lastProjectJson!['tracks'] as List<dynamic>;
        final sentClip =
            (sentTracks.first['clips'] as List<dynamic>).first as Map<String, dynamic>;
        expect(sentClip['sourceDuration'], closeTo(5.5, 1e-6));
      },
    );

    testWidgets(
      '6. Canceling Export or exporting with unchanged defaults preserves exportSettings and dirty state',
      (WidgetTester tester) async {
        final backend = _FakeExportBackendService();
        final project = buildSampleProject();
        await pumpEditor(tester, project: project, backendService: backend);

        final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
        final TimelineController controller = screenState.timelineController;
        controller.markProjectSaved();
        expect(controller.hasUnsavedChanges, isFalse);

        // Open Export, toggle 9:16, 720p, 60 FPS, then Cancel
        await tester.tap(find.text('Export'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('9:16 Vertical'));
        await tester.pump();
        await tester.tap(find.text('720p (720x1280)'));
        await tester.tap(find.text('60 FPS'));
        await tester.pump();

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(project.exportSettings, isNull);
        expect(controller.hasUnsavedChanges, isFalse);
        expect(backend.renderCalls, 0);

        // Open Export and confirm unchanged defaults (1080p, 16:9, 30 FPS)
        await tester.tap(find.text('Export'));
        await tester.pumpAndSettle();
        final outPath = '${tempDir.path}${Platform.pathSeparator}default.mp4';
        await tester.enterText(
          find.descendant(
            of: find.byType(TimelineExportDialog),
            matching: find.byType(TextField),
          ),
          outPath,
        );
        await tester.tap(
          find.descendant(
            of: find.byType(TimelineExportDialog),
            matching: find.text('Export Video'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        expect(backend.renderCalls, 1);
        expect(controller.hasUnsavedChanges, isFalse);
      },
    );

    testWidgets(
      '7. Confirming changed Export settings updates project, dirty state, Preview aspect ratio, PropertiesPanel, and survives Save/Reload',
      (WidgetTester tester) async {
        final backend = _FakeExportBackendService();
        final storage = ProjectStorageService();
        final project = buildSampleProject();
        await pumpEditor(
          tester,
          project: project,
          backendService: backend,
          storageService: storage,
        );

        final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
        final TimelineController controller = screenState.timelineController;
        controller.markProjectSaved();

        // Deselect clips so PropertiesPanel displays Project Settings -> Export Configuration
        controller.clearSelection();
        await tester.pump();
        expect(find.text('1920 x 1080'), findsOneWidget);
        expect(find.text('30 fps'), findsOneWidget);

        final AspectRatio initialAspect = tester.widget<AspectRatio>(
          find.byType(AspectRatio),
        );
        expect(initialAspect.aspectRatio, closeTo(16 / 9, 0.001));

        // Open Export, choose 9:16 + 720p + 60 FPS -> 720 x 1280 @ 60 fps, and confirm
        await tester.tap(find.text('Export'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('9:16 Vertical'));
        await tester.pump();
        await tester.tap(find.text('720p (720x1280)'));
        await tester.tap(find.text('60 FPS'));
        final outPath = '${tempDir.path}${Platform.pathSeparator}vertical.mp4';
        await tester.enterText(
          find.descendant(
            of: find.byType(TimelineExportDialog),
            matching: find.byType(TextField),
          ),
          outPath,
        );
        await tester.pump();

        await tester.tap(
          find.descendant(
            of: find.byType(TimelineExportDialog),
            matching: find.text('Export Video'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        // Close dialog after simulated completion
        if (find.text('Close').evaluate().isNotEmpty) {
          await tester.tap(find.text('Close'));
          await tester.pumpAndSettle();
        }

        expect(backend.renderCalls, 1);
        expect(backend.lastExportSettings, {
          'format': 'mp4',
          'resolutionWidth': 720,
          'resolutionHeight': 1280,
          'fps': 60,
        });
        expect(backend.lastProjectJson!['exportSettings'], {
          'format': 'mp4',
          'resolutionWidth': 720,
          'resolutionHeight': 1280,
          'fps': 60,
        });

        expect(project.exportSettings?.resolutionWidth, 720);
        expect(project.exportSettings?.resolutionHeight, 1280);
        expect(project.exportSettings?.fps, 60);
        expect(controller.hasUnsavedChanges, isTrue);

        // Preview aspect ratio and PropertiesPanel updated in sync
        final AspectRatio updatedAspect = tester.widget<AspectRatio>(
          find.byType(AspectRatio),
        );
        expect(updatedAspect.aspectRatio, closeTo(720 / 1280, 0.001));
        expect(find.text('720 x 1280'), findsOneWidget);
        expect(find.text('60 fps'), findsOneWidget);

        // Save to disk and reload in a fresh VideoEditorScreen
        final EditorProject? reloaded = await tester.runAsync<EditorProject?>(() async {
          final projectDir = Directory(
            '${tempDir.path}${Platform.pathSeparator}saved_proj',
          );
          await projectDir.create(recursive: true);
          await storage.saveProject(project, projectDir.path);
          return storage.loadProject(projectDir.path);
        });
        expect(reloaded, isNotNull);
        expect(reloaded!.exportSettings?.resolutionWidth, 720);
        expect(reloaded.exportSettings?.resolutionHeight, 1280);
        expect(reloaded.exportSettings?.fps, 60);

        await pumpEditor(
          tester,
          project: reloaded,
          backendService: backend,
          storageService: storage,
        );

        final AspectRatio reloadedAspect = tester.widget<AspectRatio>(
          find.byType(AspectRatio),
        );
        expect(reloadedAspect.aspectRatio, closeTo(720 / 1280, 0.001));
        expect(find.text('720 x 1280'), findsOneWidget);
        expect(find.text('60 fps'), findsOneWidget);
      },
    );
  });
}
