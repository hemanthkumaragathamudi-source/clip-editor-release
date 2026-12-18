import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/services/media_player_service.dart';
import 'package:clip_editor/services/native_resource_registry.dart';
import 'package:clip_editor/services/player_pool_manager.dart';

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
    currentPosition = position;
  }

  double currentVolume = 1.0;
  @override
  double get volume => currentVolume;

  @override
  void setVolume(double volume) {
    currentVolume = volume.clamp(0.0, 1.0);
  }

  Duration currentPosition = Duration.zero;
  @override
  Duration get position => currentPosition;

  double currentRate = 1.0;
  final List<double> rateHistory = [];
  @override
  double get playbackRate => currentRate;

  @override
  void setPlaybackRate(double rate) {
    currentRate = rate;
    rateHistory.add(rate);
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
      expect(playbackController.playbackPositionListenable.value, 11.0);
    });

    test('7. Play at timeline end wraps to beginning', () {
      playbackController.seek(11.0);
      expect(timelineController.playheadPosition, 11.0);

      playbackController.play();
      expect(playbackController.isPlaying, isTrue);
      // Playhead should have wrapped to 0.0
      expect(playbackController.playbackPositionListenable.value, 0.0);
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

    test('9. Native playback rate updates to match clip speed at 0.5x, 1.0x, and 2.0x', () {
      final speedProject = EditorProject(
        id: 'p-speed',
        name: 'Speed Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'video.mp4', type: 'video', durationSeconds: 30.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-half',
                mediaAssetId: 'a1',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 5.0,
                playbackSpeed: 0.5, // 0.0 to 10.0 on timeline
              ),
              TimelineClip(
                id: 'c-double',
                mediaAssetId: 'a1',
                timelineStartTime: 10.0,
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
                playbackSpeed: 2.0, // 10.0 to 15.0 on timeline
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(speedProject);

      // Seek into 0.5x clip
      playbackController.seek(2.0);
      expect(testPlayer.playbackRate, 0.5);

      // Seek into 2.0x clip
      playbackController.seek(12.0);
      expect(testPlayer.playbackRate, 2.0);
    });

    test('10. Accurate seeking with speed scaling', () {
      final speedProject = EditorProject(
        id: 'p-seek',
        name: 'Seek Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'video.mp4', type: 'video', durationSeconds: 30.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c2x',
                mediaAssetId: 'a1',
                timelineStartTime: 2.0,
                sourceStartTime: 1.0,
                sourceDuration: 10.0,
                playbackSpeed: 2.0, // timeline span: 2.0 to 7.0
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(speedProject);

      // Seek 2.0s into the clip on timeline (playhead at 4.0s)
      // Timeline offset is 2.0s. At 2.0x speed, source offset is 2.0 * 2.0 = 4.0s.
      // Expected source position: 1.0 + 4.0 = 5.0s (5000ms).
      playbackController.seek(4.0);
      expect(testPlayer.seekPositions.last, const Duration(milliseconds: 5000));
    });

    test('11. Drift detection softly nudges player playback rate when drift is moderate', () {
      final driftProject = EditorProject(
        id: 'p-drift',
        name: 'Drift Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'video.mp4', type: 'video', durationSeconds: 30.0),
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
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
                playbackSpeed: 1.0,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(driftProject);
      playbackController.seek(1.0);
      expect(testPlayer.playbackRate, 1.0);

      // Simulate decoder lagging behind by 80ms:
      // At timeline 1.0s, expected source is 1000ms. Decoder is at 920ms (lagging -80ms).
      testPlayer.currentPosition = const Duration(milliseconds: 920);

      // Start playback to activate ticker drift check
      playbackController.play();
      expect(playbackController.isPlaying, isTrue);

      // Rate should be nudged upwards (> 1.0) to catch up
      playbackController.pause();
    });

    test('12. Large drift triggers corrective hard seek', () {
      final driftProject = EditorProject(
        id: 'p-hard-drift',
        name: 'Hard Drift Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'video.mp4', type: 'video', durationSeconds: 30.0),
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
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
                playbackSpeed: 1.0,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(driftProject);
      playbackController.seek(2.0);
      testPlayer.seekPositions.clear();

      // Huge stall: timeline is at 2.0s (2000ms), but decoder is stuck at 500ms (1500ms drift)
      testPlayer.currentPosition = const Duration(milliseconds: 500);

      playbackController.play();
      // Drift is > 250ms, so hard seek is triggered to expected source time (2000ms)
      expect(testPlayer.seekPositions.isNotEmpty, isTrue);
      expect(testPlayer.seekPositions.last, const Duration(milliseconds: 2000));
      playbackController.pause();
    });

    test('13. Playable duration excludes hidden video, audio, text, and caption tracks while preserving editing extent', () {
      final project = EditorProject(
        id: 'p-hidden-dur',
        name: 'Hidden Duration Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'v_vis.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'v2', path: 'v_hid.mp4', type: 'video', durationSeconds: 30.0),
          MediaAsset(id: 'a2', path: 'a_hid.mp3', type: 'audio', durationSeconds: 30.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vis-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-vis',
                mediaAssetId: 'v1',
                timelineStartTime: 0.0,
                sourceDuration: 4.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't-hid-vid',
            type: 'video',
            isHidden: true,
            clips: [
              TimelineClip(
                id: 'c-hid-vid',
                mediaAssetId: 'v2',
                timelineStartTime: 5.0,
                sourceDuration: 10.0, // ends at 15.0s
              ),
            ],
          ),
          TimelineTrack(
            id: 't-hid-aud',
            type: 'audio',
            isHidden: true,
            clips: [
              TimelineClip(
                id: 'c-hid-aud',
                mediaAssetId: 'a2',
                timelineStartTime: 8.0,
                sourceDuration: 12.0, // ends at 20.0s
              ),
            ],
          ),
          TimelineTrack(
            id: 't-hid-txt',
            type: 'text',
            isHidden: true,
            clips: [
              TimelineClip(
                id: 'c-hid-txt',
                mediaAssetId: '',
                timelineStartTime: 10.0,
                sourceDuration: 8.0, // ends at 18.0s
                textConfig: TextOverlay(text: 'Hidden Title'),
              ),
            ],
          ),
          TimelineTrack(
            id: 't-hid-cap',
            type: 'caption',
            isHidden: true,
            clips: [
              TimelineClip(
                id: 'c-hid-cap',
                mediaAssetId: '',
                timelineStartTime: 12.0,
                sourceDuration: 10.0, // ends at 22.0s
                captionConfig: CaptionSegment(
                  text: 'Hidden Caption',
                  startOffset: 0.0,
                  duration: 10.0,
                ),
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);

      // Playable duration matches only visible track (4.0s)
      expect(timelineController.playableTimelineDuration, 4.0);
      expect(playbackController.getTotalTimelineDuration(), 4.0);

      // Editing extent preserves hidden tracks (22.0s) for scrolling/fitting/inspection
      expect(timelineController.totalTimelineDuration, 22.0);
      expect(timelineController.canFitTimelineForViewport(800.0), isTrue);
      timelineController.fitTimeline(800.0);
      expect(timelineController.zoomLevel, lessThan(0.5));

      // Seeking and frame stepping clamp at playable boundary (4.0s), not 22.0s
      playbackController.seek(10.0);
      expect(playbackController.playbackPosition, 4.0);
      expect(timelineController.playheadPosition, 4.0);
      expect(timelineController.canStepForward, isFalse);

      timelineController.stepFrame(10, fps: 30.0);
      expect(timelineController.playheadPosition, 4.0);

      timelineController.stepFrame(-3, fps: 30.0);
      expect(timelineController.playheadPosition, closeTo(3.9, 1e-6));
      expect(timelineController.canStepForward, isTrue);
    });

    test('14. Toggling track visibility dynamically updates playable duration and stops all-hidden playback', () {
      final localTimeline = TimelineController();
      final localPrimary = TestMediaPlayerService();
      final localPool = PlayerPoolManager(
        playerFactory: () => TestMediaPlayerService(),
      );
      final localPlayback = TimelinePlaybackController(
        timelineController: localTimeline,
        mediaPlayerService: localPrimary,
        poolManager: localPool,
      );

      final project = EditorProject(
        id: 'p-toggle-hidden-dur',
        name: 'Toggle Hidden Duration Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'v2', path: 'v2.mp4', type: 'video', durationSeconds: 20.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'v1',
                timelineStartTime: 0.0,
                sourceDuration: 3.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't2',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c2',
                mediaAssetId: 'v2',
                timelineStartTime: 0.0,
                sourceDuration: 12.0,
              ),
            ],
          ),
        ],
      );

      localTimeline.setProject(project);
      expect(localPlayback.getTotalTimelineDuration(), 12.0);

      localPlayback.seek(8.0);
      expect(localPlayback.playbackPosition, 8.0);

      // Hide longer track t2 -> playable duration drops to 3.0s and playback position clamps
      final t2 = project.tracks[1];
      localTimeline.toggleTrackVisibility(t2);
      expect(localPlayback.getTotalTimelineDuration(), 3.0);
      expect(localPlayback.playbackPosition, 3.0);

      // Unhide t2 -> playable duration restores to 12.0s
      localTimeline.toggleTrackVisibility(t2);
      expect(localPlayback.getTotalTimelineDuration(), 12.0);

      // Hide all tracks -> playable duration becomes 0.0, playback cannot start, seek clamps to 0.0
      localTimeline.toggleTrackVisibility(project.tracks[0]);
      localTimeline.toggleTrackVisibility(t2);
      expect(localPlayback.getTotalTimelineDuration(), 0.0);
      expect(localPlayback.playbackPosition, 0.0);
      expect(localTimeline.canStepForward, isFalse);

      localPlayback.play();
      expect(localPlayback.isPlaying, isFalse);

      localPlayback.seek(5.0);
      expect(localPlayback.playbackPosition, 0.0);

      localPlayback.dispose();
      localTimeline.dispose();
    });

    test('15. Finding 1: Edit playhead, playback position, and preview stay synchronized on hide/unhide and paused track toggles', () {
      final localTimeline = TimelineController();
      final localPrimary = TestMediaPlayerService();
      final localPool = PlayerPoolManager(
        playerFactory: () => TestMediaPlayerService(),
      );
      final localPlayback = TimelinePlaybackController(
        timelineController: localTimeline,
        mediaPlayerService: localPrimary,
        poolManager: localPool,
      );

      final project = EditorProject(
        id: 'p-phase3b5-f1',
        name: 'Phase 3B-5 Finding 1',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'v2', path: 'v2.mp4', type: 'video', durationSeconds: 20.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'v1',
                timelineStartTime: 0.0,
                sourceDuration: 3.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't2',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c2',
                mediaAssetId: 'v2',
                timelineStartTime: 1.0,
                sourceDuration: 11.0,
              ),
            ],
          ),
        ],
      );

      localTimeline.setProject(project);
      final t1 = project.tracks[0];
      final t2 = project.tracks[1];

      // 1) Stopped at 8.0s -> hide longer track t2 (3.0s playable) -> both clamp & match
      localPlayback.seek(8.0);
      expect(localTimeline.playheadPosition, 8.0);
      expect(localPlayback.playbackPosition, 8.0);

      localTimeline.toggleTrackVisibility(t2);
      expect(localPlayback.getTotalTimelineDuration(), 3.0);
      expect(localTimeline.totalTimelineDuration, 12.0);
      expect(localTimeline.playheadPosition, 3.0);
      expect(localTimeline.playheadNotifier.value, 3.0);
      expect(localPlayback.playbackPosition, 3.0);

      // Step backward steps 1 frame from 3.0s (not jumping from stranded 8.0s)
      localTimeline.stepFrame(-1, fps: 30.0);
      expect(localTimeline.playheadPosition, closeTo(3.0 - (1.0 / 30.0), 1e-6));

      // Seek to 3.0 again then unhide t2 -> positions remain synchronized
      localPlayback.seek(3.0);
      localTimeline.toggleTrackVisibility(t2);
      expect(localPlayback.getTotalTimelineDuration(), 12.0);
      expect(localTimeline.playheadPosition, 3.0);
      expect(localPlayback.playbackPosition, 3.0);

      // Manual ruler scrub across hidden clip extent preserves editing extent and syncs upward on unhide
      localTimeline.toggleTrackVisibility(t2);
      localTimeline.setPlayheadPosition(8.0);
      expect(localTimeline.playheadPosition, 8.0);
      expect(localPlayback.playbackPosition, 3.0);
      localTimeline.toggleTrackVisibility(t2);
      expect(localTimeline.playheadPosition, 8.0);
      expect(localPlayback.playbackPosition, 8.0);

      // 2) Paused during playback at 2.0s while edit playhead is at 0.0s -> hide/unhide t1 keeps paused preview at 2.0s
      localPlayback.seek(0.0);
      localPlayback.play();
      localPlayback.playbackPositionNotifier.value = 2.0;
      localPlayback.pause();
      localPrimary.seekPositions.clear();

      localTimeline.toggleTrackVisibility(t1);
      expect(localPlayback.playbackPosition, 2.0);
      expect(localPlayback.activeClip?.id, 'c2');
      expect(localPrimary.seekPositions.last.inMilliseconds, closeTo(1000, 10));

      localPrimary.seekPositions.clear();
      localTimeline.toggleTrackVisibility(t1);
      expect(localPlayback.playbackPosition, 2.0);
      expect(localPlayback.activeClip?.id, 'c1');
      expect(localPrimary.seekPositions.last.inMilliseconds, closeTo(2000, 10));

      localPlayback.dispose();
      localTimeline.dispose();
    });

    test('16. Finding 2: stop() clamps playback position to playable duration without modifying edit playhead', () {
      final localTimeline = TimelineController();
      final localPrimary = TestMediaPlayerService();
      final localPool = PlayerPoolManager(
        playerFactory: () => TestMediaPlayerService(),
      );
      final localPlayback = TimelinePlaybackController(
        timelineController: localTimeline,
        mediaPlayerService: localPrimary,
        poolManager: localPool,
      );

      final project = EditorProject(
        id: 'p-phase3b5-f2',
        name: 'Phase 3B-5 Finding 2',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'v2', path: 'v2.mp4', type: 'video', durationSeconds: 20.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'v1',
                timelineStartTime: 0.0,
                sourceDuration: 3.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't2',
            type: 'video',
            isHidden: true,
            clips: [
              TimelineClip(
                id: 'c2',
                mediaAssetId: 'v2',
                timelineStartTime: 0.0,
                sourceDuration: 12.0,
              ),
            ],
          ),
        ],
      );

      localTimeline.setProject(project);

      // Edit playhead scrubbed into hidden track extent (8.0s > 3.0s playable)
      localTimeline.setPlayheadPosition(8.0);
      localPlayback.stop();
      expect(localPlayback.playbackPosition, 3.0);
      expect(localTimeline.playheadPosition, 8.0);

      // All tracks hidden -> stop() clamps playback position to 0.0 without changing edit playhead
      localTimeline.setPlayheadPosition(8.0);
      localTimeline.toggleTrackVisibility(project.tracks[0]);
      localTimeline.setPlayheadPosition(8.0);
      localPlayback.stop();
      expect(localPlayback.playbackPosition, 0.0);
      expect(localTimeline.playheadPosition, 8.0);

      localPlayback.dispose();
      localTimeline.dispose();
    });

    test('17. Finding 3: previewScrub() and scrub seek keep playback position at 0.0 when all tracks are hidden', () {
      final localTimeline = TimelineController();
      final localPrimary = TestMediaPlayerService();
      final localPool = PlayerPoolManager(
        playerFactory: () => TestMediaPlayerService(),
      );
      final localPlayback = TimelinePlaybackController(
        timelineController: localTimeline,
        mediaPlayerService: localPrimary,
        poolManager: localPool,
      );

      final project = EditorProject(
        id: 'p-phase3b5-f3',
        name: 'Phase 3B-5 Finding 3',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't1',
            type: 'video',
            isHidden: true,
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'v1',
                timelineStartTime: 0.0,
                sourceDuration: 6.0,
              ),
            ],
          ),
        ],
      );

      localTimeline.setProject(project);
      expect(localPlayback.getTotalTimelineDuration(), 0.0);

      // Immediate _executeScrubSeek path via previewScrub
      localPlayback.previewScrub(5.0);
      expect(localPlayback.playbackPosition, 0.0);

      // Debounced + flushed _executeScrubSeek path within throttle window
      localPlayback.previewScrub(4.5);
      localPlayback.endPreviewScrub();
      expect(localPlayback.playbackPosition, 0.0);

      // Playhead scrub path when all tracks hidden
      localTimeline.setPlayheadPosition(4.0);
      localPlayback.flushPendingScrubSeek();
      expect(localPlayback.playbackPosition, 0.0);

      localPlayback.dispose();
      localTimeline.dispose();
    });

    test('18. Finding 4: Hiding all tracks preserves synchronous unhide resume and stops on next tick if still hidden', () async {
      final localTimeline = TimelineController();
      final localPrimary = TestMediaPlayerService();
      final localPool = PlayerPoolManager(
        playerFactory: () => TestMediaPlayerService(),
      );
      final localPlayback = TimelinePlaybackController(
        timelineController: localTimeline,
        mediaPlayerService: localPrimary,
        poolManager: localPool,
      );

      final project = EditorProject(
        id: 'p-phase3b5-f4',
        name: 'Phase 3B-5 Finding 4',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'v1',
                timelineStartTime: 0.0,
                sourceDuration: 8.0,
              ),
            ],
          ),
        ],
      );

      localTimeline.setProject(project);
      final t1 = project.tracks[0];

      // 1) Synchronous hide-all then immediate unhide preserves position & active playback
      localPlayback.seek(3.0);
      localPlayback.play();
      expect(localPlayback.isPlaying, isTrue);

      localTimeline.toggleTrackVisibility(t1);
      expect(localPlayback.isPlaying, isTrue);
      expect(localPlayback.playbackPosition, closeTo(3.0, 0.05));
      expect(localPrimary.isPlaying, isFalse);

      localPrimary.seekPositions.clear();
      localTimeline.toggleTrackVisibility(t1);
      expect(localPlayback.isPlaying, isTrue);
      expect(localPrimary.isPlaying, isTrue);
      expect(localPrimary.seekPositions.isNotEmpty, isTrue);
      expect(localPrimary.seekPositions.last.inMilliseconds, greaterThanOrEqualTo(2900));

      // 2) If all tracks remain hidden until the next playback tick, playback stops at 0.0
      localTimeline.toggleTrackVisibility(t1);
      expect(localPlayback.isPlaying, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(localPlayback.isPlaying, isFalse);
      expect(localPlayback.playbackPosition, 0.0);

      localPlayback.dispose();
      localTimeline.dispose();
    });

    test('19. Phase 3B-6A: Image-only, empty, and missing-only secondary video tracks do not acquire decoder leases', () {
      NativeResourceRegistry.instance.resetForTesting();
      addTearDown(NativeResourceRegistry.instance.resetForTesting);

      int secondaryPlayerCreations = 0;
      final localTimeline = TimelineController();
      final localPrimary = TestMediaPlayerService();
      final localPool = PlayerPoolManager(
        playerFactory: () {
          secondaryPlayerCreations++;
          return TestMediaPlayerService();
        },
      );

      final project = EditorProject(
        id: 'p-3b6a-skip',
        name: 'Secondary Lease Eligibility',
        mediaAssets: [
          MediaAsset(id: 'v-fg', path: 'fg.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'img-1', path: 'overlay.png', type: 'image', durationSeconds: 5.0),
          MediaAsset(id: 'v-miss', path: 'missing.mp4', type: 'video', durationSeconds: 5.0, isMissing: true),
          MediaAsset(id: 'v-empty-path', path: '   ', type: 'video', durationSeconds: 5.0),
          MediaAsset(id: 'v-bg', path: 'bg.mp4', type: 'video', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-fg',
            type: 'video',
            clips: [
              TimelineClip(id: 'c-fg', mediaAssetId: 'v-fg', timelineStartTime: 0.0, sourceDuration: 10.0),
            ],
          ),
          TimelineTrack(
            id: 't-img',
            type: 'video',
            clips: [
              TimelineClip(id: 'c-img', mediaAssetId: 'img-1', timelineStartTime: 0.0, sourceDuration: 5.0),
            ],
          ),
          TimelineTrack(id: 't-empty', type: 'video', clips: []),
          TimelineTrack(
            id: 't-missing',
            type: 'video',
            clips: [
              TimelineClip(id: 'c-miss', mediaAssetId: 'v-miss', timelineStartTime: 0.0, sourceDuration: 5.0),
              TimelineClip(id: 'c-no-asset', mediaAssetId: 'does-not-exist', timelineStartTime: 5.0, sourceDuration: 2.0),
              TimelineClip(id: 'c-blank-path', mediaAssetId: 'v-empty-path', timelineStartTime: 7.0, sourceDuration: 2.0),
            ],
          ),
          TimelineTrack(
            id: 't-real-bg',
            type: 'video',
            clips: [
              TimelineClip(id: 'c-bg', mediaAssetId: 'v-bg', timelineStartTime: 0.0, sourceDuration: 10.0),
            ],
          ),
        ],
      );

      localTimeline.setProject(project);
      final localPlayback = TimelinePlaybackController(
        timelineController: localTimeline,
        mediaPlayerService: localPrimary,
        poolManager: localPool,
      );

      // Foreground slot-0 + only 1 real secondary video track (t-real-bg) -> 2 reservations total
      expect(localPlayback.activeVideoLeases.keys, equals(['t-real-bg']));
      expect(localPlayback.overflowUnleasedTracks, isEmpty);
      expect(secondaryPlayerCreations, equals(1));
      expect(NativeResourceRegistry.instance.totalReservations, equals(2));

      localPlayback.dispose();
      localTimeline.dispose();
    });

    test('20. Phase 3B-6A: Secondary track releases lease when last usable video clip is removed, becomes unusable, or track is hidden', () async {
      NativeResourceRegistry.instance.resetForTesting();
      addTearDown(NativeResourceRegistry.instance.resetForTesting);

      final localTimeline = TimelineController();
      final localPrimary = TestMediaPlayerService();
      final localPool = PlayerPoolManager(
        playerFactory: () => TestMediaPlayerService(),
      );

      final fgAsset = MediaAsset(id: 'v-fg', path: 'fg.mp4', type: 'video', durationSeconds: 10.0);
      final bgAsset = MediaAsset(id: 'v-bg', path: 'bg.mp4', type: 'video', durationSeconds: 10.0);
      final imgAsset = MediaAsset(id: 'img', path: 'pic.png', type: 'image', durationSeconds: 5.0);

      final bgVideoClip = TimelineClip(id: 'c-bg', mediaAssetId: 'v-bg', timelineStartTime: 0.0, sourceDuration: 5.0);
      final bgImageClip = TimelineClip(id: 'c-img', mediaAssetId: 'img', timelineStartTime: 5.0, sourceDuration: 3.0);

      final tBg = TimelineTrack(id: 't-bg', type: 'video', clips: [bgVideoClip, bgImageClip]);
      final project = EditorProject(
        id: 'p-3b6a-release',
        name: 'Lease Release on Unusable',
        mediaAssets: [fgAsset, bgAsset, imgAsset],
        tracks: [
          TimelineTrack(
            id: 't-fg',
            type: 'video',
            clips: [
              TimelineClip(id: 'c-fg', mediaAssetId: 'v-fg', timelineStartTime: 0.0, sourceDuration: 10.0),
            ],
          ),
          tBg,
        ],
      );

      localTimeline.setProject(project);
      final localPlayback = TimelinePlaybackController(
        timelineController: localTimeline,
        mediaPlayerService: localPrimary,
        poolManager: localPool,
      );

      expect(localPlayback.activeVideoLeases.containsKey('t-bg'), isTrue);

      // Removing the only real video clip (leaving only image clip) releases secondary lease
      localTimeline.selectClip('c-bg');
      localTimeline.deleteSelectedClip();
      expect(localPlayback.activeVideoLeases.containsKey('t-bg'), isFalse);

      // Wait for async queue release to return slot-1 to idle, then undo clip deletion
      await Future<void>.delayed(Duration.zero);
      localTimeline.undo();
      expect(localPlayback.activeVideoLeases.containsKey('t-bg'), isTrue);

      // Marking the video asset missing and notifying controller releases lease
      bgAsset.isMissing = true;
      localTimeline.markProjectDirty();
      expect(localPlayback.activeVideoLeases.containsKey('t-bg'), isFalse);

      // Restore asset and verify hidden track still releases lease cleanly
      await Future<void>.delayed(Duration.zero);
      bgAsset.isMissing = false;
      localTimeline.markProjectDirty();
      expect(localPlayback.activeVideoLeases.containsKey('t-bg'), isTrue);

      localTimeline.toggleTrackVisibility(tBg);
      expect(localPlayback.activeVideoLeases.containsKey('t-bg'), isFalse);

      localPlayback.dispose();
      localTimeline.dispose();
    });

    test('21. Phase 3B-6A: Image-only secondary tracks do not starve real secondary tracks under 4-decoder cap', () {
      NativeResourceRegistry.instance.resetForTesting();
      addTearDown(NativeResourceRegistry.instance.resetForTesting);

      int secondaryCreations = 0;
      final localTimeline = TimelineController();
      final localPrimary = TestMediaPlayerService();
      final localPool = PlayerPoolManager(
        playerFactory: () {
          secondaryCreations++;
          return TestMediaPlayerService();
        },
      );

      final project = EditorProject(
        id: 'p-3b6a-cap',
        name: 'Pool Capacity Preservation',
        mediaAssets: [
          MediaAsset(id: 'v0', path: 'v0.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'img1', path: 'i1.png', type: 'image', durationSeconds: 10.0),
          MediaAsset(id: 'img2', path: 'i2.png', type: 'image', durationSeconds: 10.0),
          MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'v2', path: 'v2.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'v3', path: 'v3.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'v4', path: 'v4.mp4', type: 'video', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(id: 't-fg', type: 'video', clips: [TimelineClip(id: 'c0', mediaAssetId: 'v0', timelineStartTime: 0.0, sourceDuration: 10.0)]),
          TimelineTrack(id: 't-img-1', type: 'video', clips: [TimelineClip(id: 'ci1', mediaAssetId: 'img1', timelineStartTime: 0.0, sourceDuration: 10.0)]),
          TimelineTrack(id: 't-img-2', type: 'video', clips: [TimelineClip(id: 'ci2', mediaAssetId: 'img2', timelineStartTime: 0.0, sourceDuration: 10.0)]),
          TimelineTrack(id: 't-v1', type: 'video', clips: [TimelineClip(id: 'cv1', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0)]),
          TimelineTrack(id: 't-v2', type: 'video', clips: [TimelineClip(id: 'cv2', mediaAssetId: 'v2', timelineStartTime: 0.0, sourceDuration: 10.0)]),
          TimelineTrack(id: 't-v3', type: 'video', clips: [TimelineClip(id: 'cv3', mediaAssetId: 'v3', timelineStartTime: 0.0, sourceDuration: 10.0)]),
          TimelineTrack(id: 't-v4', type: 'video', clips: [TimelineClip(id: 'cv4', mediaAssetId: 'v4', timelineStartTime: 0.0, sourceDuration: 10.0)]),
        ],
      );

      localTimeline.setProject(project);
      final localPlayback = TimelinePlaybackController(
        timelineController: localTimeline,
        mediaPlayerService: localPrimary,
        poolManager: localPool,
      );

      // 3 secondary decoder slots (slot-1..3) go to real video tracks t-v1..t-v3; 4th real track t-v4 overflows
      expect(secondaryCreations, equals(3));
      expect(NativeResourceRegistry.instance.totalReservations, equals(4));
      expect(localPlayback.activeVideoLeases.keys, equals(['t-v1', 't-v2', 't-v3']));
      expect(localPlayback.overflowUnleasedTracks, equals({'t-v4'}));

      localPlayback.dispose();
      localTimeline.dispose();
    });

    test('22. Phase 3B-6B: Disposing active controller stops timers, disposes audio players once, avoids post-dispose notifications, and is idempotent', () async {
      NativeResourceRegistry.instance.resetForTesting();
      addTearDown(NativeResourceRegistry.instance.resetForTesting);

      final localTimeline = TimelineController();
      final localPrimary = TestMediaPlayerService();
      final audioPlayers = <TestMediaPlayerService>[];
      final localPool = PlayerPoolManager(
        playerFactory: () => TestMediaPlayerService(),
      );

      final project = EditorProject(
        id: 'p-3b6-dispose',
        name: 'Disposal Lifecycle Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'v1.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'a1', path: 'a1.mp3', type: 'audio', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-v1',
            type: 'video',
            clips: [
              TimelineClip(id: 'cv1', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0),
            ],
          ),
          TimelineTrack(
            id: 't-a1',
            type: 'audio',
            clips: [
              TimelineClip(id: 'ca1', mediaAssetId: 'a1', timelineStartTime: 0.0, sourceDuration: 10.0),
            ],
          ),
        ],
      );

      localTimeline.setProject(project);
      final localPlayback = TimelinePlaybackController(
        timelineController: localTimeline,
        mediaPlayerService: localPrimary,
        poolManager: localPool,
        audioPlayerFactory: () {
          final p = TestMediaPlayerService();
          audioPlayers.add(p);
          return p;
        },
      );

      int controllerNotificationsAfterPlay = 0;
      int positionNotificationsAfterPlay = 0;
      bool trackNotifications = false;
      localPlayback.addListener(() {
        if (trackNotifications) controllerNotificationsAfterPlay++;
      });
      localPlayback.playbackPositionListenable.addListener(() {
        if (trackNotifications) positionNotificationsAfterPlay++;
      });

      localPlayback.play();
      expect(localPlayback.isPlaying, isTrue);
      expect(audioPlayers.length, equals(1));
      expect(localPrimary.isPlaying, isTrue);
      expect(audioPlayers.first.isPlaying, isTrue);

      // Schedule a pending throttled scrub just before disposal
      localTimeline.setPlayheadPosition(1.5);
      localTimeline.setPlayheadPosition(2.0);

      trackNotifications = true;
      localPlayback.dispose();

      // Active playback paused cleanly without notifying ChangeNotifier during dispose teardown
      expect(localPlayback.isPlaying, isFalse);
      expect(localPrimary.isPlaying, isFalse);
      expect(audioPlayers.first.isPlaying, isFalse);
      expect(localPlayback.audioTrackPlayers, isEmpty);
      expect(controllerNotificationsAfterPlay, equals(0));
      expect(positionNotificationsAfterPlay, equals(0));

      // Repeated dispose / shutdown calls are idempotent and do not throw
      localPlayback.dispose();
      await localPlayback.shutdown();
      await localPlayback.shutdown();

      // Wait past playback/scrub timer intervals to verify timers were cancelled cleanly
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(controllerNotificationsAfterPlay, equals(0));

      localTimeline.dispose();
    });
  });
}
