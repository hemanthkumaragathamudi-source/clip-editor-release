import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

void main() {
  group('Phase 5D: Dynamic Track Management Tests', () {
    late TimelineController timelineController;
    late MockMediaPlayerService mockMediaPlayer;
    late TimelinePlaybackController playbackController;
    late EditorProject testProject;

    setUp(() {
      timelineController = TimelineController();
      mockMediaPlayer = MockMediaPlayerService();

      testProject = EditorProject(
        id: 'p-dyn-track',
        name: 'Dynamic Track Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(id: 't-vid-0', type: 'video', clips: [
            TimelineClip(id: 'c-0', mediaAssetId: 'a1', timelineStartTime: 0.0, sourceDuration: 5.0),
          ]),
          TimelineTrack(id: 't-aud-0', type: 'audio', clips: []),
          TimelineTrack(id: 't-cap-0', type: 'caption', clips: []),
          TimelineTrack(id: 't-txt-0', type: 'text', clips: []),
        ],
      );

      timelineController.setProject(testProject);
      playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: mockMediaPlayer,
      );
    });

    tearDown(() {
      playbackController.dispose();
      timelineController.dispose();
    });

    test('Default project tracks match specification: 1 video, 1 audio, 1 caption, 1 text', () {
      expect(testProject.tracks.length, 4);
      expect(testProject.tracks[0].type, 'video');
      expect(testProject.tracks[1].type, 'audio');
      expect(testProject.tracks[2].type, 'caption');
      expect(testProject.tracks[3].type, 'text');
    });

    test('Add video track defaults to unmuted with volume 1.0', () {
      final newTrack = timelineController.addTrack('video');
      expect(newTrack.type, 'video');
      expect(newTrack.isMuted, false);
      expect(newTrack.volume, 1.0);
      expect(testProject.tracks.contains(newTrack), true);
      expect(testProject.tracks.length, 5);
    });

    test('Add audio, caption, and text tracks', () {
      final aud = timelineController.addTrack('audio');
      final cap = timelineController.addTrack('caption');
      final txt = timelineController.addTrack('text');

      expect(aud.type, 'audio');
      expect(cap.type, 'caption');
      expect(txt.type, 'text');
      expect(testProject.tracks.length, 7);
    });

    test('Undo and Redo add track', () {
      final newTrack = timelineController.addTrack('video');
      expect(testProject.tracks.contains(newTrack), true);

      timelineController.undo();
      expect(testProject.tracks.contains(newTrack), false);

      timelineController.redo();
      expect(testProject.tracks.any((t) => t.id == newTrack.id), true);
    });

    test('Delete track removes track and undo restores it at original index with clips', () {
      final trackToDelete = testProject.tracks[0];
      final originalClip = trackToDelete.clips.first;

      timelineController.deleteTrack(trackToDelete);
      expect(testProject.tracks.contains(trackToDelete), false);
      expect(testProject.tracks.length, 3);

      // Undo restores track at index 0 with original clip preserved
      timelineController.undo();
      expect(testProject.tracks.length, 4);
      expect(testProject.tracks[0].id, trackToDelete.id);
      expect(testProject.tracks[0].clips.first.id, originalClip.id);

      // Redo re-deletes track
      timelineController.redo();
      expect(testProject.tracks.contains(trackToDelete), false);
    });

    test('Reorder tracks moves track and preserves clips and properties', () {
      // Reorder track 0 (video) to index 2
      final videoTrack = testProject.tracks[0];
      final audioTrack = testProject.tracks[1];

      timelineController.reorderTrack(0, 2);
      expect(testProject.tracks[2].id, videoTrack.id);
      expect(testProject.tracks[0].id, audioTrack.id);

      // Undo reorders back
      timelineController.undo();
      expect(testProject.tracks[0].id, videoTrack.id);
      expect(testProject.tracks[1].id, audioTrack.id);

      // Redo re-applies reorder
      timelineController.redo();
      expect(testProject.tracks[2].id, videoTrack.id);
      expect(testProject.tracks[0].id, audioTrack.id);
    });

    test('Deleted video track releases secondary player lease safely', () {
      // Add a 2nd video track with a usable video clip
      final secTrack = timelineController.addTrack('video');
      secTrack.clips.add(
        TimelineClip(
          id: 'c-sec-del',
          mediaAssetId: 'a1',
          timelineStartTime: 0.0,
          sourceDuration: 5.0,
        ),
      );
      timelineController.markProjectDirty();
      timelineController.setPlayheadPosition(0.0);

      // Lease should be active
      expect(playbackController.activeVideoLeases.containsKey(secTrack.id), true);

      // Delete the secondary track
      timelineController.deleteTrack(secTrack);

      // Lease should be released immediately
      expect(playbackController.activeVideoLeases.containsKey(secTrack.id), false);
    });

    test('Reordering secondary video track to foreground releases former secondary lease', () {
      // Add a 2nd video track (index 4) with a usable video clip
      final secTrack = timelineController.addTrack('video');
      secTrack.clips.add(
        TimelineClip(
          id: 'c-sec-reord',
          mediaAssetId: 'a1',
          timelineStartTime: 0.0,
          sourceDuration: 5.0,
        ),
      );
      timelineController.markProjectDirty();
      timelineController.setPlayheadPosition(0.0);
      expect(playbackController.activeVideoLeases.containsKey(secTrack.id), true);

      // Move secTrack to index 0 (foreground)
      final oldIndex = testProject.tracks.indexOf(secTrack);
      timelineController.reorderTrack(oldIndex, 0);

      // secTrack is now at index 0 (Slot 0 foreground player). Its secondary lease must be released!
      expect(testProject.tracks[0].id, secTrack.id);
      expect(playbackController.activeVideoLeases.containsKey(secTrack.id), false);
    });

    test('Project serialization preserves all tracks and their properties', () {
      timelineController.addTrack('video');
      final json = testProject.toJson();

      final restored = EditorProject.fromJson(json);
      expect(restored.tracks.length, testProject.tracks.length);
      for (int i = 0; i < restored.tracks.length; i++) {
        expect(restored.tracks[i].id, testProject.tracks[i].id);
        expect(restored.tracks[i].type, testProject.tracks[i].type);
        expect(restored.tracks[i].isMuted, testProject.tracks[i].isMuted);
        expect(restored.tracks[i].volume, testProject.tracks[i].volume);
      }
    });
  });
}
