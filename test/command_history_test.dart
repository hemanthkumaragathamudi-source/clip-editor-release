import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';
import 'package:clip_editor/editor/controllers/command_history.dart';

void main() {
  group('Command History & Commands', () {
    late CommandHistory history;
    late TimelineTrack track;
    late TimelineClip clip;

    setUp(() {
      history = CommandHistory();
      clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        sourceDuration: 10.0,
        timelineStartTime: 0.0,
      );
      track = TimelineTrack(id: 't1', type: 'video', clips: [clip]);
    });

    test('TrimClipCommand undo/redo', () {
      final newClip = clip.copyWith(
        sourceDuration: 5.0,
        timelineStartTime: 2.0,
      );
      final cmd = TrimClipCommand(
        track: track,
        originalClip: clip,
        newClip: newClip,
      );

      history.execute(cmd);
      expect(track.clips[0].sourceDuration, 5.0);
      expect(track.clips[0].timelineStartTime, 2.0);

      history.undo();
      expect(track.clips[0].sourceDuration, 10.0);
      expect(track.clips[0].timelineStartTime, 0.0);

      history.redo();
      expect(track.clips[0].sourceDuration, 5.0);
      expect(track.clips[0].timelineStartTime, 2.0);
    });

    test('SplitClipCommand undo/redo', () {
      final cmd = SplitClipCommand(
        track: track,
        originalClip: clip,
        splitTimeInTimeline: 4.0,
      );

      history.execute(cmd);
      expect(track.clips.length, 2);
      expect(track.clips[0].sourceDuration, 4.0); // 4.0 - 0.0
      expect(track.clips[1].sourceDuration, 6.0); // 10.0 - 4.0
      expect(track.clips[1].timelineStartTime, 4.0);

      history.undo();
      expect(track.clips.length, 1);
      expect(track.clips[0].id, 'c1');
      expect(track.clips[0].sourceDuration, 10.0);

      history.redo();
      expect(track.clips.length, 2);
    });
  });
}
