import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/models/project_models.dart';

void main() {
  group('Project Models Serialization', () {
    test('EditorProject fromJson/toJson roundtrip', () {
      final project = EditorProject(
        id: 'proj-123',
        name: 'My Project',
        mediaAssets: [
          MediaAsset(
            id: 'media-1',
            path: '/path/video.mp4',
            type: 'video',
            durationSeconds: 60.0,
          ),
        ],
        tracks: [
          TimelineTrack(
            id: 'track-1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'clip-1',
                mediaAssetId: 'media-1',
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
                timelineStartTime: 5.0,
              ),
            ],
          ),
        ],
        exportSettings: ExportSettings(
          format: 'mkv',
          resolutionWidth: 1280,
          resolutionHeight: 720,
          fps: 24,
        ),
      );

      final jsonMap = project.toJson();
      final newProject = EditorProject.fromJson(jsonMap);

      expect(newProject.id, 'proj-123');
      expect(newProject.name, 'My Project');
      expect(newProject.formatVersion, 1);

      expect(newProject.mediaAssets.length, 1);
      expect(newProject.mediaAssets.first.id, 'media-1');
      expect(newProject.mediaAssets.first.durationSeconds, 60.0);

      expect(newProject.tracks.length, 1);
      expect(newProject.tracks.first.clips.length, 1);

      final clip = newProject.tracks.first.clips.first;
      expect(clip.id, 'clip-1');
      expect(clip.mediaAssetId, 'media-1');
      expect(clip.sourceStartTime, 0.0);
      expect(clip.sourceDuration, 10.0);
      expect(clip.timelineStartTime, 5.0);

      expect(newProject.exportSettings?.format, 'mkv');
      expect(newProject.exportSettings?.fps, 24);
    });

    test(
      'CaptionSegment and TextOverlay and EffectConfig serialize properly',
      () {
        final clip = TimelineClip(
          id: 'clip-2',
          mediaAssetId: 'media-2',
          sourceDuration: 5.0,
          timelineStartTime: 0.0,
          captionConfig: CaptionSegment(
            text: 'Hello',
            startOffset: 0.0,
            duration: 2.0,
          ),
          textConfig: TextOverlay(
            text: 'Title',
            fontSize: 40.0,
            colorHex: '#000000',
          ),
          effectConfig: EffectConfig(type: 'blur', parameters: {'radius': 10}),
        );

        final jsonMap = clip.toJson();
        final newClip = TimelineClip.fromJson(jsonMap);

        expect(newClip.captionConfig?.text, 'Hello');
        expect(newClip.textConfig?.colorHex, '#000000');
        expect(newClip.effectConfig?.type, 'blur');
        expect(newClip.effectConfig?.parameters['radius'], 10);
      },
    );
  });
}
