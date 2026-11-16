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
        mediaAssets: [
          MediaAsset(
            id: 'm1',
            path: 'video.mp4',
            type: 'video',
            durationSeconds: 10.0,
          ),
        ],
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

    test('Source media boundary validation: getMaxSourceDuration and clampClipToSourceBounds', () {
      final clip = mockProject.tracks.first.clips.first;

      // Asset m1 duration is 10.0s
      expect(controller.getMaxSourceDuration(clip), 10.0);

      // Clamping negative source start time
      final negativeStartClip = clip.copyWith(sourceStartTime: -2.0);
      final clampedNegative = controller.clampClipToSourceBounds(negativeStartClip);
      expect(clampedNegative.sourceStartTime, 0.0);

      // Clamping minimum duration to 0.1s
      final zeroDurationClip = clip.copyWith(sourceDuration: 0.05);
      final clampedZeroDuration = controller.clampClipToSourceBounds(zeroDurationClip);
      expect(clampedZeroDuration.sourceDuration, 0.1);

      // Clamping duration that exceeds source media duration (10.0s max)
      // sourceStartTime 8.0 + sourceDuration 5.0 = 13.0 > 10.0
      final overlongClip = clip.copyWith(sourceStartTime: 8.0, sourceDuration: 5.0);
      final clampedOverlong = controller.clampClipToSourceBounds(overlongClip);
      expect(clampedOverlong.sourceStartTime, 8.0);
      expect(clampedOverlong.sourceDuration, 2.0); // 10.0 - 8.0 = 2.0s
    });

    test('Source media boundary validation: endClipDrag clamps trim to source bounds', () {
      final track = mockProject.tracks.first;
      final originalClip = track.clips.first; // 0.0 to 5.0, sourceStart 0.0

      controller.startClipDrag(originalClip);
      // Try to drag end past the 10.0s asset duration (e.g. duration 15.0s)
      final invalidDragClip = originalClip.copyWith(sourceDuration: 15.0);
      controller.updateClipDrag(invalidDragClip);
      controller.endClipDrag(track);

      // The executed TrimClipCommand should have clamped sourceDuration to 10.0s
      final trimmedClip = track.clips.first;
      expect(trimmedClip.sourceDuration, 10.0);
    });

    test('Track controls: mute, lock, visibility, and volume', () {
      final track = mockProject.tracks.first;
      expect(track.isMuted, isFalse);
      expect(track.isLocked, isFalse);
      expect(track.isHidden, isFalse);
      expect(track.volume, 1.0);

      controller.toggleTrackMute(track);
      expect(track.isMuted, isTrue);

      controller.toggleTrackLock(track);
      expect(track.isLocked, isTrue);

      controller.toggleTrackVisibility(track);
      expect(track.isHidden, isTrue);

      controller.setTrackVolume(track, 0.65);
      expect(track.volume, 0.65);

      // Volume clamps to 0.0 - 1.0
      controller.setTrackVolume(track, 1.5);
      expect(track.volume, 1.0);
      controller.setTrackVolume(track, -0.2);
      expect(track.volume, 0.0);
    });

    test('Locked track prevents splitting, deleting, and duplicating', () {
      final track = mockProject.tracks.first;
      final clip = track.clips.first;
      controller.selectClip(clip.id);
      controller.toggleTrackLock(track);

      controller.setPlayheadPosition(2.0);
      controller.splitSelectedClipAtPlayhead();
      // Should not split
      expect(track.clips.length, 1);

      controller.duplicateSelectedClip();
      // Should not duplicate
      expect(track.clips.length, 1);

      controller.deleteSelectedClip();
      // Should not delete
      expect(track.clips.length, 1);
    });

    test('Cross-track movement: compatibility and moveClipToTrack', () {
      final trackV1 = mockProject.tracks.first;
      final trackV2 = TimelineTrack(id: 't-v2', type: 'video', clips: []);
      final trackA1 = TimelineTrack(id: 't-a1', type: 'audio', clips: []);
      final trackT1 = TimelineTrack(id: 't-t1', type: 'text', clips: []);
      mockProject.tracks.addAll([trackV2, trackA1, trackT1]);

      final videoClip = trackV1.clips.first;
      final textClip = TimelineClip(
        id: 'c-text',
        mediaAssetId: 'm-text',
        timelineStartTime: 0.0,
        sourceDuration: 2.0,
        textConfig: TextOverlay(text: 'Title'),
      );
      trackT1.clips.add(textClip);

      // Compatibility validation
      expect(controller.isClipCompatibleWithTrack(videoClip, trackV2), isTrue);
      expect(controller.isClipCompatibleWithTrack(videoClip, trackA1), isTrue); // Video has audio
      expect(controller.isClipCompatibleWithTrack(videoClip, trackT1), isFalse); // Cannot place on text track
      expect(controller.isClipCompatibleWithTrack(textClip, trackV1), isFalse); // Cannot place text on video track
      expect(controller.isClipCompatibleWithTrack(textClip, trackT1), isTrue);

      // Move video clip from V1 to V2
      final moveSuccess = controller.moveClipToTrack(videoClip, trackV2, newStartTime: 3.0);
      expect(moveSuccess, isTrue);
      expect(trackV1.clips.isEmpty, isTrue);
      expect(trackV2.clips.length, 1);
      expect(trackV2.clips.first.timelineStartTime, 3.0);

      // Undo cross-track move
      controller.undo();
      expect(trackV1.clips.length, 1);
      expect(trackV2.clips.isEmpty, isTrue);

      // Redo cross-track move
      controller.redo();
      expect(trackV1.clips.isEmpty, isTrue);
      expect(trackV2.clips.length, 1);
    });

    test('Overlap detection and preventOverlap flag', () {
      final track = mockProject.tracks.first;
      // track has clip 1 at 0.0 to 5.0
      final clip2 = TimelineClip(
        id: 'c2',
        mediaAssetId: 'm1',
        timelineStartTime: 3.0,
        sourceDuration: 4.0,
      );

      // Overlaps because 3.0 < 5.0 and 7.0 > 0.0
      expect(controller.hasOverlapOnTrack(track, clip2), isTrue);

      // Non-overlapping clip at 6.0 to 9.0
      final clip3 = TimelineClip(
        id: 'c3',
        mediaAssetId: 'm1',
        timelineStartTime: 6.0,
        sourceDuration: 3.0,
      );
      expect(controller.hasOverlapOnTrack(track, clip3), isFalse);

      // moveClipToTrack with preventOverlap: true rejects overlapping placement
      final moveOverlap = controller.moveClipToTrack(
        clip2,
        track,
        newStartTime: 2.0,
        preventOverlap: true,
      );
      expect(moveOverlap, isFalse);
    });

    test('Frame navigation via stepFrame', () {
      controller.setPlayheadPosition(1.0);
      controller.stepFrame(1, fps: 30.0);
      // 1.0 + 1/30 = 1.0333333333333334
      expect(controller.playheadPosition, closeTo(1.0333, 0.001));

      controller.stepFrame(-2, fps: 30.0);
      expect(controller.playheadPosition, closeTo(0.9667, 0.001));

      // Stepping back past zero clamps to 0.0
      controller.stepFrame(-100, fps: 30.0);
      expect(controller.playheadPosition, 0.0);
    });
  });
}
