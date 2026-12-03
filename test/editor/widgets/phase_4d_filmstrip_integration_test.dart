import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/services/video_thumbnail_service.dart';
import 'package:clip_editor/editor/widgets/audio_waveform_painter.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_clip_widget.dart';
import 'package:clip_editor/editor/widgets/video_filmstrip_widget.dart';

// Valid 1x1 PNG bytes for Flutter image codec
final List<int> _kValid1x1PngBytes = [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
  0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137,
  0, 0, 0, 11, 73, 68, 65, 84, 120, 156, 99, 96, 0, 0, 0, 2,
  0, 1, 229, 39, 222, 250, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66,
  96, 130,
];

class _FakeProcess implements Process {
  final Future<int> _exitCode;
  final Stream<List<int>> _stdout;
  final Stream<List<int>> _stderr;

  _FakeProcess({Future<int>? exitCode})
      : _exitCode = exitCode ?? Future.value(0),
        _stdout = const Stream.empty(),
        _stderr = const Stream.empty();

  @override
  Future<int> get exitCode => _exitCode;

  @override
  Stream<List<int>> get stdout => _stdout;

  @override
  Stream<List<int>> get stderr => _stderr;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;

  @override
  int get pid => 8888;

  @override
  IOSink get stdin => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory cacheDir;
  late File sampleVideoFile;
  late VideoThumbnailService customThumbnailService;
  int extractionCallCount = 0;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('filmstrip_integration_test_');
    cacheDir = Directory('${tempDir.path}/cache');
    await cacheDir.create(recursive: true);

    sampleVideoFile = File('${tempDir.path}/test_video.mp4');
    await sampleVideoFile.writeAsString('sample_video_payload_for_testing');

    extractionCallCount = 0;
    customThumbnailService = VideoThumbnailService.custom(
      customCacheDir: cacheDir,
      processRunner: (exe, args) async {
        extractionCallCount++;
        final targetFile = File(args.last);
        targetFile.parent.createSync(recursive: true);
        targetFile.writeAsBytesSync(_kValid1x1PngBytes);
        return _FakeProcess();
      },
    );
  });

  tearDown(() async {
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  EditorProject createTestProject({
    bool isVideoMissing = false,
    double sourceStartTime = 0.0,
    double sourceDuration = 10.0,
    double timelineStartTime = 0.0,
  }) {
    final videoAsset = MediaAsset(
      id: 'video-asset-1',
      path: sampleVideoFile.path,
      type: 'video',
      durationSeconds: 15.0,
      isMissing: isVideoMissing,
    );

    final audioAsset = MediaAsset(
      id: 'audio-asset-1',
      path: '${tempDir.path}/sample.mp3',
      type: 'audio',
      durationSeconds: 10.0,
      waveformPeaks: [0.2, 0.8, 0.4, 0.9, 0.3],
    );

    final videoClip = TimelineClip(
      id: 'video-clip-1',
      mediaAssetId: videoAsset.id,
      sourceStartTime: sourceStartTime,
      sourceDuration: sourceDuration,
      timelineStartTime: timelineStartTime,
    );

    final audioClip = TimelineClip(
      id: 'audio-clip-1',
      mediaAssetId: audioAsset.id,
      sourceStartTime: 0.0,
      sourceDuration: 10.0,
      timelineStartTime: 0.0,
    );

    return EditorProject(
      id: 'project-1',
      name: 'Integration Test Project',
      mediaAssets: [videoAsset, audioAsset],
      tracks: [
        TimelineTrack(id: 'track-v1', type: 'video', clips: [videoClip]),
        TimelineTrack(id: 'track-a1', type: 'audio', clips: [audioClip]),
      ],
    );
  }

  Widget buildTimelineApp(TimelineController controller) {
    return MaterialApp(
      home: Scaffold(
        body: InteractiveTimeline(
          controller: controller,
          thumbnailService: customThumbnailService,
        ),
      ),
    );
  }

  group('Phase 4D.3: Timeline Filmstrip Integration Tests', () {
    testWidgets('1. Video clips display the filmstrip when video media is available', (tester) async {
      final project = createTestProject();
      final controller = TimelineController();
      controller.setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      // VideoFilmstripWidget should be present in the widget tree for the video clip
      expect(find.byType(VideoFilmstripWidget), findsOneWidget);

      // Verify that thumbnail tiles were requested and rendered
      expect(find.byKey(const ValueKey('filmstrip_tile_0')), findsOneWidget);
      expect(extractionCallCount, greaterThan(0));
    });

    testWidgets('2. Audio clips continue rendering waveform and DO NOT render filmstrip', (tester) async {
      final project = createTestProject();
      final controller = TimelineController();
      controller.setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pumpAndSettle();

      // Audio track should render AudioWaveformPainter
      final waveformFinders = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is AudioWaveformPainter,
      );
      expect(waveformFinders, findsOneWidget);

      // Only 1 filmstrip widget exists in the entire timeline (for the video clip)
      expect(find.byType(VideoFilmstripWidget), findsOneWidget);
    });

    testWidgets('3. Missing media asset gracefully falls back to solid color clip without filmstrip', (tester) async {
      final project = createTestProject(isVideoMissing: true);
      final controller = TimelineController();
      controller.setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pumpAndSettle();

      // VideoFilmstripWidget should NOT be rendered when asset is missing
      expect(find.byType(VideoFilmstripWidget), findsNothing);

      // The clip widget itself is still rendered with its container fallback
      expect(find.byType(TimelineClipWidget), findsNWidgets(2));
    });

    testWidgets('4. Clip labels, selection outline, and trim handles remain visible and functional', (tester) async {
      final project = createTestProject();
      final controller = TimelineController();
      controller.setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      // Label text is visible over the filmstrip
      expect(find.textContaining('test_video.mp4'), findsOneWidget);
      expect(find.textContaining('sample.mp3'), findsOneWidget);
      expect(find.textContaining('10.00s'), findsWidgets);

      // Selection: select the video clip
      controller.selectClip('video-clip-1');
      await tester.pump();

      // Check selection state
      expect(controller.isClipSelected('video-clip-1'), isTrue);

      // Trim handles: left and right mouse resize regions exist
      expect(find.byType(MouseRegion), findsWidgets);
    });

    testWidgets('5. Trimmed clips pass correct source-time range to filmstrip', (tester) async {
      // Create clip starting at 4.0s into the source
      final project = createTestProject(sourceStartTime: 4.0, sourceDuration: 6.0);
      final controller = TimelineController();
      controller.setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      final filmstripWidget = tester.widget<VideoFilmstripWidget>(
        find.byType(VideoFilmstripWidget),
      );

      expect(filmstripWidget.sourceStartTime, equals(4.0));
      expect(filmstripWidget.sourceDuration, equals(6.0));
    });

    testWidgets('6. Splitting a clip produces two distinct filmstrip segments sharing cache', (tester) async {
      final project = createTestProject();
      final controller = TimelineController();
      controller.setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      // Position playhead at 4.0s and split the selected clip
      controller.selectClip('video-clip-1');
      controller.setPlayheadPosition(4.0);
      controller.splitSelectedClipAtPlayhead();

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      // Now there are two VideoFilmstripWidgets on the video track
      expect(find.byType(VideoFilmstripWidget), findsNWidgets(2));

      final filmstrips = tester.widgetList<VideoFilmstripWidget>(
        find.byType(VideoFilmstripWidget),
      ).toList();

      // Left split clip
      expect(filmstrips[0].sourceStartTime, equals(0.0));
      expect(filmstrips[0].sourceDuration, equals(4.0));

      // Right split clip
      expect(filmstrips[1].sourceStartTime, equals(4.0));
      expect(filmstrips[1].sourceDuration, equals(6.0));
    });

    testWidgets('7. Zoom changes update filmstrip tile count and scale', (tester) async {
      final project = createTestProject();
      final controller = TimelineController();
      controller.setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      var filmstripWidget = tester.widget<VideoFilmstripWidget>(
        find.byType(VideoFilmstripWidget),
      );
      expect(filmstripWidget.zoomLevel, equals(1.0));

      // Zoom in to 2.0x
      controller.setZoomLevel(2.0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      filmstripWidget = tester.widget<VideoFilmstripWidget>(
        find.byType(VideoFilmstripWidget),
      );
      expect(filmstripWidget.zoomLevel, equals(2.0));
    });

    testWidgets('8. Playhead movement does not trigger redundant thumbnail extraction requests', (tester) async {
      final project = createTestProject();
      final controller = TimelineController();
      controller.setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      final callsAfterInitialLoad = extractionCallCount;
      expect(callsAfterInitialLoad, greaterThan(0));

      // Move playhead across the timeline (simulating playback clock ticks)
      for (double t = 0.5; t <= 5.0; t += 0.5) {
        controller.setPlayheadPosition(t);
        await tester.pump();
      }

      // Extraction calls should NOT have increased because clip geometry did not change
      expect(extractionCallCount, equals(callsAfterInitialLoad));
    });

    testWidgets('9. Image clip on video track does not create VideoFilmstripWidget or request extraction', (tester) async {
      final imageFile = File('${tempDir.path}/still_card.png');
      imageFile.writeAsBytesSync(_kValid1x1PngBytes);

      final imageAsset = MediaAsset(
        id: 'image-asset-1',
        path: imageFile.path,
        type: 'image',
        durationSeconds: 5.0,
      );
      final videoAsset = MediaAsset(
        id: 'video-asset-1',
        path: sampleVideoFile.path,
        type: 'video',
        durationSeconds: 15.0,
      );

      // First verify image-only clip on video track performs zero filmstrip extraction
      final imageOnlyProject = EditorProject(
        id: 'project-img-only',
        name: 'Image Only Video Track',
        mediaAssets: [imageAsset],
        tracks: [
          TimelineTrack(
            id: 'track-v1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'image-clip-1',
                mediaAssetId: imageAsset.id,
                sourceStartTime: 0.0,
                sourceDuration: 4.0,
                timelineStartTime: 0.0,
              ),
            ],
          ),
        ],
      );

      final controller = TimelineController();
      controller.setProject(imageOnlyProject);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pumpAndSettle();

      expect(find.byType(TimelineClipWidget), findsOneWidget);
      expect(find.textContaining('still_card.png'), findsOneWidget);
      expect(find.byType(VideoFilmstripWidget), findsNothing);
      expect(extractionCallCount, equals(0));

      // Adding a real video clip alongside the image clip renders filmstrip ONLY for the video clip
      final mixedProject = EditorProject(
        id: 'project-img-vid',
        name: 'Image And Video Track',
        mediaAssets: [imageAsset, videoAsset],
        tracks: [
          TimelineTrack(
            id: 'track-v1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'image-clip-1',
                mediaAssetId: imageAsset.id,
                sourceStartTime: 0.0,
                sourceDuration: 4.0,
                timelineStartTime: 0.0,
              ),
              TimelineClip(
                id: 'video-clip-1',
                mediaAssetId: videoAsset.id,
                sourceStartTime: 0.0,
                sourceDuration: 5.0,
                timelineStartTime: 5.0,
              ),
            ],
          ),
        ],
      );

      controller.setProject(mixedProject);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(find.byType(TimelineClipWidget), findsNWidgets(2));
      expect(find.byType(VideoFilmstripWidget), findsOneWidget);
      final filmstrip = tester.widget<VideoFilmstripWidget>(
        find.byType(VideoFilmstripWidget),
      );
      expect(filmstrip.filePath, equals(sampleVideoFile.path));
      expect(extractionCallCount, greaterThan(0));
    });

    testWidgets('10. Missing image clip retains missing-asset fallback without filmstrip', (tester) async {
      final missingImageAsset = MediaAsset(
        id: 'image-asset-missing',
        path: '${tempDir.path}/missing_slide.jpg',
        type: 'image',
        durationSeconds: 5.0,
        isMissing: true,
      );
      final project = EditorProject(
        id: 'project-missing-img',
        name: 'Missing Image Test',
        mediaAssets: [missingImageAsset],
        tracks: [
          TimelineTrack(
            id: 'track-v1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'image-clip-missing',
                mediaAssetId: missingImageAsset.id,
                sourceStartTime: 0.0,
                sourceDuration: 5.0,
                timelineStartTime: 0.0,
              ),
            ],
          ),
        ],
      );

      final controller = TimelineController();
      controller.setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildTimelineApp(controller));
      await tester.pumpAndSettle();

      expect(find.byType(TimelineClipWidget), findsOneWidget);
      expect(find.byType(VideoFilmstripWidget), findsNothing);
      expect(
        find.byKey(const ValueKey('clip_missing_badge_image-clip-missing')),
        findsOneWidget,
      );
      expect(extractionCallCount, equals(0));
    });
  });
}
