import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';

void main() {
  group('Timeline Gesture and Zoom Validation', () {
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
                sourceDuration: 10.0,
                timelineStartTime: 0.0,
              ),
            ],
          ),
        ],
      );
      controller.setProject(mockProject);
      controller.selectClip('c1');
    });

    test('Zoom strictly adheres to boundaries', () {
      controller.setZoomLevel(100.0);
      expect(controller.zoomLevel, TimelineController.maxZoom);

      controller.setZoomLevel(0.001);
      expect(controller.zoomLevel, TimelineController.minZoom);
    });

    test('Dragging a clip creates exactly one history entry', () {
      final track = mockProject.tracks[0];
      final clip = track.clips[0];

      expect(controller.history.canUndo, isFalse);

      // Start drag
      controller.startClipDrag(clip);

      // Update drag (simulate moving by 5 seconds)
      final updatedClip = clip.copyWith(timelineStartTime: 5.0);
      controller.updateClipDrag(updatedClip);

      // Still no history
      expect(controller.history.canUndo, isFalse);

      // End drag
      controller.endClipDrag(track);

      expect(controller.history.canUndo, isTrue);

      // Check if clip moved
      expect(track.clips[0].timelineStartTime, 5.0);

      // Verify undo restores exact original state
      controller.undo();
      expect(track.clips[0].timelineStartTime, 0.0);
      expect(controller.history.canUndo, isFalse);

      // Verify redo
      controller.redo();
      expect(track.clips[0].timelineStartTime, 5.0);
    });

    test('Unchanged drag gesture does not create history entry', () {
      final track = mockProject.tracks[0];
      final clip = track.clips[0];

      controller.startClipDrag(clip);

      // Simulating picking it up and putting it back in exact same spot
      controller.updateClipDrag(clip);
      controller.endClipDrag(track);

      expect(controller.history.canUndo, isFalse);
    });
  });
}
