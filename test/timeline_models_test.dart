import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/models/project_models.dart';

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
}
