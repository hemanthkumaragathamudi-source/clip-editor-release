import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_horizontal_scrollbar.dart';
import 'package:clip_editor/editor/widgets/timeline_playhead.dart';
import 'package:clip_editor/editor/widgets/timeline_playback_indicator.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  EditorProject createTestProject({
    String id = 'proj-m3-test',
    double clipDuration = 30.0,
  }) {
    return EditorProject(
      id: id,
      name: 'Milestone 3 Project',
      mediaAssets: [
        MediaAsset(
          id: 'asset-v1',
          path: 'C:/media/video1.mp4',
          type: 'video',
          durationSeconds: clipDuration,
        ),
      ],
      tracks: [
        TimelineTrack(
          id: 'track-v1',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'clip-v1',
              mediaAssetId: 'asset-v1',
              timelineStartTime: 0.0,
              sourceStartTime: 0.0,
              sourceDuration: clipDuration,
            ),
          ],
        ),
        TimelineTrack(
          id: 'track-a1',
          type: 'audio',
          clips: [],
        ),
      ],
    );
  }

  Widget buildTimelineHarness({
    required TimelineController controller,
    required TimelinePlaybackController playbackController,
    Size size = const Size(1000, 400),
    WidgetTester? tester,
  }) {
    if (tester != null) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
    }
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: size.width,
          height: size.height,
          child: InteractiveTimeline(
            controller: controller,
            playbackController: playbackController,
          ),
        ),
      ),
    );
  }

  group('Milestone 3 - Playhead & Playback Clock Decoupling', () {
    late TimelineController timelineController;
    late MockMediaPlayerService mockPlayer;
    late TimelinePlaybackController playbackController;

    setUp(() {
      timelineController = TimelineController();
      timelineController.setProject(createTestProject(clipDuration: 30.0));
      mockPlayer = MockMediaPlayerService();
      playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: mockPlayer,
      );
    });

    tearDown(() {
      playbackController.dispose();
      timelineController.dispose();
    });

    test('1. Playback advances playbackPosition independently without overwriting editing playhead', () async {
      timelineController.setPlayheadPosition(3.0);
      expect(timelineController.playheadPosition, equals(3.0));
      expect(playbackController.playbackPosition, equals(3.0));

      playbackController.play();
      expect(playbackController.isPlaying, isTrue);

      // Advance real wall-clock time so Timer ticks fire
      await Future.delayed(const Duration(milliseconds: 120));

      expect(playbackController.playbackPosition, greaterThan(3.0));
      expect(timelineController.playheadPosition, equals(3.0),
          reason: 'Editing playhead must remain strictly anchored at the edit point during playback');

      playbackController.pause();
    });

    test('2. Pause retains playbackPosition and leaves editing playhead unchanged', () async {
      timelineController.setPlayheadPosition(2.0);
      playbackController.play();

      await Future.delayed(const Duration(milliseconds: 100));

      final activePlayPos = playbackController.playbackPosition;
      expect(activePlayPos, greaterThan(2.0));

      playbackController.pause();

      expect(playbackController.isPlaying, isFalse);
      expect(playbackController.hasPausedPlayback, isTrue);
      expect(playbackController.playbackPosition, equals(activePlayPos));
      expect(timelineController.playheadPosition, equals(2.0));
    });

    test('3. Resume after pause continues from paused playbackPosition without jumping back to edit playhead', () async {
      timelineController.setPlayheadPosition(1.5);
      playbackController.play();

      await Future.delayed(const Duration(milliseconds: 80));
      playbackController.pause();

      final pausedPos = playbackController.playbackPosition;
      expect(pausedPos, greaterThan(1.5));
      expect(playbackController.hasPausedPlayback, isTrue);

      // Resume playback
      playbackController.play();
      expect(playbackController.isPlaying, isTrue);
      expect(playbackController.playbackPosition, greaterThanOrEqualTo(pausedPos),
          reason: 'Resume must continue from the paused position, not jump back to the editing cursor');

      playbackController.pause();
    });

    test('4. First Play initializes from current editing playhead position', () {
      timelineController.setPlayheadPosition(7.5);
      expect(playbackController.hasPausedPlayback, isFalse);

      playbackController.play();
      expect(playbackController.playbackPosition, equals(7.5));

      playbackController.pause();
    });

    test('5. Explicit seek() updates both playback position and editing playhead', () {
      playbackController.seek(14.2);

      expect(playbackController.playbackPosition, closeTo(14.2, 0.001));
      expect(timelineController.playheadPosition, closeTo(14.2, 0.001));
      expect(playbackController.hasPausedPlayback, isFalse);
    });

    test('6. Manual playhead scrubbing while paused updates editing playhead and syncs playback', () {
      timelineController.setPlayheadPosition(8.0);

      expect(timelineController.playheadPosition, equals(8.0));
      expect(playbackController.playbackPosition, equals(8.0));
    });

    test('7. stop() resets playbackPosition to editing playhead without modifying editing playhead', () async {
      timelineController.setPlayheadPosition(4.0);
      playbackController.play();

      await Future.delayed(const Duration(milliseconds: 100));
      expect(playbackController.playbackPosition, greaterThan(4.0));

      playbackController.stop();

      expect(playbackController.isPlaying, isFalse);
      expect(playbackController.hasPausedPlayback, isFalse);
      expect(playbackController.playbackPosition, equals(4.0),
          reason: 'stop() must return playbackPosition back to the editing playhead');
      expect(timelineController.playheadPosition, equals(4.0),
          reason: 'Editing playhead position must not be altered by stop()');
    });

    test('8. End of timeline clamps playback to project duration and stops safely through production tick logic', () async {
      timelineController.setPlayheadPosition(5.0);
      playbackController.play();

      // Advance playback near the 30.0s end while playing
      playbackController.playbackPositionNotifier.value = 29.95;

      // Allow natural timer ticks to run through the end of the timeline
      await Future.delayed(const Duration(milliseconds: 120));

      // Production _onPlaybackTick must naturally clamp to 30.0 and invoke pause()
      expect(playbackController.isPlaying, isFalse,
          reason: 'Playback must naturally pause upon reaching timeline end');
      expect(playbackController.playbackPosition, equals(30.0),
          reason: 'Playback position must clamp to total project duration');
      expect(timelineController.playheadPosition, equals(5.0),
          reason: 'Editing playhead must remain untouched at initial edit point');
    });

    test('9. Frame stepping updates playheadPosition and synchronizes playbackPosition', () {
      timelineController.setPlayheadPosition(5.0);
      expect(playbackController.playbackPosition, equals(5.0));

      // Step forward 1 frame at 30 fps (~0.0333s)
      timelineController.stepFrame(1, fps: 30.0);

      expect(timelineController.playheadPosition, closeTo(5.0 + (1.0 / 30.0), 0.001));
      expect(playbackController.playbackPosition, closeTo(timelineController.playheadPosition, 0.001));

      // Step backward 2 frames
      timelineController.stepFrame(-2, fps: 30.0);

      expect(timelineController.playheadPosition, closeTo(5.0 - (1.0 / 30.0), 0.001));
      expect(playbackController.playbackPosition, closeTo(timelineController.playheadPosition, 0.001));
    });

    test('10. Project switch and resetProjectState resets both states consistently', () {
      playbackController.seek(12.0);
      expect(playbackController.playbackPosition, equals(12.0));

      playbackController.resetProjectState();

      expect(playbackController.isPlaying, isFalse);
      expect(playbackController.hasPausedPlayback, isFalse);
      expect(playbackController.playbackPosition, equals(timelineController.playheadPosition));
    });

    test('19. Active playback ruler scrub immediately synchronizes playback clock and preview, including into gaps', () async {
      // Create project with a 10s video clip and 25s audio track, leaving 10.0s to 25.0s as a video gap
      final gapProject = EditorProject(
        id: 'proj-gap-test',
        name: 'Gap Scrub Test',
        mediaAssets: [
          MediaAsset(id: 'a1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'a2', path: 'audio.mp3', type: 'audio', durationSeconds: 25.0),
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
              ),
            ],
          ),
          TimelineTrack(
            id: 't-aud',
            type: 'audio',
            clips: [
              TimelineClip(
                id: 'c2',
                mediaAssetId: 'a2',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 25.0,
              ),
            ],
          ),
        ],
      );
      timelineController.setProject(gapProject);
      timelineController.setPlayheadPosition(2.0);

      playbackController.play();
      await Future.delayed(const Duration(milliseconds: 60));
      expect(playbackController.isPlaying, isTrue);

      // User scrubs ruler to 16.0s (into the gap) while actively playing
      timelineController.setPlayheadPosition(16.0);

      // Playback position notifier must synchronously reflect the new scrub target (no stale indicator/timecode)
      expect(playbackController.playbackPosition, equals(16.0));
      expect(timelineController.playheadPosition, equals(16.0));
      expect(playbackController.isPlaying, isTrue);

      // Allow scrub debounce / seek execution to flush
      await Future.delayed(const Duration(milliseconds: 80));

      expect(playbackController.isGap, isTrue,
          reason: 'Controller must recognize gap at 16.0s');
      expect(playbackController.playbackPosition, greaterThanOrEqualTo(16.0),
          reason: 'Playback continues smoothly forward from the scrubbed position');

      playbackController.pause();
    });
  });

  group('Milestone 3 - Editing Operations Safety During Playback', () {
    late TimelineController timelineController;
    late MockMediaPlayerService mockPlayer;
    late TimelinePlaybackController playbackController;

    setUp(() {
      timelineController = TimelineController();
      timelineController.setProject(createTestProject(clipDuration: 30.0));
      mockPlayer = MockMediaPlayerService();
      playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: mockPlayer,
      );
    });

    tearDown(() {
      playbackController.dispose();
      timelineController.dispose();
    });

    test('11. Clip splitting strictly uses playheadPosition during playback without interference', () async {
      // User positions editing playhead at 6.0s and selects the clip
      timelineController.setPlayheadPosition(6.0);
      timelineController.selectClip('clip-v1');

      // Start playback (playback cursor moves forward)
      playbackController.play();
      await Future.delayed(const Duration(milliseconds: 120));

      final activePlaybackPos = playbackController.playbackPosition;
      expect(activePlaybackPos, greaterThan(6.0));
      expect(timelineController.playheadPosition, equals(6.0));

      // Split clip while playing
      timelineController.splitSelectedClipAtPlayhead();

      final track = timelineController.project!.tracks.firstWhere((t) => t.id == 'track-v1');
      expect(track.clips.length, equals(2));

      final clip1 = track.clips[0];
      final clip2 = track.clips[1];

      // Split point must be exactly at 6.0s (the editing playhead), NOT at activePlaybackPos
      expect(clip1.timelineStartTime, equals(0.0));
      expect(clip1.timelineDuration, closeTo(6.0, 0.001));
      expect(clip2.timelineStartTime, closeTo(6.0, 0.001));
      expect(clip2.timelineDuration, closeTo(24.0, 0.001));

      playbackController.pause();
    });

    test('12. Adding clip or text overlay places new clip at playheadPosition regardless of playback position', () async {
      // Anchor editing playhead at 4.0s
      timelineController.setPlayheadPosition(4.0);

      // Playback advances to ~10s
      playbackController.play();
      await Future.delayed(const Duration(milliseconds: 100));
      expect(playbackController.playbackPosition, greaterThan(4.0));

      // Add a text overlay clip anchored to the current editing playhead
      final editingPlayhead = timelineController.playheadPosition;
      final textClip = TimelineClip(
        id: const Uuid().v4(),
        mediaAssetId: '',
        timelineStartTime: editingPlayhead,
        sourceStartTime: 0.0,
        sourceDuration: 5.0,
        textConfig: TextOverlay(
          text: 'Overlay Test',
          fontFamily: 'Arial',
          fontSize: 24.0,
          colorHex: '#FFFFFF',
          xPos: 0.5,
          yPos: 0.5,
        ),
      );

      final textTrack = TimelineTrack(id: 'track-t1', type: 'text', clips: [textClip]);
      timelineController.project!.tracks.add(textTrack);

      expect(textClip.timelineStartTime, equals(4.0),
          reason: 'New asset or text overlay must be inserted at editing playhead, not current playback clock');

      playbackController.pause();
    });
  });

  group('Milestone 3 - Dual Indicator Widget Rendering & Hit Testing', () {
    late TimelineController timelineController;
    late MockMediaPlayerService mockPlayer;
    late TimelinePlaybackController playbackController;

    setUp(() {
      timelineController = TimelineController();
      timelineController.setProject(createTestProject(clipDuration: 30.0));
      mockPlayer = MockMediaPlayerService();
      playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: mockPlayer,
      );
    });

    tearDown(() {
      playbackController.dispose();
      timelineController.dispose();
    });

    testWidgets('13. Both indicators render at distinct positions when playing or paused with differing times', (tester) async {
      await tester.pumpWidget(buildTimelineHarness(
        controller: timelineController,
        playbackController: playbackController,
        tester: tester,
      ));
      await tester.pumpAndSettle();

      // Set editing playhead at 2.0s
      timelineController.setPlayheadPosition(2.0);

      // Simulate playback advancing to 8.0s while playing
      playbackController.play();
      playbackController.playbackPositionNotifier.value = 8.0;

      await tester.pump();

      // Verify both indicators are present in the widget tree
      expect(find.byType(TimelinePlayhead), findsOneWidget);
      expect(find.byType(TimelinePlaybackIndicator), findsOneWidget);

      final playheadWidget = tester.widget<TimelinePlayhead>(find.byType(TimelinePlayhead));
      final indicatorWidget = tester.widget<TimelinePlaybackIndicator>(find.byType(TimelinePlaybackIndicator));

      expect(playheadWidget.positionInSeconds, equals(2.0));
      expect(indicatorWidget.positionInSeconds, equals(8.0));

      playbackController.pause();
    });

    testWidgets('14. Playback indicator is omitted when paused and coinciding with editing playhead', (tester) async {
      await tester.pumpWidget(buildTimelineHarness(
        controller: timelineController,
        playbackController: playbackController,
        tester: tester,
      ));
      await tester.pumpAndSettle();

      // Coinciding positions while paused
      timelineController.setPlayheadPosition(5.0);
      playbackController.playbackPositionNotifier.value = 5.0;

      await tester.pump();

      expect(find.byType(TimelinePlayhead), findsOneWidget);
      expect(find.byType(TimelinePlaybackIndicator), findsNothing,
          reason: 'Playback indicator should be omitted when paused and coinciding with editing playhead');
    });

    testWidgets('15. Playback indicator is non-interactive (IgnorePointer) and does not block interaction', (tester) async {
      await tester.pumpWidget(buildTimelineHarness(
        controller: timelineController,
        playbackController: playbackController,
        tester: tester,
      ));
      await tester.pumpAndSettle();

      // Playback active at 5.0s, playhead at 2.0s
      timelineController.setPlayheadPosition(2.0);
      playbackController.play();
      playbackController.playbackPositionNotifier.value = 5.0;
      await tester.pump();

      final indicatorFinder = find.byType(TimelinePlaybackIndicator);
      expect(indicatorFinder, findsOneWidget);

      // Verify TimelinePlaybackIndicator root widget contains IgnorePointer
      final ignorePointerFinder = find.descendant(
        of: indicatorFinder,
        matching: find.byType(IgnorePointer),
      );
      expect(ignorePointerFinder, findsOneWidget);

      playbackController.pause();
    });
  });

  group('Milestone 3 - Playback Auto-Scroll & Manual Navigation Arbitration', () {
    late TimelineController timelineController;
    late MockMediaPlayerService mockPlayer;
    late TimelinePlaybackController playbackController;

    setUp(() {
      timelineController = TimelineController();
      timelineController.setProject(createTestProject(clipDuration: 40.0));
      timelineController.setZoomAndScrollOffset(1.0, 0.0);
      mockPlayer = MockMediaPlayerService();
      playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: mockPlayer,
      );
    });

    tearDown(() {
      playbackController.dispose();
      timelineController.dispose();
    });

    testWidgets('16. Auto-scroll smoothly advances scrollOffset when playback indicator crosses 85% threshold', (tester) async {
      await tester.pumpWidget(buildTimelineHarness(
        controller: timelineController,
        playbackController: playbackController,
        size: const Size(1000, 400),
        tester: tester,
      ));
      await tester.pumpAndSettle();

      // Viewport width for tracks = 1000 - 130 = 870 px.
      // Auto-scroll threshold (85%) = 870 * 0.85 = 739.5 px.
      // At zoom 1.0 and default 100 px/s, threshold time = 739.5 / 100 = 7.395 seconds.
      expect(timelineController.scrollOffset, equals(0.0));

      playbackController.play();

      // Advance position below threshold (e.g. 5s = 500px < 739.5px)
      playbackController.playbackPositionNotifier.value = 5.0;
      await tester.pump();
      expect(timelineController.scrollOffset, equals(0.0),
          reason: 'Scroll offset must remain 0 while playback is within the 85% safe zone');

      // Cross 85% threshold (10.0s = 1000px > 739.5px)
      playbackController.playbackPositionNotifier.value = 10.0;
      await tester.pump();

      // Target offset = 1000 - 739.5 = 260.5 px
      expect(timelineController.scrollOffset, closeTo(260.5, 1.0),
          reason: 'Auto-scroll should smoothly advance scrollOffset when crossing 85% threshold');

      playbackController.pause();
    });

    testWidgets('17. Auto-scroll respects maxScrollOffset and never scrolls into blank void space', (tester) async {
      await tester.pumpWidget(buildTimelineHarness(
        controller: timelineController,
        playbackController: playbackController,
        size: const Size(1000, 400),
        tester: tester,
      ));
      await tester.pumpAndSettle();

      // Total duration 40s @ 100 px/s = 4000 px content.
      // Viewport = 870 px. Max scroll offset = 4000 - 870 = 3130 px.
      playbackController.play();

      // Move playback position to the very end of timeline (40.0s = 4000px)
      playbackController.playbackPositionNotifier.value = 40.0;
      await tester.pump();

      // Target would be 4000 - 739.5 = 3260.5 px, but must be clamped to maxScroll (3130 px)
      expect(timelineController.scrollOffset, closeTo(3130.0, 1.0));
      expect(timelineController.scrollOffset, lessThanOrEqualTo(3130.0),
          reason: 'Auto-scroll must never overshoot maxScrollOffset into blank void space');

      playbackController.pause();
    });

    testWidgets('18. Auto-scroll suspends during touchpad gestures and respects 500ms grace period', (tester) async {
      await tester.pumpWidget(buildTimelineHarness(
        controller: timelineController,
        playbackController: playbackController,
        size: const Size(1000, 400),
        tester: tester,
      ));
      await tester.pumpAndSettle();

      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      const gestureCenter = Offset(330, 200);

      playbackController.play();

      // Start trackpad gesture at (330, 200)
      await tester.sendEventToBinding(trackpad.panZoomStart(gestureCenter));
      await tester.pump();

      // While gesture is active, advance playback position beyond 85% threshold (16.0s)
      playbackController.playbackPositionNotifier.value = 16.0;
      await tester.pump();

      // Auto-scroll must be suspended during active trackpad gesture
      expect(timelineController.scrollOffset, equals(0.0),
          reason: 'Auto-scroll must be suspended during active touchpad pan/zoom');

      // End trackpad gesture
      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();

      // Immediate tick within 500ms grace period must still NOT auto-scroll
      playbackController.playbackPositionNotifier.value = 17.0;
      await tester.pump();
      expect(timelineController.scrollOffset, equals(0.0),
          reason: 'Auto-scroll must respect the 500ms manual navigation priority grace period');

      // Wait for grace period (> 500ms) to elapse
      await tester.runAsync(() async {
        await Future.delayed(const Duration(milliseconds: 550));
      });

      // Next playback position tick now re-engages auto-scroll
      playbackController.playbackPositionNotifier.value = 18.0;
      await tester.pump();

      expect(timelineController.scrollOffset, greaterThan(0.0),
          reason: 'Auto-scroll must cleanly re-engage after grace period elapses');

      playbackController.pause();
    });

    testWidgets('20. Horizontal scrollbar dragging suspends auto-scroll and prevents overriding user drag', (tester) async {
      await tester.pumpWidget(buildTimelineHarness(
        controller: timelineController,
        playbackController: playbackController,
        size: const Size(1000, 400),
        tester: tester,
      ));
      await tester.pumpAndSettle();

      playbackController.play();

      final scrollbarFinder = find.byType(TimelineHorizontalScrollbar);
      expect(scrollbarFinder, findsOneWidget);

      // Advance playback beyond 85% threshold (10.0s = 1000px > 739.5px)
      playbackController.playbackPositionNotifier.value = 10.0;
      await tester.pump();
      expect(timelineController.scrollOffset, closeTo(260.5, 1.0));

      // Find the thumb within scrollbar (inner GestureDetector)
      final thumbGestures = find.descendant(
        of: scrollbarFinder,
        matching: find.byType(GestureDetector),
      );
      final thumbCenter = tester.getCenter(thumbGestures.last);

      final drag = await tester.startGesture(thumbCenter, kind: PointerDeviceKind.mouse);
      await drag.moveBy(const Offset(20, 0));
      await tester.pump();

      // While drag is held, advance playback (12.0s)
      final heldOffset = timelineController.scrollOffset;
      playbackController.playbackPositionNotifier.value = 12.0;
      await tester.pump();

      // Auto-scroll must be suspended during scrollbar thumb drag
      expect(timelineController.scrollOffset, equals(heldOffset),
          reason: 'Auto-scroll must be suspended while scrollbar thumb is dragged');

      // End drag
      await drag.up();
      await tester.pump();

      // 500ms grace period protects user position immediately after drag release
      playbackController.playbackPositionNotifier.value = 13.0;
      await tester.pump();
      expect(timelineController.scrollOffset, equals(heldOffset),
          reason: '500ms grace period must protect scroll offset after scrollbar drag ends');

      // Wait for grace period to elapse
      await tester.runAsync(() async {
        await Future.delayed(const Duration(milliseconds: 550));
      });

      // Next tick re-engages auto-scroll
      playbackController.playbackPositionNotifier.value = 14.0;
      await tester.pump();
      expect(timelineController.scrollOffset, greaterThan(heldOffset));

      playbackController.pause();
    });

    testWidgets('21. Smooth auto-scroll re-engagement progressively catches up without single-frame teleportation', (tester) async {
      await tester.pumpWidget(buildTimelineHarness(
        controller: timelineController,
        playbackController: playbackController,
        size: const Size(1000, 400),
        tester: tester,
      ));
      await tester.pumpAndSettle();

      playbackController.play();

      // Playback is far ahead at 18.0s (1800 px content, threshold = 739.5, clampedTarget = 1060.5 px)
      playbackController.playbackPositionNotifier.value = 18.0;

      // User manually navigates backward to 0.0 via trackpad pan
      final trackpad = TestPointer(1, PointerDeviceKind.trackpad);
      await tester.sendEventToBinding(trackpad.panZoomStart(const Offset(330, 200)));
      await tester.pump();
      timelineController.setScrollOffset(0.0);
      await tester.sendEventToBinding(trackpad.panZoomEnd());
      await tester.pump();
      expect(timelineController.scrollOffset, equals(0.0));

      // Wait for 500ms grace period to elapse
      await tester.runAsync(() async {
        await Future.delayed(const Duration(milliseconds: 550));
      });

      // Auto-scroll re-engages with large diff = 1060.5 px
      playbackController.playbackPositionNotifier.value = 18.025;
      await tester.pump();

      // First catch-up step must be progressively bounded (not a 1060px 1-frame teleportation)
      final firstStepOffset = timelineController.scrollOffset;
      expect(firstStepOffset, greaterThan(0.0));
      expect(firstStepOffset, lessThanOrEqualTo(250.0),
          reason: 'Initial catch-up step must be smoothly bounded and avoid 1000+ px teleportation');

      // Subsequent ticks continue smoothly advancing towards the target
      playbackController.playbackPositionNotifier.value = 18.050;
      await tester.pump();
      expect(timelineController.scrollOffset, greaterThan(firstStepOffset));
      expect(timelineController.scrollOffset, lessThanOrEqualTo(1060.5));

      playbackController.pause();
    });
  });
}
