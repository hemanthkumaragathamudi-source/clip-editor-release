import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/theme/editor_theme.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_clip_widget.dart';
import 'package:clip_editor/editor/widgets/timeline_playhead.dart';
import 'package:clip_editor/editor/widgets/timeline_ruler.dart';
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

class _FakeBackendService extends BackendService {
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

EditorProject _buildVisualTestProject({bool missingVideo = false}) {
  return EditorProject(
    id: 'proj-vis-6b',
    name: 'Visual Timeline Test',
    mediaAssets: [
      MediaAsset(
        id: 'asset-v1',
        path: 'C:/media/intro_clip.mp4',
        type: 'video',
        durationSeconds: 10.0,
        isMissing: missingVideo,
      ),
      MediaAsset(
        id: 'asset-a1',
        path: 'C:/media/bgm_track.mp3',
        type: 'audio',
        durationSeconds: 10.0,
        isMissing: true,
        waveformPeaks: [0.2, 0.7, 0.4, 0.9],
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 't-vid',
        type: 'video',
        clips: [
          TimelineClip(
            id: 'c-vid',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 0.0,
            sourceDuration: 6.0,
          ),
        ],
      ),
      TimelineTrack(
        id: 't-aud',
        type: 'audio',
        clips: [
          TimelineClip(
            id: 'c-aud',
            mediaAssetId: 'asset-a1',
            timelineStartTime: 0.0,
            sourceDuration: 5.0,
          ),
        ],
      ),
      TimelineTrack(
        id: 't-cap',
        type: 'caption',
        clips: [
          TimelineClip(
            id: 'c-cap',
            mediaAssetId: '',
            timelineStartTime: 0.0,
            sourceDuration: 3.0,
            captionConfig: CaptionSegment(
              text: 'Hello Captions',
              startOffset: 0.0,
              duration: 3.0,
            ),
          ),
        ],
      ),
      TimelineTrack(
        id: 't-txt',
        type: 'text',
        clips: [
          TimelineClip(
            id: 'c-txt',
            mediaAssetId: '',
            timelineStartTime: 0.0,
            sourceDuration: 4.0,
            textConfig: TextOverlay(text: 'Title Card'),
          ),
        ],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 6B - Visual Timeline Improvements', () {
    testWidgets('1. Track headers and lanes align 1:1 vertically and display type accents & muted/hidden dimming', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _buildVisualTestProject();
      final controller = TimelineController()..setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: EditorTheme.darkTheme,
          home: Scaffold(
            body: SizedBox(
              height: 400,
              child: InteractiveTimeline(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final track in project.tracks) {
        final headerRect = tester.getRect(
          find.byKey(ValueKey('track_header_${track.id}')),
        );
        final laneRect = tester.getRect(
          find.byKey(ValueKey('track_lane_${track.id}')),
        );
        expect(headerRect.height, equals(TimelineTheme.trackHeight));
        expect(laneRect.height, equals(TimelineTheme.trackHeight));
        expect(headerRect.top, closeTo(laneRect.top, 0.01));
        expect(headerRect.bottom, closeTo(laneRect.bottom, 0.01));

        final headerContainer = tester.widget<Container>(
          find.byKey(ValueKey('track_header_${track.id}')),
        );
        final border = (headerContainer.decoration as BoxDecoration).border as Border;
        expect(border.left.color, equals(TimelineTheme.trackColor(track.type)));
      }

      // Muted/hidden track visually dims its clip without blocking selection
      controller.toggleTrackMute(project.tracks[1]);
      controller.toggleTrackVisibility(project.tracks[2]);
      await tester.pump();

      final mutedClip = tester.widget<TimelineClipWidget>(
        find.byWidgetPredicate(
          (w) => w is TimelineClipWidget && w.clip.id == 'c-aud',
        ),
      );
      final hiddenClip = tester.widget<TimelineClipWidget>(
        find.byWidgetPredicate(
          (w) => w is TimelineClipWidget && w.clip.id == 'c-cap',
        ),
      );
      expect(mutedClip.visualOpacity, lessThan(1.0));
      expect(hiddenClip.visualOpacity, lessThan(mutedClip.visualOpacity));

      // Still selectable and editable on muted/hidden tracks
      await tester.tap(find.text('bgm_track.mp3'));
      await tester.pump();
      expect(controller.isClipSelected('c-aud'), isTrue);
    });

    testWidgets('2. Clips show readable filenames, type icons, missing-media badges, and handle narrow widths without overflow', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _buildVisualTestProject(missingVideo: true);
      // Add an ultra-narrow clip (0.15s = 15px at 100px/s) on video track
      project.tracks[0].clips.add(
        TimelineClip(
          id: 'c-narrow',
          mediaAssetId: 'asset-v1',
          timelineStartTime: 7.0,
          sourceDuration: 0.15,
        ),
      );

      final controller = TimelineController()..setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: EditorTheme.darkTheme,
          home: Scaffold(
            body: SizedBox(
              height: 400,
              child: InteractiveTimeline(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Filename labels for video & audio + text/caption labels + type icons
      expect(find.text('intro_clip.mp4'), findsOneWidget);
      expect(find.text('bgm_track.mp3'), findsOneWidget);
      expect(find.text('Hello Captions'), findsWidgets);
      expect(find.text('Title Card'), findsWidgets);
      expect(find.byIcon(Icons.videocam), findsOneWidget);
      expect(find.byIcon(Icons.audiotrack), findsOneWidget);
      expect(find.byIcon(Icons.subtitles), findsOneWidget);
      expect(find.byIcon(Icons.title), findsOneWidget);

      // Missing-media badges rendered for missing video clip & missing audio clip
      expect(
        find.byKey(const ValueKey('clip_missing_badge_c-vid')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('clip_missing_badge_c-aud')),
        findsOneWidget,
      );

      // Narrow clip renders cleanly and remains selectable via tap
      final narrowClipFinder = find.byWidgetPredicate(
        (w) => w is TimelineClipWidget && w.clip.id == 'c-narrow',
      );
      expect(narrowClipFinder, findsOneWidget);
      await tester.tap(narrowClipFinder);
      await tester.pump();
      expect(controller.isClipSelected('c-narrow'), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('3. Playhead cap pointer renders and preserves handle drag/hover region', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _buildVisualTestProject();
      final controller = TimelineController()..setProject(project);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: EditorTheme.darkTheme,
          home: Scaffold(
            body: SizedBox(
              height: 400,
              child: InteractiveTimeline(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TimelinePlayhead), findsOneWidget);
      expect(find.byKey(const ValueKey('timeline_playhead_cap')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('timeline_playhead_handle_mouse_region')),
        findsOneWidget,
      );
    });

    test('4a. Ruler tick interval and sub-second timestamp formatting', () {
      expect(RulerPainter.resolveTickIntervals(5), equals((majorSeconds: 60.0, minorSubdivisions: 4)));
      expect(RulerPainter.resolveTickIntervals(100), equals((majorSeconds: 1.0, minorSubdivisions: 5)));
      expect(RulerPainter.resolveTickIntervals(200), equals((majorSeconds: 0.5, minorSubdivisions: 5)));

      expect(RulerPainter.formatTimestamp(5.0, showSubSeconds: false), equals('00:05'));
      expect(RulerPainter.formatTimestamp(1.5, showSubSeconds: true), equals('00:01.5'));
      expect(RulerPainter.formatTimestamp(62.4, showSubSeconds: true), equals('01:02.4'));
    });

    testWidgets('4b. VideoEditorScreen toolbar displays live zoom readout without overflow at supported desktop sizes', (tester) async {
      for (final size in const [Size(1024, 768), Size(1400, 900)]) {
        await tester.binding.setSurfaceSize(size);

        final project = _buildVisualTestProject(missingVideo: true);
        await tester.pumpWidget(
          MaterialApp(
            home: VideoEditorScreen(
              mediaPlayerService: MockMediaPlayerService(),
              backendService: _FakeBackendService(),
              initialProject: project,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('timeline_zoom_readout')), findsOneWidget);
        expect(find.text('100%'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await tester.tap(find.byTooltip('Zoom In'));
      await tester.pumpAndSettle();
      expect(find.text('120%'), findsOneWidget);

      await tester.tap(find.byTooltip('Zoom Out'));
      await tester.pumpAndSettle();
      expect(find.text('96%'), findsOneWidget);

      await tester.binding.setSurfaceSize(null);
    });
  });
}
