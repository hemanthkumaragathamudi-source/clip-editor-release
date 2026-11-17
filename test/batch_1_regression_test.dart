import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/command_history.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_clip_widget.dart';
import 'package:clip_editor/services/media_player_service.dart';

class MockMediaPlayerService implements MediaPlayerService {
  final List<String> openedPaths = [];
  final List<Duration> seekPositions = [];
  int playCallCount = 0;
  int pauseCallCount = 0;
  bool isPlaying = false;
  double currentVolume = 1.0;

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

  @override
  double get volume => currentVolume;

  @override
  void setVolume(double volume) {
    currentVolume = volume.clamp(0.0, 1.0);
  }

  Duration currentPosition = Duration.zero;
  @override
  Duration get position => seekPositions.isNotEmpty ? seekPositions.last : currentPosition;

  double currentRate = 1.0;
  @override
  double get playbackRate => currentRate;

  @override
  void setPlaybackRate(double rate) {
    currentRate = rate;
  }

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration> get durationStream => const Stream.empty();

  @override
  Stream<bool> get isPlayingStream => const Stream.empty();
}

void main() {
  group('Batch 1 Task 1: Playback-Speed Timeline Mathematics', () {
    test('1.1 Timeline duration calculation at 1.0x, 0.5x, 2.0x and edge cases', () {
      final clip1x = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        timelineStartTime: 0.0,
        sourceStartTime: 0.0,
        sourceDuration: 10.0,
        playbackSpeed: 1.0,
      );
      expect(clip1x.timelineDuration, 10.0);
      expect(clip1x.timelineEndTime, 10.0);

      final clipHalfX = clip1x.copyWith(playbackSpeed: 0.5);
      expect(clipHalfX.timelineDuration, 20.0); // 10.0 / 0.5 = 20.0
      expect(clipHalfX.timelineEndTime, 20.0);

      final clip2x = clip1x.copyWith(playbackSpeed: 2.0);
      expect(clip2x.timelineDuration, 5.0); // 10.0 / 2.0 = 5.0
      expect(clip2x.timelineEndTime, 5.0);

      // Safe fallback when playbackSpeed <= 0
      final clipZero = clip1x.copyWith(playbackSpeed: 0.0);
      expect(clipZero.timelineDuration, 10.0);

      final clipNeg = clip1x.copyWith(playbackSpeed: -1.0);
      expect(clipNeg.timelineDuration, 10.0);
    });

    test('1.2 Timeline-to-source and source-to-timeline mapping with playbackSpeed', () {
      final controller = TimelineController();
      final player = MockMediaPlayerService();
      final playback = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: player,
      );

      // Clip at 2.0x speed, timelineStart: 2.0, sourceStart: 1.0, sourceDuration: 6.0 (timelineDuration: 3.0)
      final clip2x = TimelineClip(
        id: 'c2x',
        mediaAssetId: 'm1',
        timelineStartTime: 2.0,
        sourceStartTime: 1.0,
        sourceDuration: 6.0,
        playbackSpeed: 2.0,
      );

      // Map timeline to source: 2.0s timeline -> sourceStart (1.0s)
      expect(playback.mapTimelineToSourceTime(clip2x, 2.0), 1.0);
      // Timeline offset 1.0s (timeline 3.0s) -> source offset 2.0s -> source 3.0s
      expect(playback.mapTimelineToSourceTime(clip2x, 3.0), 3.0);
      // Timeline offset 3.0s (timeline 5.0s) -> source offset 6.0s -> source 7.0s
      expect(playback.mapTimelineToSourceTime(clip2x, 5.0), 7.0);

      // Map source to timeline:
      expect(playback.mapSourceToTimelineTime(clip2x, 1.0), 2.0);
      expect(playback.mapSourceToTimelineTime(clip2x, 3.0), 3.0);
      expect(playback.mapSourceToTimelineTime(clip2x, 7.0), 5.0);

      // Clip at 0.5x speed, timelineStart: 4.0, sourceStart: 2.0, sourceDuration: 4.0 (timelineDuration: 8.0)
      final clipHalfX = TimelineClip(
        id: 'c05x',
        mediaAssetId: 'm1',
        timelineStartTime: 4.0,
        sourceStartTime: 2.0,
        sourceDuration: 4.0,
        playbackSpeed: 0.5,
      );

      // Map timeline to source: timeline 4.0s -> source 2.0s
      expect(playback.mapTimelineToSourceTime(clipHalfX, 4.0), 2.0);
      // Timeline offset 2.0s (timeline 6.0s) -> source offset 1.0s -> source 3.0s
      expect(playback.mapTimelineToSourceTime(clipHalfX, 6.0), 3.0);
      // Timeline offset 8.0s (timeline 12.0s) -> source offset 4.0s -> source 6.0s
      expect(playback.mapTimelineToSourceTime(clipHalfX, 12.0), 6.0);

      // Map source to timeline:
      expect(playback.mapSourceToTimelineTime(clipHalfX, 2.0), 4.0);
      expect(playback.mapSourceToTimelineTime(clipHalfX, 3.0), 6.0);
      expect(playback.mapSourceToTimelineTime(clipHalfX, 6.0), 12.0);

      playback.dispose();
      controller.dispose();
    });

    test('1.3 Adjacent clips, gaps, and total duration accounting for speed', () {
      final controller = TimelineController();
      final player = MockMediaPlayerService();
      final playback = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: player,
      );

      // Clip 1: start 0.0, sourceDuration 4.0, speed 2.0 -> timelineDuration 2.0 (span: 0.0 to 2.0)
      // Gap: 2.0 to 3.0
      // Clip 2: start 3.0, sourceDuration 4.0, speed 0.5 -> timelineDuration 8.0 (span: 3.0 to 11.0)
      final project = EditorProject(
        id: 'p1',
        name: 'Speed Project',
        mediaAssets: [
          MediaAsset(id: 'm1', path: 'video.mp4', type: 'video', durationSeconds: 20.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'm1',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 4.0,
                playbackSpeed: 2.0,
              ),
              TimelineClip(
                id: 'c2',
                mediaAssetId: 'm1',
                timelineStartTime: 3.0,
                sourceStartTime: 0.0,
                sourceDuration: 4.0,
                playbackSpeed: 0.5,
              ),
            ],
          ),
        ],
      );

      controller.setProject(project);

      // Total timeline duration should be 11.0 seconds
      expect(playback.getTotalTimelineDuration(), 11.0);

      // Active clip detection
      expect(playback.getActiveClipAt(1.0, trackType: 'video')?.id, 'c1');
      expect(playback.getActiveClipAt(2.0, trackType: 'video'), isNull); // Edge/gap
      expect(playback.getActiveClipAt(2.5, trackType: 'video'), isNull); // In gap
      expect(playback.getActiveClipAt(3.0, trackType: 'video')?.id, 'c2');
      expect(playback.getActiveClipAt(7.0, trackType: 'video')?.id, 'c2');
      expect(playback.getActiveClipAt(11.5, trackType: 'video'), isNull); // After end

      playback.dispose();
      controller.dispose();
    });

    test('1.4 Fade factor calculation respects clip timelineDuration', () {
      final controller = TimelineController();
      final player = MockMediaPlayerService();
      final playback = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: player,
      );

      // Clip: timelineStart 0.0, sourceDuration 10.0, speed 2.0 -> timelineDuration 5.0
      // fadeIn 1.0s, fadeOut 1.0s (in timeline time)
      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        timelineStartTime: 0.0,
        sourceStartTime: 0.0,
        sourceDuration: 10.0,
        playbackSpeed: 2.0,
        fadeInSeconds: 1.0,
        fadeOutSeconds: 1.0,
      );

      // At start (0.0s), fade is 0.0
      expect(playback.calculateFadeFactor(clip, 0.0), 0.0);
      // At 0.5s, fade is 0.5
      expect(playback.calculateFadeFactor(clip, 0.5), 0.5);
      // At 2.5s (middle), fade is 1.0
      expect(playback.calculateFadeFactor(clip, 2.5), 1.0);
      // At 4.5s (0.5s from timelineEnd 5.0), fade is 0.5
      expect(playback.calculateFadeFactor(clip, 4.5), 0.5);
      // At 5.0s (end of timelineDuration), fade is 0.0
      expect(playback.calculateFadeFactor(clip, 5.0), 0.0);

      playback.dispose();
      controller.dispose();
    });

    test('1.5 Overlap detection and fitTimeline use timelineDuration', () {
      final controller = TimelineController();
      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        timelineStartTime: 2.0,
        sourceStartTime: 0.0,
        sourceDuration: 10.0,
        playbackSpeed: 2.0, // timelineDuration: 5.0, span: [2.0, 7.0]
      );
      final track = TimelineTrack(id: 't1', type: 'video', clips: [clip]);
      controller.setProject(EditorProject(
        id: 'p1',
        name: 'Test',
        mediaAssets: [],
        tracks: [track],
      ));

      // Overlap test: candidate starting at 6.0 with duration 2.0 -> overlaps [2.0, 7.0]
      final candidate = TimelineClip(
        id: 'cand',
        mediaAssetId: 'm1',
        timelineStartTime: 6.0,
        sourceStartTime: 0.0,
        sourceDuration: 2.0,
      );
      expect(controller.hasOverlapOnTrack(track, candidate), isTrue);

      // Candidate starting at 7.0 with duration 2.0 -> adjacent, no overlap
      final candidateNonOverlap = candidate.copyWith(timelineStartTime: 7.0);
      expect(controller.hasOverlapOnTrack(track, candidateNonOverlap), isFalse);

      controller.fitTimeline(1000.0);
      // Total duration is 7.0s, so zoomLevel should be fitted
      expect(controller.zoomLevel, greaterThan(0));

      controller.dispose();
    });
  });

  group('Batch 1 Task 2: Split Timing and Safe Undo/Redo', () {
    test('2.1 Split timing at 1.0x speed', () {
      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        timelineStartTime: 0.0,
        sourceStartTime: 1.0,
        sourceDuration: 10.0,
        playbackSpeed: 1.0,
      );
      final track = TimelineTrack(id: 't1', type: 'video', clips: [clip]);
      final cmd = SplitClipCommand(
        track: track,
        originalClip: clip,
        splitTimeInTimeline: 4.0,
      );

      cmd.execute();
      expect(track.clips.length, 2);

      final left = track.clips[0];
      final right = track.clips[1];

      expect(left.sourceStartTime, 1.0);
      expect(left.sourceDuration, 4.0);
      expect(left.timelineStartTime, 0.0);
      expect(left.timelineDuration, 4.0);
      expect(left.playbackSpeed, 1.0);

      expect(right.sourceStartTime, 5.0); // 1.0 + 4.0
      expect(right.sourceDuration, 6.0); // 10.0 - 4.0
      expect(right.timelineStartTime, 4.0);
      expect(right.timelineDuration, 6.0);
      expect(right.playbackSpeed, 1.0);
    });

    test('2.2 Split timing at 2.0x speed (faster playback)', () {
      // 10.0s source at 2.0x speed = 5.0s timeline duration
      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        timelineStartTime: 2.0,
        sourceStartTime: 2.0,
        sourceDuration: 10.0,
        playbackSpeed: 2.0,
      );
      final track = TimelineTrack(id: 't1', type: 'video', clips: [clip]);

      // Split 2.0s into the clip on the timeline (timeline time 4.0s)
      final cmd = SplitClipCommand(
        track: track,
        originalClip: clip,
        splitTimeInTimeline: 4.0,
      );

      cmd.execute();
      expect(track.clips.length, 2);

      final left = track.clips[0];
      final right = track.clips[1];

      // Timeline offset is 2.0s. At 2.0x, sourceOffset = 2.0 * 2.0 = 4.0s
      expect(left.sourceStartTime, 2.0);
      expect(left.sourceDuration, 4.0);
      expect(left.timelineStartTime, 2.0);
      expect(left.timelineDuration, 2.0); // 4.0 / 2.0 = 2.0s
      expect(left.playbackSpeed, 2.0);

      expect(right.sourceStartTime, 6.0); // 2.0 + 4.0
      expect(right.sourceDuration, 6.0); // 10.0 - 4.0
      expect(right.timelineStartTime, 4.0);
      expect(right.timelineDuration, 3.0); // 6.0 / 2.0 = 3.0s
      expect(right.playbackSpeed, 2.0);
    });

    test('2.3 Split timing at 0.5x speed (slow motion)', () {
      // 4.0s source at 0.5x speed = 8.0s timeline duration
      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        timelineStartTime: 0.0,
        sourceStartTime: 1.0,
        sourceDuration: 4.0,
        playbackSpeed: 0.5,
      );
      final track = TimelineTrack(id: 't1', type: 'video', clips: [clip]);

      // Split at timeline 4.0s (midpoint of 8.0s timeline span)
      final cmd = SplitClipCommand(
        track: track,
        originalClip: clip,
        splitTimeInTimeline: 4.0,
      );

      cmd.execute();
      expect(track.clips.length, 2);

      final left = track.clips[0];
      final right = track.clips[1];

      // Timeline offset = 4.0s. At 0.5x, sourceOffset = 4.0 * 0.5 = 2.0s
      expect(left.sourceStartTime, 1.0);
      expect(left.sourceDuration, 2.0);
      expect(left.timelineStartTime, 0.0);
      expect(left.timelineDuration, 4.0); // 2.0 / 0.5 = 4.0s
      expect(left.playbackSpeed, 0.5);

      expect(right.sourceStartTime, 3.0); // 1.0 + 2.0
      expect(right.sourceDuration, 2.0); // 4.0 - 2.0
      expect(right.timelineStartTime, 4.0);
      expect(right.timelineDuration, 4.0); // 2.0 / 0.5 = 4.0s
      expect(right.playbackSpeed, 0.5);
    });

    test('2.4 Split rejection at invalid boundaries', () {
      final controller = TimelineController();
      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'm1',
        timelineStartTime: 2.0,
        sourceStartTime: 0.0,
        sourceDuration: 10.0,
        playbackSpeed: 2.0, // timeline span: [2.0, 7.0]
      );
      final track = TimelineTrack(id: 't1', type: 'video', clips: [clip]);
      controller.setProject(EditorProject(
        id: 'p1',
        name: 'Test',
        mediaAssets: [],
        tracks: [track],
      ));
      controller.selectClip('c1');

      // Before clip start
      controller.setPlayheadPosition(1.5);
      controller.splitSelectedClipAtPlayhead();
      expect(track.clips.length, 1);

      // Past clip end
      controller.setPlayheadPosition(7.5);
      controller.splitSelectedClipAtPlayhead();
      expect(track.clips.length, 1);

      // Too close to start boundary (within 0.05 / speed = 0.025s)
      controller.setPlayheadPosition(2.01);
      controller.splitSelectedClipAtPlayhead();
      expect(track.clips.length, 1);

      // Too close to end boundary
      controller.setPlayheadPosition(6.99);
      controller.splitSelectedClipAtPlayhead();
      expect(track.clips.length, 1);

      controller.dispose();
    });

    test('2.5 Split undo/redo restores original clip state exactly', () {
      final history = CommandHistory();
      final clip = TimelineClip(
        id: 'orig-1',
        mediaAssetId: 'm1',
        timelineStartTime: 1.0,
        sourceStartTime: 0.5,
        sourceDuration: 8.0,
        playbackSpeed: 1.5,
        volume: 0.8,
        opacity: 0.9,
      );
      final track = TimelineTrack(id: 't1', type: 'video', clips: [clip]);
      final cmd = SplitClipCommand(
        track: track,
        originalClip: clip,
        splitTimeInTimeline: 3.0,
      );

      history.execute(cmd);
      expect(track.clips.length, 2);
      expect(track.clips[0].sourceDuration, lessThan(8.0));
      expect(track.clips[1].id, isNot('orig-1'));

      history.undo();
      expect(track.clips.length, 1);
      final restored = track.clips[0];
      expect(restored.id, 'orig-1');
      expect(restored.timelineStartTime, 1.0);
      expect(restored.sourceStartTime, 0.5);
      expect(restored.sourceDuration, 8.0);
      expect(restored.playbackSpeed, 1.5);
      expect(restored.volume, 0.8);
      expect(restored.opacity, 0.9);

      history.redo();
      expect(track.clips.length, 2);
      expect(track.clips[0].playbackSpeed, 1.5);
      expect(track.clips[1].playbackSpeed, 1.5);
    });

    test('2.6 ID-based undo safety when clips are reordered or moved', () {
      final history = CommandHistory();
      final clipA = TimelineClip(
        id: 'clip-a',
        mediaAssetId: 'm1',
        timelineStartTime: 0.0,
        sourceStartTime: 0.0,
        sourceDuration: 2.0,
      );
      final clipB = TimelineClip(
        id: 'clip-b',
        mediaAssetId: 'm1',
        timelineStartTime: 3.0,
        sourceStartTime: 0.0,
        sourceDuration: 10.0,
      );
      final clipC = TimelineClip(
        id: 'clip-c',
        mediaAssetId: 'm1',
        timelineStartTime: 15.0,
        sourceStartTime: 0.0,
        sourceDuration: 2.0,
      );

      // Track starts with [A, B, C]
      final track = TimelineTrack(
        id: 't1',
        type: 'video',
        clips: [clipA, clipB, clipC],
      );

      // Split clip B at timeline 6.0
      final splitCmd = SplitClipCommand(
        track: track,
        originalClip: clipB,
        splitTimeInTimeline: 6.0,
      );
      history.execute(splitCmd);

      // Track now has [clipA, clipB_split_L, clipB_split_R, clipC]
      expect(track.clips.length, 4);

      // Simulate reordering: Move right split clip to end of track
      final rightClip = track.clips[2];
      track.clips.removeAt(2);
      track.clips.add(rightClip);

      // Track is now [clipA, clipB_split_L, clipC, clipB_split_R]
      expect(track.clips[0].id, 'clip-a');
      expect(track.clips[2].id, 'clip-c');

      // Now undo the split command!
      // Must NOT blindly delete track.clips[1] and track.clips[2] by index,
      // which would destroy clip-c!
      history.undo();

      // Track should now safely have [clip-a, clip-b, clip-c]
      expect(track.clips.length, 3);
      expect(track.clips.map((c) => c.id).toList(), ['clip-a', 'clip-b', 'clip-c']);
      expect(track.clips[0].id, 'clip-a');
      expect(track.clips[1].id, 'clip-b');
      expect(track.clips[2].id, 'clip-c');
    });

    test('2.7 Split undo when split clip moved to another track', () {
      final history = CommandHistory();
      final clip = TimelineClip(
        id: 'clip-to-split',
        mediaAssetId: 'm1',
        timelineStartTime: 0.0,
        sourceDuration: 8.0,
      );
      final track1 = TimelineTrack(id: 't1', type: 'video', clips: [clip]);
      final track2 = TimelineTrack(id: 't2', type: 'video', clips: []);

      final splitCmd = SplitClipCommand(
        track: track1,
        originalClip: clip,
        splitTimeInTimeline: 4.0,
      );
      history.execute(splitCmd);
      expect(track1.clips.length, 2);

      // User moves right clip to track 2
      final rightClip = track1.clips[1];
      track1.clips.removeAt(1);
      track2.clips.add(rightClip);

      // Undo split
      history.undo();

      // Track 1 restores original clip safely
      expect(track1.clips.length, 1);
      expect(track1.clips[0].id, 'clip-to-split');
      expect(track1.clips[0].sourceDuration, 8.0);
    });
  });

  group('Batch 1 Task 3: Trim-Handle Auto-Selection and Locking', () {
    testWidgets('3.1 Trim handle drag on unselected clip automatically selects it and trims', (
      WidgetTester tester,
    ) async {
      final controller = TimelineController();
      final clip1 = TimelineClip(
        id: 'clip-1',
        mediaAssetId: 'm1',
        timelineStartTime: 0.0,
        sourceStartTime: 0.0,
        sourceDuration: 2.0,
      );
      final clip2 = TimelineClip(
        id: 'clip-2',
        mediaAssetId: 'm1',
        timelineStartTime: 3.0,
        sourceStartTime: 0.0,
        sourceDuration: 4.0,
      );
      final track = TimelineTrack(id: 't-vid', type: 'video', clips: [clip1, clip2]);
      controller.setProject(EditorProject(
        id: 'p1',
        name: 'Test Project',
        mediaAssets: [],
        tracks: [track],
      ));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: InteractiveTimeline(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();

      // Initially no clip is selected
      expect(controller.selectedClipId, isNull);

      // Find clip2 widget (unselected)
      final clipWidgets = find.byType(TimelineClipWidget);
      expect(clipWidgets, findsNWidgets(2));
      final clip2Finder = clipWidgets.at(1);

      // Directly grab the left trim handle of unselected clip 2
      final leftHandleOffset = tester.getTopLeft(clip2Finder) + const Offset(5.0, 10.0);
      final TestGesture gesture = await tester.startGesture(leftHandleOffset);
      await tester.pump(const Duration(milliseconds: 100)); // Win gesture arena

      // Drag rightwards
      await gesture.moveBy(const Offset(25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();

      // Clip 2 should now be selected!
      expect(controller.selectedClipId, 'clip-2');

      // Clip 2 should have been trimmed from the left:
      // timelineStartTime and sourceStartTime increased, sourceDuration decreased
      final updatedClip2 = controller.project!.tracks[0].clips.firstWhere((c) => c.id == 'clip-2');
      expect(updatedClip2.timelineStartTime, greaterThan(3.0));
      expect(updatedClip2.sourceStartTime, greaterThan(0.0));
      expect(updatedClip2.sourceDuration, lessThan(4.0));

      controller.dispose();
    });

    testWidgets('3.2 Locked track rejects trim drag even on handle', (
      WidgetTester tester,
    ) async {
      final controller = TimelineController();
      final clip = TimelineClip(
        id: 'c-locked',
        mediaAssetId: 'm1',
        timelineStartTime: 2.0,
        sourceStartTime: 0.0,
        sourceDuration: 6.0,
      );
      // Track is LOCKED
      final track = TimelineTrack(
        id: 't-locked',
        type: 'video',
        isLocked: true,
        clips: [clip],
      );
      controller.setProject(EditorProject(
        id: 'p1',
        name: 'Locked Track Test',
        mediaAssets: [],
        tracks: [track],
      ));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: InteractiveTimeline(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();

      final clipFinder = find.byType(TimelineClipWidget);
      final leftHandleOffset = tester.getTopLeft(clipFinder) + const Offset(5.0, 10.0);

      final TestGesture gesture = await tester.startGesture(leftHandleOffset);
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(50.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();

      // Clip should remain untouched because track is locked
      final clipAfter = controller.project!.tracks[0].clips[0];
      expect(clipAfter.timelineStartTime, 2.0);
      expect(clipAfter.sourceStartTime, 0.0);
      expect(clipAfter.sourceDuration, 6.0);

      controller.dispose();
    });

    testWidgets('3.3 Right trim handle on unselected clip auto-selects and trims correctly with speed', (
      WidgetTester tester,
    ) async {
      final controller = TimelineController();
      // Clip with 2.0x playback speed
      final clip = TimelineClip(
        id: 'c-speed',
        mediaAssetId: 'm1',
        timelineStartTime: 0.0,
        sourceStartTime: 0.0,
        sourceDuration: 8.0,
        playbackSpeed: 2.0, // timelineDuration: 4.0
      );
      final track = TimelineTrack(id: 't-vid', type: 'video', clips: [clip]);
      controller.setProject(EditorProject(
        id: 'p1',
        name: 'Speed Trim',
        mediaAssets: [],
        tracks: [track],
      ));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: InteractiveTimeline(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();

      expect(controller.selectedClipId, isNull);

      final clipFinder = find.byType(TimelineClipWidget);
      final rightHandleOffset = tester.getTopRight(clipFinder) + const Offset(-5.0, 10.0);

      final TestGesture gesture = await tester.startGesture(rightHandleOffset);
      await tester.pump(const Duration(milliseconds: 100));
      // Drag leftwards to shorten clip
      await gesture.moveBy(const Offset(-25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(-25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(-25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(-25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();

      // Clip is now auto-selected
      expect(controller.selectedClipId, 'c-speed');

      // Right trim shortened sourceDuration
      final clipAfter = controller.project!.tracks[0].clips[0];
      expect(clipAfter.sourceDuration, lessThan(8.0));
      expect(clipAfter.timelineStartTime, 0.0); // start did not move

      controller.dispose();
    });
  });
}
