import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_clip_widget.dart';

void main() {
  testWidgets('Clip drag works', (WidgetTester tester) async {
    final controller = TimelineController();
    final project = EditorProject(
      id: 'p1',
      name: 'Test',
      mediaAssets: [],
      tracks: [
        TimelineTrack(
          id: 't-vid',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c1',
              mediaAssetId: 'm1',
              sourceDuration: 5.0,
              timelineStartTime: 0.0,
            ),
          ],
        ),
      ],
    );
    controller.setProject(project);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InteractiveTimeline(controller: controller)),
      ),
    );

    final clipFinder = find.byType(TimelineClipWidget);
    await tester.tap(clipFinder);
    await tester.pumpAndSettle();

    expect(controller.selectedClipId, 'c1');

    final center = tester.getCenter(clipFinder);
    final TestGesture gesture = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 100)); // Win gesture arena
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();

    final clipAfter = controller.project!.tracks[0].clips[0];
    expect(clipAfter.timelineStartTime, greaterThan(0.5));
    expect(clipAfter.timelineStartTime, lessThan(1.5));
  });

  testWidgets('Clip left trim works', (WidgetTester tester) async {
    final controller = TimelineController();
    final project = EditorProject(
      id: 'p1',
      name: 'Test',
      mediaAssets: [],
      tracks: [
        TimelineTrack(
          id: 't-vid',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c1',
              mediaAssetId: 'm1',
              sourceDuration: 5.0,
              timelineStartTime: 2.0,
              sourceStartTime: 0.0,
            ),
          ],
        ),
      ],
    );
    controller.setProject(project);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InteractiveTimeline(controller: controller)),
      ),
    );

    final clipFinder = find.byType(TimelineClipWidget);
    await tester.tap(clipFinder);
    await tester.pumpAndSettle();

    final leftHandleOffset =
        tester.getTopLeft(clipFinder) + const Offset(5.0, 10.0);
    final TestGesture gesture = await tester.startGesture(leftHandleOffset);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();

    final clipAfter = controller.project!.tracks[0].clips[0];
    expect(clipAfter.timelineStartTime, greaterThan(2.5));
    expect(clipAfter.sourceStartTime, greaterThan(0.5));
    expect(clipAfter.sourceDuration, lessThan(4.5));
  });

  testWidgets('Clip right trim works', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final controller = TimelineController();
    final project = EditorProject(
      id: 'p1',
      name: 'Test',
      mediaAssets: [],
      tracks: [
        TimelineTrack(
          id: 't-vid',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c1',
              mediaAssetId: 'm1',
              sourceDuration: 5.0,
              timelineStartTime: 2.0,
              sourceStartTime: 0.0,
            ),
          ],
        ),
      ],
    );
    controller.setProject(project);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InteractiveTimeline(controller: controller)),
      ),
    );

    final clipFinder = find.byType(TimelineClipWidget);
    await tester.tap(clipFinder);
    await tester.pumpAndSettle();

    final rightHandleOffset =
        tester.getTopRight(clipFinder) + const Offset(-5.0, 10.0);
    final TestGesture gesture = await tester.startGesture(rightHandleOffset);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(-25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(-25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(-25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(-25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();

    final clipAfter = controller.project!.tracks[0].clips[0];
    expect(clipAfter.timelineStartTime, 2.0);
    expect(clipAfter.sourceStartTime, 0.0);
    expect(clipAfter.sourceDuration, lessThan(4.5));
  });

  testWidgets('Clip vertical scroll does not move clip', (
    WidgetTester tester,
  ) async {
    final controller = TimelineController();
    final project = EditorProject(
      id: 'p1',
      name: 'Test',
      mediaAssets: [],
      tracks: [
        TimelineTrack(
          id: 't-vid',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c1',
              mediaAssetId: 'm1',
              sourceDuration: 5.0,
              timelineStartTime: 0.0,
            ),
          ],
        ),
      ],
    );
    controller.setProject(project);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InteractiveTimeline(controller: controller)),
      ),
    );

    final clipFinder = find.byType(TimelineClipWidget);
    await tester.tap(clipFinder);
    await tester.pumpAndSettle();

    final clipBefore = controller.project!.tracks[0].clips[0];

    await tester.drag(clipFinder, const Offset(0.0, 100.0));
    await tester.pumpAndSettle();

    final clipAfter = controller.project!.tracks[0].clips[0];
    expect(clipAfter.timelineStartTime, clipBefore.timelineStartTime);
  });

  testWidgets('Undo/redo creates one entry and preserves state', (
    WidgetTester tester,
  ) async {
    final controller = TimelineController();
    final project = EditorProject(
      id: 'p1',
      name: 'Test',
      mediaAssets: [],
      tracks: [
        TimelineTrack(
          id: 't-vid',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c1',
              mediaAssetId: 'm1',
              sourceDuration: 5.0,
              timelineStartTime: 0.0,
            ),
          ],
        ),
      ],
    );
    controller.setProject(project);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InteractiveTimeline(controller: controller)),
      ),
    );

    final clipFinder = find.byType(TimelineClipWidget);
    await tester.tap(clipFinder);
    await tester.pumpAndSettle();

    final center = tester.getCenter(clipFinder);
    final TestGesture gesture = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 100)); // Win gesture arena
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(25.0, 0.0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(controller.history.canUndo, isTrue);

    controller.undo();
    await tester.pumpAndSettle();
    expect(controller.project!.tracks[0].clips[0].timelineStartTime, 0.0);

    controller.redo();
    await tester.pumpAndSettle();
    expect(
      controller.project!.tracks[0].clips[0].timelineStartTime,
      greaterThan(0.5),
    );
  });

  testWidgets('No-op gestures do not create history entries', (
    WidgetTester tester,
  ) async {
    final controller = TimelineController();
    final project = EditorProject(
      id: 'p1',
      name: 'Test',
      mediaAssets: [],
      tracks: [
        TimelineTrack(
          id: 't-vid',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c1',
              mediaAssetId: 'm1',
              sourceDuration: 5.0,
              timelineStartTime: 0.0,
            ),
          ],
        ),
      ],
    );
    controller.setProject(project);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InteractiveTimeline(controller: controller)),
      ),
    );

    final clipFinder = find.byType(TimelineClipWidget);
    await tester.tap(clipFinder);
    await tester.pumpAndSettle();

    final center = tester.getCenter(clipFinder);
    final TestGesture gesture = await tester.startGesture(center);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(controller.history.canUndo, isFalse);
  });

  testWidgets('Context menu operations trigger correctly', (
    WidgetTester tester,
  ) async {
    final controller = TimelineController();
    final project = EditorProject(
      id: 'p1',
      name: 'Test',
      mediaAssets: [],
      tracks: [
        TimelineTrack(
          id: 't-vid',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c1',
              mediaAssetId: 'm1',
              sourceDuration: 5.0,
              timelineStartTime: 0.0,
            ),
          ],
        ),
      ],
    );
    controller.setProject(project);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InteractiveTimeline(controller: controller)),
      ),
    );

    // Initial check
    expect(controller.project!.tracks[0].clips.length, 1);

    final clipFinder = find.byType(TimelineClipWidget);

    // Simulate secondary tap
    final center = tester.getCenter(clipFinder);
    final TestGesture gesture = await tester.startGesture(
      center,
      pointer: 1,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    // The menu should now be visible
    expect(find.text('Split at Playhead'), findsOneWidget);
    expect(find.text('Duplicate'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);

    // Test Duplicate via context menu
    await tester.tap(find.text('Duplicate'));
    await tester.pumpAndSettle();

    expect(controller.project!.tracks[0].clips.length, 2);

    // The context menu should have closed
    expect(find.text('Duplicate'), findsNothing);
  });
}
