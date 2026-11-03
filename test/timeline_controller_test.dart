import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';

void main() {
  group('TimelineController', () {
    late TimelineController controller;
    late EditorProject mockProject;

    setUp(() {
      controller = TimelineController();
      mockProject = EditorProject(
        id: 'p1',
        name: 'Test',
        mediaAssets: [],
        tracks: [
          TimelineTrack(
            id: 't1',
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
      controller.setProject(mockProject);
    });

    test('Initial state', () {
      expect(controller.zoomLevel, 1.0);
      expect(controller.scrollOffset, 0.0);
      expect(controller.playheadPosition, 0.0);
      expect(controller.selectedClipId, isNull);
    });

    test('setZoomLevel clamps values', () {
      controller.setZoomLevel(0.05);
      expect(controller.zoomLevel, TimelineController.minZoom);

      controller.setZoomLevel(20.0);
      expect(controller.zoomLevel, TimelineController.maxZoom);

      controller.setZoomLevel(2.5);
      expect(controller.zoomLevel, 2.5);
    });

    test('setPlayheadPosition prevents negative', () {
      controller.setPlayheadPosition(-5.0);
      expect(controller.playheadPosition, 0.0);

      controller.setPlayheadPosition(5.5);
      expect(controller.playheadPosition, 5.5);
    });

    test('selectClip and getSelectedClip', () {
      controller.selectClip('c1');
      expect(controller.selectedClipId, 'c1');

      final clip = controller.getSelectedClip();
      expect(clip, isNotNull);
      expect(clip!.id, 'c1');
    });

    test('Snapping logic', () {
      controller.setZoomLevel(
        1.0,
      ); // 1.0 zoom = 100 pixels per sec. 10 pixel threshold = 0.1 seconds
      controller.setPlayheadPosition(2.0); // Playhead at 2.0s

      // Should snap to playhead
      expect(controller.snapToPlayheadOrClips(1.95), 2.0);
      expect(controller.snapToPlayheadOrClips(2.05), 2.0);
      expect(controller.snapToPlayheadOrClips(2.15), 2.15); // Out of threshold

      // Clip 1 is at 0.0 - 5.0
      expect(controller.snapToPlayheadOrClips(0.05), 0.0);
      expect(controller.snapToPlayheadOrClips(4.95), 5.0);
    });

    test('Fit Timeline', () {
      controller.fitTimeline(1000.0);
      // Max duration is 5.0s. pixelsPerSecond = 100.
      // Expected zoom: 1000 / (5.0 * 100) = 2.0
      // Padding: 2.0 * 0.95 = 1.9
      expect(controller.zoomLevel, 1.9);
      expect(controller.scrollOffset, 0.0);
    });
  });
}
