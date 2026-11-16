import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/services/media_player_service.dart';

class TestMediaPlayerService implements MediaPlayerService {
  final List<String> openedPaths = [];
  final List<Duration> seekPositions = [];
  int playCallCount = 0;
  int pauseCallCount = 0;
  bool isPlaying = false;

  @override
  void initialize() {}

  @override
  void dispose() {}

  @override
  void open(String path) {
    openedPaths.add(path);
  }

  @override
  Widget buildVideoWidget() => const SizedBox();

  @override
  void play() {
    playCallCount++;
    isPlaying = true;
  }

  @override
  void pause() {
    pauseCallCount++;
    isPlaying = false;
  }

  @override
  void seek(Duration position) {
    seekPositions.add(position);
  }

  double currentVolume = 1.0;
  @override
  double get volume => currentVolume;

  @override
  void setVolume(double volume) {
    currentVolume = volume.clamp(0.0, 1.0);
  }

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration> get durationStream => const Stream.empty();

  @override
  Stream<bool> get isPlayingStream => const Stream.empty();
}

void main() {
  group('TimelinePlaybackController', () {
    late TimelineController timelineController;
    late TestMediaPlayerService testPlayer;
    late EditorProject project;
    late TimelinePlaybackController playbackController;

    setUp(() {
      timelineController = TimelineController();
      testPlayer = TestMediaPlayerService();

      // Project setup:
      // Asset 1: id 'a1', path 'path/video1.mp4', duration 10.0s
      // Asset 2: id 'a2', path 'path/video2.mp4', duration 15.0s
      // Track 'video':
      // Clip 1: id 'c1', asset 'a1', timelineStart 0.0, sourceStart 2.0, sourceDuration 4.0 (timeline: 0.0 to 4.0)
      // Gap: 4.0 to 6.0
      // Clip 2: id 'c2', asset 'a2', timelineStart 6.0, sourceStart 1.0, sourceDuration 5.0 (timeline: 6.0 to 11.0)
      project = EditorProject(
        id: 'p1',
        name: 'Test Project',
        mediaAssets: [
          MediaAsset(
            id: 'a1',
            path: 'path/video1.mp4',
            type: 'video',
            durationSeconds: 10.0,
          ),
          MediaAsset(
            id: 'a2',
            path: 'path/video2.mp4',
            type: 'video',
            durationSeconds: 15.0,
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
                sourceStartTime: 2.0,
                sourceDuration: 4.0,
              ),
              TimelineClip(
                id: 'c2',
                mediaAssetId: 'a2',
                timelineStartTime: 6.0,
                sourceStartTime: 1.0,
                sourceDuration: 5.0,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);
      playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: testPlayer,
      );
    });

    tearDown(() {
      playbackController.dispose();
      timelineController.dispose();
    });

    test('1. Timeline-to-source timestamp mapping', () {
      final clip1 = project.tracks.first.clips[0];
      final clip2 = project.tracks.first.clips[1];

      // Clip 1: timelineStart = 0.0, sourceStart = 2.0
      expect(playbackController.mapTimelineToSourceTime(clip1, 0.0), 2.0);
      expect(playbackController.mapTimelineToSourceTime(clip1, 2.5), 4.5);
      expect(playbackController.mapTimelineToSourceTime(clip1, 4.0), 6.0);

      // Clip 1 reverse mapping
      expect(playbackController.mapSourceToTimelineTime(clip1, 2.0), 0.0);
      expect(playbackController.mapSourceToTimelineTime(clip1, 4.5), 2.5);

      // Clip 2: timelineStart = 6.0, sourceStart = 1.0
      expect(playbackController.mapTimelineToSourceTime(clip2, 6.0), 1.0);
      expect(playbackController.mapTimelineToSourceTime(clip2, 8.5), 3.5);
      expect(playbackController.mapTimelineToSourceTime(clip2, 11.0), 6.0);

      // Clip 2 reverse mapping
      expect(playbackController.mapSourceToTimelineTime(clip2, 1.0), 6.0);
      expect(playbackController.mapSourceToTimelineTime(clip2, 3.5), 8.5);
    });

    test('2. Seeking into a clip sets correct media source and offset', () {
      // Seek to 2.5s (inside clip 1, source offset should be 2.0 + 2.5 = 4.5s)
      playbackController.seek(2.5);

      expect(timelineController.playheadPosition, 2.5);
      expect(playbackController.activeClip?.id, 'c1');
      expect(playbackController.isGap, isFalse);
      expect(playbackController.currentlyLoadedAssetPath, 'path/video1.mp4');
      expect(testPlayer.seekPositions.last, const Duration(milliseconds: 4500));
    });

    test('3. Switching between two clips switches source asset and seeks correctly', () {
      // Seek to clip 1 at 1.0s
      playbackController.seek(1.0);
      expect(playbackController.activeClip?.id, 'c1');
      expect(testPlayer.openedPaths.last, 'path/video1.mp4');
      expect(testPlayer.seekPositions.last, const Duration(milliseconds: 3000));

      // Now seek to clip 2 at 7.5s (sourceStartTime = 1.0, offset = 7.5 - 6.0 = 1.5 -> source 2.5s)
      playbackController.seek(7.5);
      expect(playbackController.activeClip?.id, 'c2');
      expect(playbackController.isGap, isFalse);
      expect(testPlayer.openedPaths.last, 'path/video2.mp4');
      expect(testPlayer.seekPositions.last, const Duration(milliseconds: 2500));
    });

    test('4. Playback through timeline gaps pauses player and flags gap', () {
      // Timeline has gap between 4.0s and 6.0s
      playbackController.seek(5.0);

      expect(playbackController.activeClip, isNull);
      expect(playbackController.isGap, isTrue);
      expect(testPlayer.isPlaying, isFalse);
    });

    test('5. Total timeline duration calculation', () {
      // Clip 1 ends at 4.0s, Clip 2 ends at 6.0 + 5.0 = 11.0s
      expect(playbackController.getTotalTimelineDuration(), 11.0);
    });

    test('6. Playback stopping at timeline end', () async {
      // Seek near end of timeline (10.9s, total is 11.0s)
      playbackController.seek(10.9);
      expect(timelineController.playheadPosition, 10.9);

      // Start playback
      playbackController.play();
      expect(playbackController.isPlaying, isTrue);

      // Wait enough for the ticker to exceed 11.0s (at least 150ms)
      await Future.delayed(const Duration(milliseconds: 200));

      // Should have clamped to 11.0 and paused
      expect(playbackController.isPlaying, isFalse);
      expect(timelineController.playheadPosition, 11.0);
    });

    test('7. Play at timeline end wraps to beginning', () {
      playbackController.seek(11.0);
      expect(timelineController.playheadPosition, 11.0);

      playbackController.play();
      expect(playbackController.isPlaying, isTrue);
      // Playhead should have wrapped to 0.0
      expect(timelineController.playheadPosition, 0.0);
      expect(playbackController.activeClip?.id, 'c1');
      playbackController.pause();
    });

    test('8. Play and Pause controls media player state', () {
      playbackController.seek(1.0); // Inside clip 1

      playbackController.play();
      expect(playbackController.isPlaying, isTrue);
      expect(testPlayer.isPlaying, isTrue);

      playbackController.pause();
      expect(playbackController.isPlaying, isFalse);
      expect(testPlayer.isPlaying, isFalse);

      playbackController.togglePlayPause();
      expect(playbackController.isPlaying, isTrue);

      playbackController.togglePlayPause();
      expect(playbackController.isPlaying, isFalse);
    });
  });
}
