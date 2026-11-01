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
  });
}
