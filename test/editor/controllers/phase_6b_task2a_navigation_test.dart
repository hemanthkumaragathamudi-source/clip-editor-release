import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/theme/editor_theme.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/screens/home_screen.dart';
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

EditorProject _createNavigationProject({double durationSeconds = 30.0}) {
  return EditorProject(
    id: 'proj-6b-2a',
    name: 'Navigation Project',
    mediaAssets: [
      MediaAsset(
        id: 'asset-v1',
        path: 'C:/media/v1.mp4',
        type: 'video',
        durationSeconds: durationSeconds,
        isMissing: true,
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 't-vid',
        type: 'video',
        clips: [
          TimelineClip(
            id: 'clip-1',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 0.0,
            sourceDuration: durationSeconds,
          ),
        ],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 6B Task 2A - Timeline Navigation & Viewport Correctness', () {
    test('1. fitTimeline preserves unit-test formula and rejects invalid widths', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      controller.setProject(_createNavigationProject(durationSeconds: 5.0));

      controller.setScrollOffset(120.0);
      controller.fitTimeline(1000.0);
      expect(controller.zoomLevel, closeTo(1.9, 1e-6));
      expect(controller.scrollOffset, equals(0.0));

      // Invalid widths must not corrupt zoom or scrollOffset
      controller.setScrollOffset(50.0);
      controller.fitTimeline(0.0);
      controller.fitTimeline(-100.0);
      controller.fitTimeline(double.nan);
      controller.fitTimeline(double.infinity);
      expect(controller.zoomLevel, closeTo(1.9, 1e-6));
      expect(controller.scrollOffset, equals(50.0));
    });

    testWidgets('1b. Fit Timeline toolbar uses measured tracks viewport width excluding 130px track header', (tester) async {
      // Total width 1130px -> InteractiveTimeline tracks viewport = 1130 - 130 = 1000px
      await tester.binding.setSurfaceSize(const Size(1130, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createNavigationProject(durationSeconds: 20.0);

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

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      expect(controller.timelineViewportWidth, equals(1000.0));

      // Scroll away before fitting to confirm reset
      controller.setZoomLevel(2.0);
      controller.setScrollOffset(400.0);

      await tester.tap(find.byTooltip('Fit Timeline'));
      await tester.pumpAndSettle();

      // 1000.0 / (20.0 * 100.0) * 0.95 = 0.475 (content width = 950px <= 1000px viewport)
      expect(controller.zoomLevel, closeTo(0.475, 1e-6));
      expect(controller.scrollOffset, equals(0.0));
      expect(
        20.0 * TimelineTheme.defaultPixelsPerSecond * controller.zoomLevel,
        lessThanOrEqualTo(controller.timelineViewportWidth),
      );
    });

    testWidgets('1c. Fit Timeline prefers narrower measured InteractiveTimeline width over window width', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = TimelineController();
      addTearDown(controller.dispose);
      controller.setProject(_createNavigationProject(durationSeconds: 20.0));

      // InteractiveTimeline inside 630px box -> tracks viewport = 630 - 130 = 500px
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 630.0,
              height: 300.0,
              child: InteractiveTimeline(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(controller.timelineViewportWidth, equals(500.0));
      controller.fitTimeline(controller.timelineViewportWidth);
      expect(controller.zoomLevel, closeTo(500.0 / (20.0 * 100.0) * 0.95, 1e-6));
      expect(controller.scrollOffset, equals(0.0));
    });

    testWidgets('2. Home and End scroll timeline viewport to reveal off-screen playhead', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1130, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createNavigationProject(durationSeconds: 30.0);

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

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      // Start at 0s -> End jumps to 30.0s (3000px > 1000px viewport), clamping scroll to maxScroll (2000px)
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pumpAndSettle();
      expect(controller.playheadPosition, equals(30.0));
      expect(controller.scrollOffset, equals(2000.0));

      // Home jumps to 0.0s (0px < 2000px), scrolling cleanly back to 0.0
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pumpAndSettle();
      expect(controller.playheadPosition, equals(0.0));
      expect(controller.scrollOffset, equals(0.0));
    });

    testWidgets('3. Frame-step and J navigation scroll forward and backward when playhead leaves viewport', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1130, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createNavigationProject(durationSeconds: 30.0);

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

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      // Frame-step forward past right viewport edge (1000px = 10.0s)
      controller.setScrollOffset(0.0);
      controller.setPlayheadPosition(9.99);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();

      final double afterRightPx = controller.playheadPosition * 100.0;
      expect(afterRightPx, greaterThan(1000.0));
      expect(controller.scrollOffset, closeTo(afterRightPx - 1000.0 + 24.0, 1e-4));

      // Frame-step backward past left viewport edge
      controller.setScrollOffset(1005.0);
      controller.setPlayheadPosition(10.06);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle(); // 10.0267s = 1002.67px < 1005.0px -> scrolls left

      final double afterLeftPx = controller.playheadPosition * 100.0;
      expect(afterLeftPx, lessThan(1005.0));
      final double expectedAfterLeftScroll = afterLeftPx - 24.0;
      expect(controller.scrollOffset, closeTo(expectedAfterLeftScroll, 1e-4));

      // Subsequent frame-step while already inside visible range does not scroll again
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(controller.scrollOffset, closeTo(expectedAfterLeftScroll, 1e-4));

      // J key jumps -1.0s left past viewport edge and reveals playhead with margin
      controller.setScrollOffset(1200.0);
      controller.setPlayheadPosition(12.2);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.pumpAndSettle();

      expect(controller.playheadPosition, closeTo(11.2, 1e-6));
      expect(controller.scrollOffset, closeTo(1120.0 - 24.0, 1e-4));
    });

    test('4. No scroll change or listener notification occurs when playhead is already visible', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      controller.setProject(_createNavigationProject(durationSeconds: 30.0));
      controller.updateViewportWidth(1000.0);
      controller.setScrollOffset(500.0); // [500, 1500] px -> [5.0s, 15.0s]
      controller.setPlayheadPosition(8.0);

      int notifyCount = 0;
      controller.addListener(() => notifyCount++);

      controller.stepFrame(1, fps: 30.0);
      controller.stepFrame(-1, fps: 30.0);
      controller.ensurePlayheadVisible();

      expect(controller.scrollOffset, equals(500.0));
      expect(notifyCount, equals(0));
    });

    test('5. Scroll offset clamps strictly within [0.0, maxScroll] at start and end boundaries', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      controller.setProject(_createNavigationProject(durationSeconds: 20.0));
      controller.updateViewportWidth(1000.0);

      // Near left edge: 0.10s = 10px -> (10 - 24) clamps to 0.0
      controller.setScrollOffset(500.0);
      controller.setPlayheadPosition(0.10);
      controller.ensurePlayheadVisible();
      expect(controller.scrollOffset, equals(0.0));

      // Near right edge: 19.95s = 1995px -> (1995 - 1000 + 24) = 1019 clamps to maxScroll (1000.0)
      controller.setScrollOffset(0.0);
      controller.setPlayheadPosition(19.95);
      controller.ensurePlayheadVisible();
      expect(controller.scrollOffset, equals(1000.0));

      // When content fits completely inside viewport, scroll remains 0.0
      controller.setProject(_createNavigationProject(durationSeconds: 5.0));
      controller.updateViewportWidth(1000.0);
      controller.setPlayheadPosition(4.9);
      controller.ensurePlayheadVisible();
      expect(controller.scrollOffset, equals(0.0));
    });

    test('6. Scrubbing / playhead dragging (setPlayheadPosition) does not auto-scroll viewport', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      controller.setProject(_createNavigationProject(durationSeconds: 30.0));
      controller.updateViewportWidth(1000.0);
      controller.setScrollOffset(0.0);

      int notifyCount = 0;
      controller.addListener(() => notifyCount++);

      // Direct scrubbing updates playhead off-screen without changing scrollOffset
      controller.setPlayheadPosition(25.0);
      expect(controller.playheadPosition, equals(25.0));
      expect(controller.scrollOffset, equals(0.0));
      expect(notifyCount, equals(0));
    });

    testWidgets(
      '7. HomeScreen tab switch to Video Editor activates keyboard navigation without manual requestFocus',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1600, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              mediaPlayerService: MockMediaPlayerService(),
              backendService: _FakeBackendService(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Starts on AI Clip Studio (index 0)
        expect(find.text('AI Clip Studio'), findsOneWidget);

        // Switch via NavigationRail to Video Editor (index 1)
        await tester.tap(find.text('Video Editor'));
        await tester.pumpAndSettle();

        final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
        final TimelineController controller = screenState.timelineController;
        controller.setProject(_createNavigationProject(durationSeconds: 30.0));
        await tester.pumpAndSettle();

        // Tap Zoom In on the toolbar so content exceeds viewport (like desktop QA flow)
        await tester.tap(find.byTooltip('Zoom In'));
        await tester.pumpAndSettle();

        final double maxScroll =
            (30.0 *
                    TimelineTheme.defaultPixelsPerSecond *
                    controller.zoomLevel -
                controller.timelineViewportWidth)
                .clamp(0.0, double.infinity);
        expect(maxScroll, greaterThan(0.0));

        // End moves playhead to end and reveals it
        await tester.sendKeyEvent(LogicalKeyboardKey.end);
        await tester.pumpAndSettle();
        expect(controller.playheadPosition, equals(30.0));
        expect(controller.scrollOffset, closeTo(maxScroll, 1e-4));

        // Home moves playhead to beginning and reveals it
        await tester.sendKeyEvent(LogicalKeyboardKey.home);
        await tester.pumpAndSettle();
        expect(controller.playheadPosition, equals(0.0));
        expect(controller.scrollOffset, equals(0.0));

        // ArrowRight past right viewport edge scrolls minimally
        final double edgeTime =
            controller.timelineViewportWidth /
            (TimelineTheme.defaultPixelsPerSecond * controller.zoomLevel);
        controller.setPlayheadPosition(edgeTime - 0.005);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(controller.playheadPosition, greaterThan(edgeTime));
        expect(controller.scrollOffset, greaterThan(0.0));

        // Previous Frame / Next Frame transport buttons keep navigation & focus active
        final double playheadBeforeStep = controller.playheadPosition;
        final double scrollBeforeStep = controller.scrollOffset;
        await tester.tap(find.byTooltip('Next Frame (Right Arrow)'));
        await tester.pumpAndSettle();
        // Playhead steps forward while staying within margin -> no unnecessary scroll
        expect(controller.playheadPosition, greaterThan(playheadBeforeStep));
        expect(controller.scrollOffset, equals(scrollBeforeStep));

        // Position just before the right visible edge -> Next Frame scrolls minimally
        final double rightVisibleTime =
            (controller.scrollOffset + controller.timelineViewportWidth) /
            (TimelineTheme.defaultPixelsPerSecond * controller.zoomLevel);
        controller.setPlayheadPosition(rightVisibleTime - 0.005);
        await tester.tap(find.byTooltip('Next Frame (Right Arrow)'));
        await tester.pumpAndSettle();
        expect(controller.playheadPosition, greaterThan(rightVisibleTime));
        expect(controller.scrollOffset, greaterThan(scrollBeforeStep));

        // Previous Frame button steps back 1 frame cleanly
        final double posBeforePrev = controller.playheadPosition;
        await tester.tap(find.byTooltip('Previous Frame (Left Arrow)'));
        await tester.pumpAndSettle();
        expect(controller.playheadPosition, lessThan(posBeforePrev));

        // J jumps left off-screen and reveals playhead cleanly
        controller.setScrollOffset(controller.scrollOffset + 200.0);
        final double targetJTime =
            controller.scrollOffset /
                (TimelineTheme.defaultPixelsPerSecond * controller.zoomLevel) +
            0.2;
        controller.setPlayheadPosition(targetJTime);
        final double scrollBeforeJ = controller.scrollOffset;
        await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
        await tester.pumpAndSettle();
        expect(controller.playheadPosition, closeTo(targetJTime - 1.0, 1e-6));
        expect(controller.scrollOffset, lessThan(scrollBeforeJ));
      },
    );

    testWidgets(
      '8. Clicking timeline clip, empty track, or toolbar after focusing Search TextField restores keyboard navigation',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1600, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              mediaPlayerService: MockMediaPlayerService(),
              backendService: _FakeBackendService(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Video Editor'));
        await tester.pumpAndSettle();

        final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
        final TimelineController controller = screenState.timelineController;
        final project = _createNavigationProject(durationSeconds: 30.0);
        project.tracks.add(TimelineTrack(id: 't-aud', type: 'audio', clips: []));
        controller.setProject(project);
        await tester.pumpAndSettle();

        // Focus MediaLibrary search TextField
        final searchField = find.widgetWithText(TextField, 'Search assets...');
        await tester.tap(searchField);
        await tester.pumpAndSettle();

        // While TextField has focus, Home/End must NOT trigger timeline shortcuts
        await tester.sendKeyEvent(LogicalKeyboardKey.end);
        await tester.pumpAndSettle();
        expect(controller.playheadPosition, equals(0.0));

        // Clicking empty timeline track restores editor focus and unfocuses TextField
        await tester.tap(find.byKey(const ValueKey('track_empty_space_t-aud')));
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.end);
        await tester.pumpAndSettle();
        expect(controller.playheadPosition, equals(30.0));
        expect(controller.scrollOffset, greaterThan(0.0));

        // Re-focus Search TextField, then click Zoom In toolbar button -> shortcuts resume
        await tester.tap(searchField);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Zoom In'));
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.home);
        await tester.pumpAndSettle();
        expect(controller.playheadPosition, equals(0.0));
        expect(controller.scrollOffset, equals(0.0));
      },
    );
  });
}
