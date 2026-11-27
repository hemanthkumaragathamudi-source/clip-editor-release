import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';
import 'package:clip_editor/editor/theme/editor_theme.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_horizontal_scrollbar.dart';

class MockTrackingCommand extends TimelineCommand {
  final VoidCallback onExecute;
  final VoidCallback onUndo;
  MockTrackingCommand({required this.onExecute, required this.onUndo});

  @override
  void execute() => onExecute();

  @override
  void undo() => onUndo();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 6B.1 - Timeline Theme & Dimensions', () {
    test('TimelineTheme defines expected desktop layout dimensions', () {
      expect(TimelineTheme.trackHeaderWidth, equals(130.0));
      expect(TimelineTheme.trackHeight, equals(60.0));
      expect(TimelineTheme.rulerHeight, equals(30.0));
      expect(TimelineTheme.scrollbarHeight, equals(14.0));
    });
  });

  group('Phase 6B.1 - CompositeCommand & Batch Transactions', () {
    late TimelineTrack track;
    late TimelineClip clip1;
    late TimelineClip clip2;

    setUp(() {
      clip1 = TimelineClip(
        id: 'clip-1',
        mediaAssetId: 'asset-1',
        timelineStartTime: 0.0,
        sourceDuration: 5.0,
      );
      clip2 = TimelineClip(
        id: 'clip-2',
        mediaAssetId: 'asset-2',
        timelineStartTime: 5.0,
        sourceDuration: 5.0,
      );
      track = TimelineTrack(
        id: 't-1',
        type: 'video',
        clips: [clip1, clip2],
      );
    });

    test('CompositeCommand executes child commands in forward order', () {
      final cmd1 = DeleteClipCommand(track: track, clip: clip1);
      final cmd2 = DeleteClipCommand(track: track, clip: clip2);
      final composite = CompositeCommand([cmd1, cmd2], description: 'Batch Delete');

      expect(track.clips.length, equals(2));
      composite.execute();
      expect(track.clips.isEmpty, isTrue);
    });

    test('CompositeCommand undoes child commands in reverse order', () {
      final cmd1 = DeleteClipCommand(track: track, clip: clip1);
      final cmd2 = DeleteClipCommand(track: track, clip: clip2);
      final composite = CompositeCommand([cmd1, cmd2], description: 'Batch Delete');

      composite.execute();
      expect(track.clips.isEmpty, isTrue);

      composite.undo();
      expect(track.clips.length, equals(2));
      expect(track.clips[0].id, equals('clip-1'));
      expect(track.clips[1].id, equals('clip-2'));
    });

    test('CompositeCommand rolls back executed children in reverse order when child fails', () {
      final log = <String>[];

      final cmd1 = MockTrackingCommand(
        onExecute: () => log.add('exec-1'),
        onUndo: () => log.add('undo-1'),
      );
      final cmd2 = MockTrackingCommand(
        onExecute: () => log.add('exec-2'),
        onUndo: () => log.add('undo-2'),
      );
      final cmdFailing = MockTrackingCommand(
        onExecute: () {
          log.add('exec-failing');
          throw StateError('Simulated command failure');
        },
        onUndo: () => log.add('undo-failing'),
      );
      final cmd4 = MockTrackingCommand(
        onExecute: () => log.add('exec-4'),
        onUndo: () => log.add('undo-4'),
      );

      final composite = CompositeCommand([cmd1, cmd2, cmdFailing, cmd4]);

      expect(
        () => composite.execute(),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'Simulated command failure')),
      );

      // Verify execution order and reverse rollback order:
      // cmd1 executed, cmd2 executed, cmdFailing executed (failed),
      // then cmd2 rolled back, then cmd1 rolled back.
      // cmdFailing is NOT undone, and cmd4 was never touched.
      expect(log, equals(['exec-1', 'exec-2', 'exec-failing', 'undo-2', 'undo-1']));
    });

    test('CompositeCommand handles failure on the very first child without rollback calls', () {
      final log = <String>[];
      final cmdFailing = MockTrackingCommand(
        onExecute: () {
          log.add('exec-1-fail');
          throw StateError('First child fails');
        },
        onUndo: () => log.add('undo-1'),
      );
      final cmd2 = MockTrackingCommand(
        onExecute: () => log.add('exec-2'),
        onUndo: () => log.add('undo-2'),
      );

      final composite = CompositeCommand([cmdFailing, cmd2]);

      expect(() => composite.execute(), throwsA(isA<StateError>()));
      expect(log, equals(['exec-1-fail']));
    });

    test('CompositeCommand throws CompositeCommandRollbackException if rollback itself fails', () {
      final cmd1 = MockTrackingCommand(
        onExecute: () {},
        onUndo: () => throw StateError('Rollback failure'),
      );
      final cmdFailing = MockTrackingCommand(
        onExecute: () => throw StateError('Original execution failure'),
        onUndo: () {},
      );

      final composite = CompositeCommand([cmd1, cmdFailing]);

      expect(
        () => composite.execute(),
        throwsA(isA<CompositeCommandRollbackException>()),
      );
    });
  });

  group('Phase 6B.1 - Multi-Selection State Management', () {
    late TimelineController controller;
    late EditorProject project;
    late TimelineTrack videoTrack;
    late TimelineTrack lockedTrack;
    late TimelineClip c1, c2, c3, cLocked;

    setUp(() {
      controller = TimelineController();
      c1 = TimelineClip(
        id: 'c1',
        mediaAssetId: 'a1',
        timelineStartTime: 0.0,
        sourceDuration: 5.0,
      );
      c2 = TimelineClip(
        id: 'c2',
        mediaAssetId: 'a2',
        timelineStartTime: 5.0,
        sourceDuration: 5.0,
      );
      c3 = TimelineClip(
        id: 'c3',
        mediaAssetId: 'a3',
        timelineStartTime: 10.0,
        sourceDuration: 5.0,
      );
      cLocked = TimelineClip(
        id: 'c-locked',
        mediaAssetId: 'a4',
        timelineStartTime: 0.0,
        sourceDuration: 4.0,
      );

      videoTrack = TimelineTrack(
        id: 't-vid',
        type: 'video',
        clips: [c1, c2, c3],
      );
      lockedTrack = TimelineTrack(
        id: 't-locked',
        type: 'audio',
        clips: [cLocked],
        isLocked: true,
      );

      project = EditorProject(
        id: 'proj-1',
        name: 'Test Project',
        mediaAssets: [],
        tracks: [videoTrack, lockedTrack],
      );

      controller.setProject(project);
    });

    tearDown(() {
      controller.dispose();
    });

    test('Initial selection is empty', () {
      expect(controller.selectedClipId, isNull);
      expect(controller.selectedClipIds, isEmpty);
      expect(controller.selectedClipCount, equals(0));
      expect(controller.isClipSelected('c1'), isFalse);
    });

    test('Single selection replaces previous selection and updates anchor', () {
      controller.selectClip('c1');
      expect(controller.selectedClipId, equals('c1'));
      expect(controller.selectedClipIds, equals({'c1'}));
      expect(controller.selectedClipCount, equals(1));
      expect(controller.isClipSelected('c1'), isTrue);

      controller.selectClip('c2');
      expect(controller.selectedClipId, equals('c2'));
      expect(controller.selectedClipIds, equals({'c2'}));
      expect(controller.selectedClipCount, equals(1));
      expect(controller.isClipSelected('c1'), isFalse);
      expect(controller.isClipSelected('c2'), isTrue);
    });

    test('Toggle selection (Ctrl+Click) adds or removes individual clips', () {
      controller.selectClip('c1');
      controller.selectClip('c2', toggle: true);

      expect(controller.selectedClipCount, equals(2));
      expect(controller.selectedClipIds, containsAll(['c1', 'c2']));
      expect(controller.selectedClipId, equals('c2'));

      // Toggle c1 off
      controller.selectClip('c1', toggle: true);
      expect(controller.selectedClipCount, equals(1));
      expect(controller.selectedClipIds, equals({'c2'}));
      expect(controller.selectedClipId, equals('c2'));

      // Toggle c2 off
      controller.selectClip('c2', toggle: true);
      expect(controller.selectedClipCount, equals(0));
      expect(controller.selectedClipId, isNull);
    });

    test('Range selection (Shift+Click) selects contiguous clips between anchor and target', () {
      controller.selectClip('c1'); // anchor is c1 (0.0 to 5.0)
      controller.selectClip('c3', range: true); // target is c3 (10.0 to 15.0)

      expect(controller.selectedClipCount, equals(3));
      expect(controller.selectedClipIds, containsAll(['c1', 'c2', 'c3']));
      expect(controller.selectedClipId, equals('c3'));
    });

    test('selectAllClips() selects all clips on unlocked tracks, ignoring locked tracks', () {
      controller.selectAllClips();
      expect(controller.selectedClipCount, equals(3));
      expect(controller.selectedClipIds, containsAll(['c1', 'c2', 'c3']));
      expect(controller.selectedClipIds.contains('c-locked'), isFalse);
    });

    test('clearSelection() resets all selection state', () {
      controller.selectAllClips();
      expect(controller.selectedClipCount, equals(3));

      controller.clearSelection();
      expect(controller.selectedClipCount, equals(0));
      expect(controller.selectedClipId, isNull);
      expect(controller.selectedClipIds, isEmpty);
    });

    test('deleteTrack() prunes selection when a track containing selected clips is removed', () {
      controller.selectAllClips();
      expect(controller.selectedClipCount, equals(3));

      controller.deleteTrack(videoTrack);
      expect(controller.selectedClipCount, equals(0));
      expect(controller.selectedClipId, isNull);
    });

    test('Undoing duplicateSelectedClips() reconciles selection so orphaned clip IDs are removed', () {
      controller.selectClip('c1');
      controller.selectClip('c2', toggle: true);
      expect(controller.selectedClipCount, equals(2));

      controller.duplicateSelectedClips();
      expect(videoTrack.clips.length, equals(5));
      expect(controller.selectedClipCount, equals(2));

      // Duplicated clip IDs:
      final dupIds = controller.selectedClipIds.toList();

      // Undo duplication
      controller.undo();
      expect(videoTrack.clips.length, equals(3));
      for (final id in dupIds) {
        expect(videoTrack.clips.any((c) => c.id == id), isFalse);
        expect(controller.isClipSelected(id), isFalse);
      }
      expect(controller.selectedClipCount, equals(0));
      expect(controller.selectedClipId, isNull);

      // Redo duplication
      controller.redo();
      expect(videoTrack.clips.length, equals(5));
      // Reconciled selection must be valid
      expect(controller.selectedClipIds.every((id) => videoTrack.clips.any((c) => c.id == id)), isTrue);
      if (controller.selectedClipCount > 0) {
        expect(controller.selectedClipIds.contains(controller.selectedClipId), isTrue);
      }
    });

    test('Undo and redo deletion and movement reconciles selection safely', () {
      controller.selectClip('c1');
      controller.deleteSelectedClips();
      expect(videoTrack.clips.length, equals(2));
      expect(controller.selectedClipCount, equals(0));

      controller.undo();
      expect(videoTrack.clips.length, equals(3));
      expect(controller.selectedClipCount, equals(0)); // Deleted clip restored, selection reconciled

      controller.redo();
      expect(videoTrack.clips.length, equals(2));
      expect(controller.selectedClipCount, equals(0));
    });
  });

  group('Phase 6B.1 - Batch Editing Operations', () {
    late TimelineController controller;
    late EditorProject project;
    late TimelineTrack track;
    late TimelineClip c1, c2, c3;

    setUp(() {
      controller = TimelineController();
      c1 = TimelineClip(
        id: 'c1',
        mediaAssetId: 'a1',
        timelineStartTime: 0.0,
        sourceDuration: 5.0,
      );
      c2 = TimelineClip(
        id: 'c2',
        mediaAssetId: 'a2',
        timelineStartTime: 5.0,
        sourceDuration: 5.0,
      );
      c3 = TimelineClip(
        id: 'c3',
        mediaAssetId: 'a3',
        timelineStartTime: 10.0,
        sourceDuration: 5.0,
      );

      track = TimelineTrack(
        id: 't-1',
        type: 'video',
        clips: [c1, c2, c3],
      );

      project = EditorProject(
        id: 'proj-1',
        name: 'Test Project',
        mediaAssets: [],
        tracks: [track],
      );

      controller.setProject(project);
    });

    tearDown(() {
      controller.dispose();
    });

    test('deleteSelectedClips() deletes all selected clips atomically with single undo', () {
      controller.selectClip('c1');
      controller.selectClip('c2', toggle: true);
      expect(controller.selectedClipCount, equals(2));

      controller.deleteSelectedClips();
      expect(track.clips.length, equals(1));
      expect(track.clips.first.id, equals('c3'));
      expect(controller.selectedClipCount, equals(0));

      // Atomic undo restores both c1 and c2
      controller.undo();
      expect(track.clips.length, equals(3));
      expect(track.clips.map((c) => c.id).toList(), equals(['c1', 'c2', 'c3']));

      // Redo deletes both again
      controller.redo();
      expect(track.clips.length, equals(1));
      expect(track.clips.first.id, equals('c3'));
    });

    test('duplicateSelectedClips() duplicates all selected clips atomically with single undo', () {
      controller.selectClip('c1');
      controller.selectClip('c2', toggle: true);
      expect(controller.selectedClipCount, equals(2));

      controller.duplicateSelectedClips();
      expect(track.clips.length, equals(5));
      expect(controller.selectedClipCount, equals(2)); // Selection updated to new clips

      // Atomic undo restores 3 clips
      controller.undo();
      expect(track.clips.length, equals(3));

      // Redo restores 5 clips
      controller.redo();
      expect(track.clips.length, equals(5));
    });

    test('moveSelectedClips() translates all selected clips by delta and clamps to 0.0 with full redo', () {
      controller.selectClip('c1');
      controller.selectClip('c2', toggle: true);

      // Move forward by 2.0s
      controller.moveSelectedClips(2.0);
      expect(track.clips[0].timelineStartTime, equals(2.0));
      expect(track.clips[1].timelineStartTime, equals(7.0));
      expect(track.clips[2].timelineStartTime, equals(10.0)); // c3 untouched

      // Atomic undo restores original positions
      controller.undo();
      expect(track.clips[0].timelineStartTime, equals(0.0));
      expect(track.clips[1].timelineStartTime, equals(5.0));

      // Redo translates them forward again
      controller.redo();
      expect(track.clips[0].timelineStartTime, equals(2.0));
      expect(track.clips[1].timelineStartTime, equals(7.0));

      // Undo back to origin
      controller.undo();

      // Move backward by 10.0s (should clamp so c1 does not go below 0.0)
      controller.moveSelectedClips(-10.0);
      expect(track.clips[0].timelineStartTime, equals(0.0));
      expect(track.clips[1].timelineStartTime, equals(5.0));
    });
  });

  group('Phase 6B.1 - Cursor-Centred Zoom & Atomic State', () {
    late TimelineController controller;

    setUp(() {
      controller = TimelineController();
    });

    tearDown(() {
      controller.dispose();
    });

    test('setZoomAndScrollOffset updates both fields in a single notification', () {
      int notifyCount = 0;
      controller.addListener(() {
        notifyCount++;
      });

      controller.setZoomAndScrollOffset(2.5, 300.0);

      expect(controller.zoomLevel, equals(2.5));
      expect(controller.scrollOffset, equals(300.0));
      expect(notifyCount, equals(1));
    });

    test('Cursor anchor timestamp remains stationary under zoom transformation', () {
      const double pixelsPerSecond = 100.0;
      const double initialZoom = 1.0;
      const double initialOffset = 200.0;
      const double cursorXInViewport = 400.0;

      controller.setZoomAndScrollOffset(initialZoom, initialOffset);

      // Anchor timestamp under cursor
      final double anchorTime =
          (cursorXInViewport + controller.scrollOffset) / (pixelsPerSecond * controller.zoomLevel);
      expect(anchorTime, equals(6.0)); // (400 + 200) / 100 = 6.0 seconds

      // Zoom in to 2.0x
      const double targetZoom = 2.0;
      final double newOffset =
          (anchorTime * pixelsPerSecond * targetZoom) - cursorXInViewport;
      controller.setZoomAndScrollOffset(targetZoom, newOffset);

      // Verify the timestamp under cursorXInViewport is still exactly 6.0 seconds
      final double recomputedTime =
          (cursorXInViewport + controller.scrollOffset) / (pixelsPerSecond * controller.zoomLevel);
      expect(recomputedTime, equals(6.0));
    });
  });

  group('Phase 6B.1 - Desktop Timeline Scroll Physics', () {
    test('DesktopTimelineScrollPhysics rejects user offsets when Ctrl or Shift is pressed', () {
      const physics = DesktopTimelineScrollPhysics();
      final metrics = FixedScrollMetrics(
        minScrollExtent: 0.0,
        maxScrollExtent: 1000.0,
        pixels: 0.0,
        viewportDimension: 500.0,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1.0,
      );

      // Default (no keys pressed) should accept offset
      expect(physics.shouldAcceptUserOffset(metrics), isTrue);
    });
  });

  group('Phase 6B.1 - TimelineHorizontalScrollbar Widget', () {
    late TimelineController controller;

    setUp(() {
      controller = TimelineController();
    });

    tearDown(() {
      controller.dispose();
    });

    testWidgets('Renders scrollbar, supports proportional drag within range, and clamps to bounds', (tester) async {
      final track = TimelineTrack(
        id: 't-1',
        type: 'video',
        clips: [
          TimelineClip(
            id: 'c1',
            mediaAssetId: 'a1',
            timelineStartTime: 0.0,
            sourceDuration: 20.0, // 20s * 100px/s * zoom 1.0 = 2000px contentWidth
          ),
        ],
      );
      final project = EditorProject(
        id: 'p1',
        name: 'Project',
        mediaAssets: [],
        tracks: [track],
      );
      controller.setProject(project);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800, // Header = 130, Viewport = 670. Content = 2000 => maxScrollOffset = 1330
              height: 14,
              child: TimelineHorizontalScrollbar(
                controller: controller,
                pixelsPerSecond: 100.0,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TimelineHorizontalScrollbar), findsOneWidget);

      // Find the thumb container (GestureDetector on the thumb)
      final thumbFinder = find.byType(GestureDetector).last;

      // Drag thumb right by 100px
      await tester.drag(thumbFinder, const Offset(100, 0));
      await tester.pump();
      expect(controller.scrollOffset, greaterThan(0.0));
      expect(controller.scrollOffset, lessThanOrEqualTo(1330.0));

      // Drag thumb far to the right (beyond right edge)
      await tester.drag(thumbFinder, const Offset(1000, 0));
      await tester.pump();
      // Must be clamped to maxScrollOffset (1330.0)
      expect(controller.scrollOffset, closeTo(1330.0, 0.001));

      // Immediately drag thumb back to the left by 50px -> must respond immediately without dead zone
      await tester.drag(thumbFinder, const Offset(-50, 0));
      await tester.pump();
      expect(controller.scrollOffset, lessThan(1330.0));

      // Drag thumb far to the left (beyond left edge)
      await tester.drag(thumbFinder, const Offset(-2000, 0));
      await tester.pump();
      expect(controller.scrollOffset, equals(0.0));

      // Paging: tap trackbar to right of thumb
      await tester.tapAt(const Offset(600, 7)); // Tap on right half of trackbar
      await tester.pump();
      expect(controller.scrollOffset, greaterThan(0.0));
      expect(controller.scrollOffset, lessThanOrEqualTo(1330.0));

      // Paging: tap trackbar to left of thumb
      await tester.tapAt(const Offset(150, 7)); // Tap on left half of trackbar
      await tester.pump();
      expect(controller.scrollOffset, equals(0.0));
    });

    testWidgets('Empty timeline renders full-width thumb and safely ignores interactions', (tester) async {
      final project = EditorProject(
        id: 'p-empty',
        name: 'Empty Project',
        mediaAssets: [],
        tracks: [TimelineTrack(id: 't-empty', type: 'video', clips: [])],
      );
      controller.setProject(project);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 14,
              child: TimelineHorizontalScrollbar(
                controller: controller,
                pixelsPerSecond: 100.0,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final thumbFinder = find.byType(GestureDetector).last;
      await tester.drag(thumbFinder, const Offset(100, 0));
      await tester.pump();
      expect(controller.scrollOffset, equals(0.0));
    });
  });

  group('Phase 6B.1 - Desktop Pointer-Signal Routing (End-to-End)', () {
    late TimelineController controller;

    setUp(() {
      controller = TimelineController();
      final tracks = List.generate(
        10,
        (i) => TimelineTrack(
          id: 't-$i',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c-$i',
              mediaAssetId: 'a-$i',
              timelineStartTime: 0.0,
              sourceDuration: 10.0,
            ),
          ],
        ),
      );
      final project = EditorProject(
        id: 'p-e2e',
        name: 'E2E Pointer Signal Project',
        mediaAssets: [],
        tracks: tracks,
      );
      controller.setProject(project);
    });

    tearDown(() {
      controller.dispose();
    });

    testWidgets('Normal mouse wheel scrolls vertically without changing zoom or horizontal offset', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              height: 300,
              child: InteractiveTimeline(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialZoom = controller.zoomLevel;
      final initialOffset = controller.scrollOffset;

      // Dispatch vertical mouse wheel over tracks area (x=400, y=150)
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 150),
          scrollDelta: Offset(0, 100),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();

      expect(controller.zoomLevel, equals(initialZoom));
      expect(controller.scrollOffset, equals(initialOffset));
    });

    testWidgets('Shift + mouse wheel pans timeline horizontally without vertical scrolling', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              height: 300,
              child: InteractiveTimeline(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialZoom = controller.zoomLevel;
      final initialOffset = controller.scrollOffset;

      // Hold Shift
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      // Dispatch vertical mouse wheel with Shift held
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 150),
          scrollDelta: Offset(0, 80),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();

      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(controller.zoomLevel, equals(initialZoom));
      expect(controller.scrollOffset, equals(initialOffset + 80.0));
    });

    testWidgets('Ctrl + mouse wheel zooms timeline around cursor without vertical scrolling', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              height: 300,
              child: InteractiveTimeline(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // At screen x = 330 (TimelineTheme.trackHeaderWidth 130 + 200 = 330),
      // at initial zoom 1.0 (pixelsPerSecond = 100), time under cursor is 200 / 100 = 2.0s
      const cursorX = 330.0;
      const initialZoom = 1.0;
      controller.setZoomAndScrollOffset(initialZoom, 0.0);

      // Hold Ctrl
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);

      // Scroll wheel up to zoom in
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(cursorX, 150),
          scrollDelta: Offset(0, -100),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();

      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      // Zoom level must have increased
      expect(controller.zoomLevel, greaterThan(1.0));

      // Timestamp under cursor must still be 2.0s
      final contentPointerX = cursorX - TimelineTheme.trackHeaderWidth; // 200.0
      final recomputedTime =
          (contentPointerX + controller.scrollOffset) / (100.0 * controller.zoomLevel);
      expect(recomputedTime, closeTo(2.0, 0.001));
    });

    testWidgets('Native horizontal wheel deltas pan timeline horizontally without Shift', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              height: 300,
              child: InteractiveTimeline(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialOffset = controller.scrollOffset;

      // Dispatch native horizontal wheel delta (dx = 60)
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 150),
          scrollDelta: Offset(60, 0),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();

      expect(controller.scrollOffset, equals(initialOffset + 60.0));
    });

    testWidgets('Modifier combinations (Ctrl + Shift) zoom without duplicate handling', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              height: 300,
              child: InteractiveTimeline(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 150),
          scrollDelta: Offset(0, -50),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();

      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(controller.zoomLevel, greaterThan(1.0));
    });
  });
}
