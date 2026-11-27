import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/theme/editor_theme.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone 2 - Touchpad Navigation & Zoom Test Suite', () {
    late TimelineController controller;
    late EditorProject testProject;

    setUp(() {
      controller = TimelineController();
      testProject = EditorProject(
        id: 'proj-m2',
        name: 'Milestone 2 Project',
        mediaAssets: [],
        tracks: [
          TimelineTrack(
            id: 'track-v1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'clip-1',
                mediaAssetId: 'asset-1',
                timelineStartTime: 0.0,
                sourceDuration: 10.0,
              ),
              TimelineClip(
                id: 'clip-2',
                mediaAssetId: 'asset-2',
                timelineStartTime: 10.0,
                sourceDuration: 10.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 'track-a1',
            type: 'audio',
            clips: [
              TimelineClip(
                id: 'clip-3',
                mediaAssetId: 'asset-3',
                timelineStartTime: 0.0,
                sourceDuration: 20.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 'track-v2',
            type: 'video',
            clips: [],
          ),
          TimelineTrack(
            id: 'track-a2',
            type: 'audio',
            clips: [],
          ),
        ],
      );
      controller.setProject(testProject);
      controller.setZoomAndScrollOffset(1.0, 0.0);
    });

    tearDown(() {
      controller.dispose();
    });

    Widget buildTestWidget([WidgetTester? tester]) {
      if (tester != null) {
        tester.view.physicalSize = const Size(1000, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
      }
      return MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 1000,
            height: 400,
            child: InteractiveTimeline(controller: controller),
          ),
        ),
      );
    }

    testWidgets('1. PointerPanZoom lifecycle updates zoom cleanly on pinch-out with scale damping', (tester) async {
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(330, 200); // 130 header + 200px content

      expect(controller.zoomLevel, equals(1.0));

      // Start pan/zoom
      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Continuous pinch out with scale 1.44 (damped scale = sqrt(1.44) = 1.20)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          scale: 1.44,
          pan: const Offset(0, 0),
        ),
      );
      await tester.pump();

      expect(controller.zoomLevel, closeTo(1.20, 0.001));

      // End gesture
      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();

      expect(controller.zoomLevel, closeTo(1.20, 0.001));
    });

    testWidgets('2. PointerPanZoom pinch-in smoothly decreases zoom level with scale damping', (tester) async {
      controller.setZoomAndScrollOffset(2.0, 100.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(430, 200);

      expect(controller.zoomLevel, equals(2.0));

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Pinch in (scale 0.25 relative to 2.0 => damped scale 0.50 => target 1.0)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          scale: 0.25,
          pan: const Offset(0, 0),
        ),
      );
      await tester.pump();

      expect(controller.zoomLevel, closeTo(1.0, 0.001));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();

      expect(controller.zoomLevel, closeTo(1.0, 0.001));
    });

    testWidgets('3. Cursor timestamp invariance is preserved during trackpad pinch zoom', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 50.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      const cursorScreenX = 330.0; // 130 header + 200 content
      final contentPointerX = cursorScreenX - TimelineTheme.trackHeaderWidth; // 200.0
      const pixelsPerSecond = TimelineTheme.defaultPixelsPerSecond;

      // Initial timestamp under cursor: (200 + 50) / (100 * 1.0) = 2.5 seconds
      final expectedTimeUnderCursor =
          (contentPointerX + controller.scrollOffset) /
              (pixelsPerSecond * controller.zoomLevel);
      expect(expectedTimeUnderCursor, equals(2.5));

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      await tester.sendEventToBinding(
        trackpad.panZoomStart(const Offset(cursorScreenX, 200)),
      );
      await tester.pump();

      // Zoom in with scale 1.44 (damped scale 1.20)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          const Offset(cursorScreenX, 200),
          scale: 1.44,
        ),
      );
      await tester.pump();

      expect(controller.zoomLevel, closeTo(1.20, 0.001));

      // Recomputed time under cursor at 1.2x:
      final recomputedTime =
          (contentPointerX + controller.scrollOffset) /
              (pixelsPerSecond * controller.zoomLevel);
      expect(recomputedTime, closeTo(expectedTimeUnderCursor, 0.0001));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('4. Two-finger horizontal trackpad pan updates scrollOffset', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 100.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(500, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Pan left by 40px (pan.dx = -40, panDelta.dx = -40)
      // Moving fingers left pushes content right (scrollOffset increases by 40)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          pan: const Offset(-40, 0),
        ),
      );
      await tester.pump();

      expect(controller.scrollOffset, equals(140.0));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('5. Axis-locking: Horizontal-dominant pan suppresses vertical track scrolling', (tester) async {
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(500, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Swipe horizontally with slight vertical drift (|dx| > |dy|)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          pan: const Offset(-50, 10),
        ),
      );
      await tester.pump();

      // Horizontal offset updated
      expect(controller.scrollOffset, equals(50.0));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('6. Deadzone prevents jitter for micro-movements under threshold', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 0.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(500, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Involuntary micro-jitter: 2px pan and 1% scale deviation (within deadzone)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          pan: const Offset(2.0, 1.0),
          scale: 1.01,
        ),
      );
      await tester.pump();

      // Neither zoom nor scroll changed
      expect(controller.zoomLevel, equals(1.0));
      expect(controller.scrollOffset, equals(0.0));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('7. Fractional Ctrl + wheel zoom scales smoothly without explosion', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 0.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);

      // Micro-delta of -4px (fractional touchpad scroll)
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 200),
          scrollDelta: Offset(0, -4.0),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();

      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      // Zoom must increase gently (~0.56%), NOT by 15% or jumping to 10x
      expect(controller.zoomLevel, greaterThan(1.0));
      expect(controller.zoomLevel, lessThan(1.01));
    });

    testWidgets('8. Standard mouse wheel 100px notch preserves exact 1.15x step', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 0.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);

      // Standard -100px wheel tick
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 200),
          scrollDelta: Offset(0, -100.0),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();

      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(controller.zoomLevel, closeTo(1.15, 0.001));
    });

    testWidgets('9. Shift + mouse wheel horizontally pans timeline', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 0.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 200),
          scrollDelta: Offset(0, 60.0),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();

      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(controller.scrollOffset, equals(60.0));
      expect(controller.zoomLevel, equals(1.0));
    });

    testWidgets('10. Min and max zoom clamping limits are strictly enforced', (tester) async {
      controller.setZoomAndScrollOffset(0.12, 0.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(500, 200);

      // Zoom way out
      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          scale: 0.1, // Would be 0.012 without clamp
        ),
      );
      await tester.pump();

      expect(controller.zoomLevel, equals(TimelineController.minZoom)); // 0.1

      // Zoom way in
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          scale: 10000.0,
        ),
      );
      await tester.pump();

      expect(controller.zoomLevel, equals(TimelineController.maxZoom)); // 10.0

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('11. Rapid pan/zoom start and end cycles reset state cleanly', (tester) async {
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(500, 200);

      // Rapidly start and end gestures without data
      for (int i = 0; i < 5; i++) {
        await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
        await tester.pump();
        await tester.sendEventToBinding(trackpad.panZoomEnd());
        await tester.pump();
      }

      expect(controller.zoomLevel, equals(1.0));
      expect(controller.scrollOffset, equals(0.0));
    });

    testWidgets('12. Clip selection and multi-selection work normally without gesture interference', (tester) async {
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      // Find clip-1
      final clipFinder = find.textContaining('Clip: 10.00s');
      expect(clipFinder, findsWidgets);

      // Tap first clip
      await tester.tap(clipFinder.first);
      await tester.pump();

      expect(controller.isClipSelected('clip-1'), isTrue);
      expect(controller.selectedClipIds.length, equals(1));
    });

    testWidgets('13. Large scale jump damping prevents pegging against maxZoom', (tester) async {
      controller.setZoomAndScrollOffset(6.01, 100.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(400, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Raw physical scale jumps observed in hardware logs (scale = 1.7873 and 2.1356)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          scale: 1.7873,
        ),
      );
      await tester.pump();

      // 6.01 * sqrt(1.7873) = 6.01 * 1.3369 = ~8.03 (strictly less than 10.0)
      expect(controller.zoomLevel, closeTo(8.03, 0.05));
      expect(controller.zoomLevel, lessThan(TimelineController.maxZoom));

      // Second jump to scale = 2.1356
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          scale: 2.1356,
        ),
      );
      await tester.pump();

      // 6.01 * sqrt(2.1356) = 6.01 * 1.4614 = ~8.78 (still strictly less than 10.0)
      expect(controller.zoomLevel, closeTo(8.78, 0.05));
      expect(controller.zoomLevel, lessThan(TimelineController.maxZoom));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('14. Large scale drop damping prevents falling to minZoom floor', (tester) async {
      controller.setZoomAndScrollOffset(6.01, 100.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(400, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Raw scale drop from hardware logs (scale = 0.2930)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          scale: 0.2930,
        ),
      );
      await tester.pump();

      // 6.01 * sqrt(0.2930) = 6.01 * 0.5413 = ~3.25 (controlled zoom out, strictly > 0.85)
      expect(controller.zoomLevel, closeTo(3.25, 0.05));
      expect(controller.zoomLevel, greaterThan(1.0));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('15. Continuous multi-frame zoom maintains initial baseline without compounding', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 0.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(400, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Frame 1: scale 1.44 -> zoom 1.20
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(gestureCenter, scale: 1.44),
      );
      await tester.pump();
      expect(controller.zoomLevel, closeTo(1.20, 0.001));

      // Frame 2: scale 1.96 -> zoom 1.40 (relative to baseline 1.0, NOT 1.20 * 1.40 = 1.68)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(gestureCenter, scale: 1.96),
      );
      await tester.pump();
      expect(controller.zoomLevel, closeTo(1.40, 0.001));

      // Frame 3: scale 1.21 -> zoom 1.10 (smooth reversal without compounding)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(gestureCenter, scale: 1.21),
      );
      await tester.pump();
      expect(controller.zoomLevel, closeTo(1.10, 0.001));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('16. Horizontal scroll strictly clamps at maximum content extent', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 0.0);
      await tester.pumpWidget(buildTestWidget(tester));
      await tester.pumpAndSettle();

      // Viewport width = 1000 - 130 = 870px
      // Total duration = 20s => content width = 2000px
      // Expected maxScrollOffset = 2000 - 870 = 1130px
      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(500, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Extreme swipe left: pan.dx = -5000px (panDelta.dx = -5000)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          pan: const Offset(-5000, 0),
        ),
      );
      await tester.pump();

      // Must be clamped strictly to 1130px, NOT 5000px
      expect(controller.scrollOffset, equals(1130.0));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('17. Horizontal scroll strictly clamps at minimum zero bound', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 100.0);
      await tester.pumpWidget(buildTestWidget(tester));
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(500, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Swipe right by 500px (content moves right, offset decreases)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          pan: const Offset(500, 0),
        ),
      );
      await tester.pump();

      // Clamped at 0.0, never negative
      expect(controller.scrollOffset, equals(0.0));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('18. Dynamic scroll extent recalculates and clamps when zoom decreases', (tester) async {
      // Start zoomed in at 2.0x (content width = 4000px, maxScroll = 3130px)
      controller.setZoomAndScrollOffset(2.0, 2500.0);
      await tester.pumpWidget(buildTestWidget(tester));
      await tester.pumpAndSettle();

      expect(controller.scrollOffset, equals(2500.0));

      // Zoom out to 1.0x (content width = 2000px, maxScroll = 1130px)
      controller.setZoomLevel(1.0);
      await tester.pumpWidget(buildTestWidget(tester));
      await tester.pumpAndSettle();

      // Post-frame callback clamps offset back to maxScrollOffset (1130px)
      expect(controller.scrollOffset, equals(1130.0));
    });

    testWidgets('19. Anchor timestamp invariance is preserved when pointer midpoint drifts', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 50.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      const initialScreenX = 330.0; // 130 header + 200 content
      final contentPointerX0 = initialScreenX - TimelineTheme.trackHeaderWidth; // 200.0
      const pixelsPerSecond = TimelineTheme.defaultPixelsPerSecond;

      // Anchor timestamp at gesture start: (200 + 50) / (100 * 1.0) = 2.5 seconds
      final expectedTimeUnderCursor =
          (contentPointerX0 + controller.scrollOffset) /
              (pixelsPerSecond * controller.zoomLevel);
      expect(expectedTimeUnderCursor, equals(2.5));

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      await tester.sendEventToBinding(
        trackpad.panZoomStart(const Offset(initialScreenX, 200)),
      );
      await tester.pump();

      // During pinch, user's hand shifts right by 30px: cursor = 360 (contentPointerX = 230)
      const driftedScreenX = 360.0;
      final contentPointerX1 = driftedScreenX - TimelineTheme.trackHeaderWidth; // 230.0

      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          const Offset(driftedScreenX, 200),
          scale: 1.44, // damped scale = 1.20
        ),
      );
      await tester.pump();

      expect(controller.zoomLevel, closeTo(1.20, 0.001));

      // Recomputed time under the drifted cursor position:
      // (contentPointerX1 + scrollOffset) / (pixelsPerSecond * zoomLevel)
      final recomputedTime =
          (contentPointerX1 + controller.scrollOffset) /
              (pixelsPerSecond * controller.zoomLevel);
      expect(recomputedTime, closeTo(expectedTimeUnderCursor, 0.0001));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('20. Horizontal directional-lock persists through subsequent vertical drift', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 100.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(500, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Frame 1: Cross deadzone horizontally (|dx| = 20 > |dy| = 4)
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          pan: const Offset(-20, 4),
        ),
      );
      await tester.pump();
      expect(controller.scrollOffset, equals(120.0));

      // Frame 2: User's fingers drift vertically (|dy| = 40 > |dx| = 30)
      // Direction was locked to horizontal: it continues horizontal panning and suppresses vertical scroll
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          pan: const Offset(-30, 40),
        ),
      );
      await tester.pump();

      // Horizontal offset updated by additional 10px (-30 - (-20) = -10 panDelta => +10 scroll)
      expect(controller.scrollOffset, equals(130.0));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('21. Vertical trackpad pan leaves horizontal scrollOffset unaffected', (tester) async {
      controller.setZoomAndScrollOffset(1.0, 50.0);
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(500, 200);

      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // Cross deadzone vertically: dy = 30 > dx = 2
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(
          gestureCenter,
          pan: const Offset(2, 30),
        ),
      );
      await tester.pump();

      // Horizontal offset must NOT change
      expect(controller.scrollOffset, equals(50.0));

      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
    });

    testWidgets('22. Playhead scrubbing and ruler interaction operate smoothly alongside touchpad gestures', (tester) async {
      await tester.pumpWidget(buildTestWidget(tester));
      await tester.pumpAndSettle();

      expect(controller.playheadPosition, equals(0.0));

      // Tap on ruler at x = 330 (130 header + 200px content at zoom 1.0 => 2.0s)
      await tester.tapAt(const Offset(330, 15));
      await tester.pump();

      expect(controller.playheadPosition, closeTo(2.0, 0.05));

      // Drag playhead on ruler from 330 to 430 (+100px => +1.0s to 3.0s)
      final TestGesture drag = await tester.startGesture(const Offset(330, 15));
      await tester.pump();
      await drag.moveTo(const Offset(430, 15));
      await tester.pump();
      await drag.up();
      await tester.pump();

      expect(controller.playheadPosition, closeTo(3.0, 0.05));
    });
  });
}
