import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';

void main() {
  group('Timeline Source Time vs Timeline Time', () {
    test('TimelineClip tracks source vs timeline distinct times', () {
      final clip = TimelineClip(
        id: 'clip-1',
        mediaAssetId: 'media-1',
        sourceStartTime: 10.5,
        sourceDuration: 5.0,
        timelineStartTime: 0.0,
      );

      expect(clip.sourceStartTime, 10.5);
      expect(clip.timelineStartTime, 0.0);
      expect(clip.sourceDuration, 5.0);
    });
  });

  group('TimelineCommand (Delete & Duplicate)', () {
    test('DeleteClipCommand removes and restores clip', () {
      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        sourceDuration: 5,
        timelineStartTime: 0,
      );
      final track = TimelineTrack(id: 't1', type: 'video', clips: [clip]);

      final command = DeleteClipCommand(track: track, clip: clip);

      command.execute();
      expect(track.clips.isEmpty, true);

      command.undo();
      expect(track.clips.length, 1);
      expect(track.clips.first.id, 'c1');
    });

    test('DuplicateClipCommand copies clip to right', () {
      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        sourceDuration: 5,
        timelineStartTime: 0,
      );
      final track = TimelineTrack(id: 't1', type: 'video', clips: [clip]);

      final command = DuplicateClipCommand(track: track, originalClip: clip);

      command.execute();
      expect(track.clips.length, 2);
      expect(track.clips[1].timelineStartTime, 5.0);

      command.undo();
      expect(track.clips.length, 1);
      expect(track.clips.first.id, 'c1');
    });
  });
}
