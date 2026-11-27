import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_playhead.dart';
import 'package:clip_editor/editor/widgets/timeline_ruler.dart';

void main() {
  group('Phase 6A.2: Rendering Isolation', () {
    late TimelineController controller;
    late EditorProject project;

    setUp(() {
      controller = TimelineController();
      project = EditorProject(
        id: 'render-iso-proj',
        name: 'Rendering Isolation Project',
        mediaAssets: [
          MediaAsset(
            id: 'a1',
            path: 'test.mp4',
            type: 'video',
            durationSeconds: 10.0,
          ),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
              ),
            ],
          ),
        ],
      );
      controller.setProject(project);
    });

    tearDown(() {
      controller.dispose();
    });

    test('1. setPlayheadPosition updates playheadNotifier without notifying TimelineController listeners', () {
      int timelineControllerNotifications = 0;
      int playheadNotifierNotifications = 0;

      controller.addListener(() {
        timelineControllerNotifications++;
      });

      controller.playheadNotifier.addListener(() {
        playheadNotifierNotifications++;
      });

      // Advance playhead multiple times (e.g. 10 ticks at 40 FPS)
      for (int i = 1; i <= 10; i++) {
        controller.setPlayheadPosition(i * 0.025);
      }

      // TimelineController listeners must NOT have been called (0 full screen rebuilds)
      expect(timelineControllerNotifications, equals(0));
      // playheadNotifier listeners MUST have received all 10 updates
      expect(playheadNotifierNotifications, equals(10));
      expect(controller.playheadPosition, closeTo(0.25, 0.001));
      expect(controller.playheadNotifier.value, closeTo(0.25, 0.001));
    });

    testWidgets('2. InteractiveTimeline isolates playhead updates using ValueListenableBuilder and RepaintBoundary', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 800));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InteractiveTimeline(controller: controller),
          ),
        ),
      );

      // Verify InteractiveTimeline renders ruler, tracks, and playhead
      expect(find.byType(InteractiveTimeline), findsOneWidget);
      expect(find.byType(TimelineRuler), findsOneWidget);
      expect(find.byType(TimelinePlayhead), findsOneWidget);

      // Verify RepaintBoundary wrappers exist for isolated repaint layers
      final repaintBoundaries = find.descendant(
        of: find.byType(InteractiveTimeline),
        matching: find.byType(RepaintBoundary),
      );
      // There should be at least 3 RepaintBoundary widgets: Ruler, Tracks, Playhead
      expect(repaintBoundaries, findsAtLeastNWidgets(3));

      // Check initial playhead position
      final initialPlayhead = tester.widget<TimelinePlayhead>(find.byType(TimelinePlayhead));
      expect(initialPlayhead.positionInSeconds, equals(0.0));

      // Advance playhead position via controller
      controller.setPlayheadPosition(3.5);
      await tester.pump();

      // Playhead widget should have updated to 3.5s via ValueListenableBuilder
      final updatedPlayhead = tester.widget<TimelinePlayhead>(find.byType(TimelinePlayhead));
      expect(updatedPlayhead.positionInSeconds, equals(3.5));

      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('3. TimelinePlayhead responds to drag updates and updates playhead correctly', (tester) async {
      double? reportedPosition;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                TimelinePlayhead(
                  positionInSeconds: 1.0,
                  pixelsPerSecond: 100.0,
                  zoomLevel: 1.0,
                  scrollOffset: 0.0,
                  onDragUpdate: (newPosition) {
                    reportedPosition = newPosition;
                    controller.setPlayheadPosition(newPosition);
                  },
                ),
              ],
            ),
          ),
        ),
      );

      final playheadFinder = find.byType(TimelinePlayhead);
      expect(playheadFinder, findsOneWidget);

      final handlePos = tester.getTopLeft(playheadFinder) + const Offset(7, 7);
      await tester.dragFrom(handlePos, const Offset(50.0, 0.0));
      await tester.pump();

      expect(reportedPosition, isNotNull);
      // Touch slop (approx 20px) consumes initial gesture travel, resulting in ~30px / 100 = ~0.3s advance
      expect(reportedPosition, closeTo(1.3, 0.05));
      expect(controller.playheadPosition, closeTo(1.3, 0.05));
      expect(controller.playheadNotifier.value, equals(controller.playheadPosition));
    });
  });
}
