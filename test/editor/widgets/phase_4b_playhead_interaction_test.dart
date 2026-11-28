import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/theme/editor_theme.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_playback_indicator.dart';
import 'package:clip_editor/editor/widgets/timeline_playhead.dart';
import 'package:clip_editor/editor/widgets/timeline_ruler.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

EditorProject _createTestProject() {
  return EditorProject(
    id: 'proj-phase-4b',
    name: 'Phase 4B Test Project',
    mediaAssets: [
      MediaAsset(
        id: 'asset-1',
        path: 'C:/media/video1.mp4',
        type: 'video',
        durationSeconds: 10.0,
      ),
      MediaAsset(
        id: 'asset-2',
        path: 'C:/media/video2.mp4',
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
            id: 'clip-1',
            mediaAssetId: 'asset-1',
            timelineStartTime: 2.0,
            sourceStartTime: 0.0,
            sourceDuration: 3.0, // Ends at 5.0s
          ),
          TimelineClip(
            id: 'clip-2',
            mediaAssetId: 'asset-2',
            timelineStartTime: 6.0,
            sourceStartTime: 0.0,
            sourceDuration: 4.0, // Ends at 10.0s
          ),
        ],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 4B: TimelineController Snapping Unit Tests', () {
    test('6. Snapping to clip boundaries and timeline edges', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      // Snap targets: 0.0s (start), 2.0s (clip 1 start), 5.0s (clip 1 end), 6.0s (clip 2 start), 10.0s (clip 2 end / total duration)
      // At zoom 1.0, 100 pps, 10px threshold = 0.1s
      expect(controller.isSnappingEnabled, isTrue);

      // Near 0.0
      expect(controller.snapPlayhead(0.04), equals(0.0));
      // Near clip-1 start (2.0s)
      expect(controller.snapPlayhead(1.95), equals(2.0));
      expect(controller.snapPlayhead(2.06), equals(2.0));
      // Near clip-1 end (5.0s)
      expect(controller.snapPlayhead(4.96), equals(5.0));
      // Near clip-2 start (6.0s)
      expect(controller.snapPlayhead(6.04), equals(6.0));
      // Near timeline end (10.0s)
      expect(controller.snapPlayhead(9.95), equals(10.0));

      // Outside threshold (> 0.1s)
      expect(controller.snapPlayhead(2.25), equals(2.25));
    });

    test('7. Continuous scrubbing when snapping is disabled', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      controller.toggleSnapping();
      expect(controller.isSnappingEnabled, isFalse);

      // Even within 0.05s of clip boundary (2.0s), remains continuous
      expect(controller.snapPlayhead(2.04), equals(2.04));
      expect(controller.snapPlayhead(0.03), equals(0.03));
    });

    test('8. Position clamping at timeline start and end', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      expect(controller.totalTimelineDuration, equals(10.0));

      // Step frame clamps between 0.0 and total duration
      controller.stepFrame(-5);
      expect(controller.playheadPosition, equals(0.0));

      controller.setPlayheadPosition(-2.5);
      expect(controller.playheadPosition, equals(0.0));
    });
  });

  group('Phase 4B: TimelinePlayhead Widget Tests', () {
    testWidgets('1. Expanded hit-target receives drag gestures across 28px ruler handle area', (tester) async {
      double draggedPosition = 0.0;
      bool dragStarted = false;
      bool dragEnded = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                TimelinePlayhead(
                  positionInSeconds: 2.0,
                  pixelsPerSecond: 100.0,
                  zoomLevel: 1.0,
                  scrollOffset: 0.0,
                  onDragStart: () => dragStarted = true,
                  onDragUpdate: (pos) => draggedPosition = pos,
                  onDragEnd: () => dragEnded = true,
                ),
              ],
            ),
          ),
        ),
      );

      // Playhead is at 2.0s * 100 = x: 200. Left coordinate of 28px box is 200 - 14 = 186.
      // Grabbing at x: 190 (10px to the left of needle, inside top handle zone y: 15)
      final handleOffset = const Offset(190, 15);
      final gesture = await tester.startGesture(handleOffset);
      await tester.pump();
      expect(dragStarted, isTrue);

      // Drag right by 50px
      await gesture.moveBy(const Offset(50, 0));
      await tester.pump();
      // 50px / 100pps = 0.5s delta -> 2.0 + 0.5 = 2.5s
      expect(draggedPosition, closeTo(2.5, 0.01));

      await gesture.up();
      await tester.pump();
      expect(dragEnded, isTrue);
    });

    testWidgets('2. Clip selection remains accessible near the playhead needle', (tester) async {
      bool clipClicked = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                // Underlying clip at y: 50..120, x: 150..300
                Positioned(
                  left: 150,
                  top: 50,
                  width: 150,
                  height: 70,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => clipClicked = true,
                    child: Container(color: Colors.blue),
                  ),
                ),
                // Playhead needle at x: 200 (needle hit-target is 8px wide: x: 196..204)
                TimelinePlayhead(
                  positionInSeconds: 2.0,
                  pixelsPerSecond: 100.0,
                  zoomLevel: 1.0,
                  scrollOffset: 0.0,
                  onDragUpdate: (_) {},
                ),
              ],
            ),
          ),
        ),
      );

      // Tapping at x: 190, y: 80 (10px left of needle, in track area) should click the clip beneath!
      await tester.tapAt(const Offset(190, 80));
      await tester.pump();

      expect(clipClicked, isTrue);
    });

    testWidgets('3. Cursor feedback on hover and active drag', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                TimelinePlayhead(
                  positionInSeconds: 2.0,
                  pixelsPerSecond: 100.0,
                  zoomLevel: 1.0,
                  scrollOffset: 0.0,
                  onDragUpdate: (_) {},
                ),
              ],
            ),
          ),
        ),
      );

      // Initial state: not hovered
      final mouseRegionFinder = find.byKey(const ValueKey('timeline_playhead_handle_mouse_region'));
      expect(mouseRegionFinder, findsOneWidget);
      MouseRegion region = tester.widget<MouseRegion>(mouseRegionFinder);
      expect(region.cursor, equals(SystemMouseCursors.basic));

      // Move mouse over handle (x: 200, y: 15)
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      await gesture.moveTo(const Offset(200, 15));
      await tester.pump();

      region = tester.widget<MouseRegion>(mouseRegionFinder);
      expect(region.cursor, equals(SystemMouseCursors.resizeLeftRight));

      // Press down to start drag
      await gesture.down(const Offset(200, 15));
      await tester.pump();

      region = tester.widget<MouseRegion>(mouseRegionFinder);
      expect(region.cursor, equals(SystemMouseCursors.grabbing));

      await gesture.up();
      await tester.pump();
    });
  });

  group('Phase 4B: InteractiveTimeline Playhead & Ruler Integration Tests', () {
    testWidgets('4. Playback pauses at drag start when playing', (tester) async {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      final player = MockMediaPlayerService();
      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: player,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 400,
              child: InteractiveTimeline(
                controller: controller,
                playbackController: playbackCtrl,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Start playback
      playbackCtrl.play();
      expect(playbackCtrl.isPlaying, isTrue);

      // Grab playhead top handle (playhead at 0.0s -> left: trackHeaderWidth + 0 = 140)
      final playheadHandle = find.byType(TimelinePlayhead);
      expect(playheadHandle, findsOneWidget);

      final center = tester.getTopLeft(playheadHandle) + const Offset(14, 15);
      final gesture = await tester.startGesture(center);
      await tester.pump();

      // Active playback must pause immediately upon drag start
      expect(playbackCtrl.isPlaying, isFalse);

      await gesture.up();
      await tester.pump();

      playbackCtrl.dispose();
      controller.dispose();
    });

    testWidgets('5. Drag lifecycle completes and resets state', (tester) async {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 400,
              child: InteractiveTimeline(
                controller: controller,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(InteractiveTimeline));
      expect(state.isPlayheadDragging, isFalse);

      // Start dragging playhead
      final playhead = find.byType(TimelinePlayhead);
      final center = tester.getTopLeft(playhead) + const Offset(14, 15);
      final gesture = await tester.startGesture(center);
      await tester.pump();

      expect(state.isPlayheadDragging, isTrue);

      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      expect(state.isPlayheadDragging, isTrue);

      await gesture.up();
      await tester.pump();

      expect(state.isPlayheadDragging, isFalse);
      expect(state.isEdgeScrolling, isFalse);

      controller.dispose();
    });

    testWidgets('9. Ruler scrubbing follows the same snapping/pause rules', (tester) async {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      final player = MockMediaPlayerService();
      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: player,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 400,
              child: InteractiveTimeline(
                controller: controller,
                playbackController: playbackCtrl,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      playbackCtrl.play();
      expect(playbackCtrl.isPlaying, isTrue);

      // Ruler is rendered in TimelineRuler
      final rulerFinder = find.byType(TimelineRuler);
      expect(rulerFinder, findsOneWidget);

      // Scrub ruler at ~2.05s: x: trackHeaderWidth (130) + 205 = 335, y: 15
      final scrubX = TimelineTheme.trackHeaderWidth + 205;
      final gesture = await tester.startGesture(Offset(scrubX, 15));
      await gesture.moveBy(const Offset(2, 0));
      await tester.pump();

      // Playback paused on scrub
      expect(playbackCtrl.isPlaying, isFalse);

      // Snapped to 2.0s boundary
      expect(controller.playheadPosition, equals(2.0));

      await gesture.up();
      await tester.pump();

      playbackCtrl.dispose();
      controller.dispose();
    });

    testWidgets('10. Playback auto-scroll is suppressed during manual dragging', (tester) async {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      final player = MockMediaPlayerService();
      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: player,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 500, // Viewport is small so 85% threshold is easy to cross
              height: 400,
              child: InteractiveTimeline(
                controller: controller,
                playbackController: playbackCtrl,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(InteractiveTimeline));

      // Grab playhead
      final playhead = find.byType(TimelinePlayhead);
      final center = tester.getTopLeft(playhead) + const Offset(14, 15);
      final gesture = await tester.startGesture(center);
      await tester.pump();

      expect(state.isPlayheadDragging, isTrue);

      final initialScroll = controller.scrollOffset;
      // Trigger playback position update while playhead is held
      playbackCtrl.playbackPositionNotifier.value = 8.0;
      await tester.pump();

      // Scroll offset must NOT change because manual dragging suppresses auto-scroll
      expect(controller.scrollOffset, equals(initialScroll));

      await gesture.up();
      await tester.pump();

      playbackCtrl.dispose();
      controller.dispose();
    });

    testWidgets('11. Edge-panning updates horizontal scroll and stops at drag end', (tester) async {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);
      controller.setPlayheadPosition(1.0);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400, // Visible width
              height: 400,
              child: InteractiveTimeline(
                controller: controller,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(InteractiveTimeline));
      expect(controller.scrollOffset, equals(0.0));

      // Drag playhead to near right edge of visible area (e.g. x: 380)
      final playhead = find.byType(TimelinePlayhead);
      final center = tester.getTopLeft(playhead) + const Offset(14, 60);
      final gesture = await tester.startGesture(center);
      await tester.pump();

      // Move to right edge zone (x: 230 + 160 = 390, within 40px of visible tracks width: 400 - 130 = 270)
      await gesture.moveBy(const Offset(20, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(140, 0));
      await tester.pump();

      expect(state.isEdgeScrolling, isTrue);
      // Wait for edge panning timer to tick and advance scroll
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.scrollOffset, greaterThan(0.0));

      // Release gesture
      await gesture.up();
      await tester.pump();

      // Edge panning stops immediately on drag end
      expect(state.isEdgeScrolling, isFalse);

      controller.dispose();
    });

    testWidgets('12. Existing Phase 4A and Milestone 3 invariants remain intact', (tester) async {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      final player = MockMediaPlayerService();
      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: player,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 400,
              child: InteractiveTimeline(
                controller: controller,
                playbackController: playbackCtrl,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Milestone 3: When paused and positions coincide, TimelinePlaybackIndicator is omitted
      expect(find.byType(TimelinePlaybackIndicator), findsNothing);

      // Start playback -> TimelinePlaybackIndicator appears and is IgnorePointer
      playbackCtrl.play();
      await tester.pump();

      final indicatorFinder = find.byType(TimelinePlaybackIndicator);
      expect(indicatorFinder, findsOneWidget);
      expect(
        find.descendant(of: indicatorFinder, matching: find.byType(IgnorePointer)),
        findsOneWidget,
      );

      playbackCtrl.dispose();
      controller.dispose();
    });
  });
}
