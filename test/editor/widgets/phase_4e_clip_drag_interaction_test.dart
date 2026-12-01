import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_clip_widget.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

EditorProject _createPhase4eProject({
  bool lockAudioTrack = false,
}) {
  return EditorProject(
    id: 'proj-phase-4e',
    name: 'Phase 4E Test Project',
    mediaAssets: [
      MediaAsset(
        id: 'asset-v1',
        path: 'C:/media/v1.mp4',
        type: 'video',
        durationSeconds: 30.0,
        isMissing: true,
      ),
      MediaAsset(
        id: 'asset-v2',
        path: 'C:/media/v2.mp4',
        type: 'video',
        durationSeconds: 30.0,
        isMissing: true,
      ),
      MediaAsset(
        id: 'asset-a1',
        path: 'C:/media/a1.mp3',
        type: 'audio',
        durationSeconds: 30.0,
        isMissing: true,
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 'track-v1',
        type: 'video',
        clips: [
          TimelineClip(
            id: 'v-clip-1',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 1.0,
            sourceStartTime: 2.0,
            sourceDuration: 3.0, // Ends at 4.0s
            playbackSpeed: 1.0,
          ),
          TimelineClip(
            id: 'v-clip-2',
            mediaAssetId: 'asset-v2',
            timelineStartTime: 7.0,
            sourceStartTime: 0.5,
            sourceDuration: 4.0, // timelineDuration 2.0s (speed 2.0) -> Ends at 9.0s
            playbackSpeed: 2.0,
          ),
        ],
      ),
      TimelineTrack(
        id: 'track-a1',
        type: 'audio',
        isLocked: lockAudioTrack,
        clips: [
          TimelineClip(
            id: 'a-clip-1',
            mediaAssetId: 'asset-a1',
            timelineStartTime: 2.0,
            sourceStartTime: 0.0,
            sourceDuration: 3.0, // Ends at 5.0s
          ),
        ],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 4E: Controller Cumulative Snapping, Dual-Edge Snap & Overlap Safety', () {
    test('1. Move drag disengages cleanly from snap point on small cumulative increments (no sticky snap)', () {
      final controller = TimelineController();
      final project = _createPhase4eProject();
      controller.setProject(project);

      final track = project.tracks[0];
      final clip2 = track.clips[1]; // Starts at 7.0s, ends at 9.0s
      controller.setPlayheadPosition(10.0); // Snap target at 10.0s (via clip trailing edge) or 6.0s
      controller.setPlayheadPosition(6.0);

      controller.startClipDrag(clip2, isMoveGesture: true);

      // Step leftwards in small 0.02s (2px) increments across the 6.0s snap target.
      // Threshold at 1.0x zoom / 100 pps is 0.10s (10px).
      // Move -0.95s -> rawStart = 6.05s (within 0.10s of 6.0s -> snaps to 6.0s!)
      for (int i = 0; i < 47; i++) {
        controller.moveClipDragByDelta(-0.02);
      }
      // Total raw delta = -0.94s -> rawStart = 6.06s -> snapped to 6.0s
      expect(controller.getDragPreviewClip('v-clip-2')!.timelineStartTime, equals(6.0));
      expect(controller.snapGuideNotifier.value, equals(6.0));

      // Continue moving left in tiny 0.02s increments beyond 5.90s (6.0 - 0.10).
      // 10 more steps of -0.02s = -0.20s -> total raw delta = -1.14s -> rawStart = 5.86s.
      for (int i = 0; i < 10; i++) {
        controller.moveClipDragByDelta(-0.02);
      }
      final afterBreakFree = controller.getDragPreviewClip('v-clip-2')!.timelineStartTime;
      expect(afterBreakFree, closeTo(5.86, 0.001));
      expect(controller.snapGuideNotifier.value, isNull);

      controller.endClipDrag(track);
      expect(track.clips[1].timelineStartTime, closeTo(5.86, 0.001));
      controller.dispose();
    });

    test('2. Left and right trim disengage cleanly from snap points on small increments', () {
      final controller = TimelineController();
      final project = _createPhase4eProject();
      // Give v-clip-2 generous source handle (sourceStartTime: 4.0) at 1.0x speed
      // so left trim can freely pass the 6.5s snap point without hitting 0.0 source start.
      final track = project.tracks[0];
      track.clips[1] = track.clips[1].copyWith(
        sourceStartTime: 4.0,
        sourceDuration: 2.0,
        playbackSpeed: 1.0,
      );
      controller.setProject(project);

      final clip2 = track.clips[1]; // 7.0s -> 9.0s, sourceStart 4.0, speed 1.0
      controller.setPlayheadPosition(6.5);

      // Left trim across 6.5s playhead snap target
      controller.startClipDrag(clip2);
      for (int i = 0; i < 23; i++) {
        controller.trimStartByDelta(-0.02); // -0.46s -> rawStart = 6.54s -> snaps to 6.5s
      }
      expect(controller.dragCurrentClip!.timelineStartTime, equals(6.5));
      expect(controller.snapGuideNotifier.value, equals(6.5));

      for (int i = 0; i < 10; i++) {
        controller.trimStartByDelta(-0.02); // -0.66s -> rawStart = 6.34s -> disengages!
      }
      expect(controller.dragCurrentClip!.timelineStartTime, closeTo(6.34, 0.001));
      expect(controller.snapGuideNotifier.value, isNull);
      controller.endClipDrag(track);

      // Right trim across 9.5s playhead snap target
      controller.setPlayheadPosition(9.5);
      final updatedClip2 = track.clips[1]; // ends at 9.0s
      controller.startClipDrag(updatedClip2);
      for (int i = 0; i < 23; i++) {
        controller.trimEndByDelta(0.02); // +0.46s -> rawEnd = 9.46s -> snaps to 9.5s
      }
      expect(controller.dragCurrentClip!.timelineEndTime, closeTo(9.5, 0.001));
      expect(controller.snapGuideNotifier.value, equals(9.5));

      for (int i = 0; i < 10; i++) {
        controller.trimEndByDelta(0.02); // +0.66s -> rawEnd = 9.66s -> disengages!
      }
      expect(controller.dragCurrentClip!.timelineEndTime, closeTo(9.66, 0.001));
      expect(controller.snapGuideNotifier.value, isNull);
      controller.endClipDrag(track);

      controller.dispose();
    });

    test('3. Dual-edge snapping snaps trailing edge and selects closest snap target', () {
      final controller = TimelineController();
      final project = _createPhase4eProject();
      controller.setProject(project);

      final track = project.tracks[0];
      final clip1 = track.clips[0]; // 1.0s -> 4.0s (duration 3.0s); clip2 is 7.0s -> 9.0s
      controller.setPlayheadPosition(15.0); // Out of the way

      controller.startClipDrag(clip1, isMoveGesture: true);
      // Move clip1 right by +2.94s -> leading = 3.94s, trailing = 6.94s (within 0.10s of clip2.start = 7.0s!)
      controller.moveClipDragByDelta(2.94);

      final preview = controller.getDragPreviewClip('v-clip-1')!;
      // Trailing edge snapped to 7.0s -> leading = 4.0s (exact adjacency to clip2!)
      expect(preview.timelineEndTime, closeTo(7.0, 0.001));
      expect(preview.timelineStartTime, closeTo(4.0, 0.001));
      expect(controller.snapGuideNotifier.value, equals(7.0));

      controller.endClipDrag(track);
      expect(controller.snapGuideNotifier.value, isNull);
      expect(track.clips[0].timelineEndTime, closeTo(7.0, 0.001));
      controller.dispose();
    });

    test('4. Overlap-safe single-clip movement prevents same-track overlap and preserves source properties', () {
      final controller = TimelineController();
      final project = _createPhase4eProject();
      controller.setProject(project);

      final track = project.tracks[0];
      final clip2 = track.clips[1]; // 7.0s..9.0s (duration 2.0s, sourceStart 0.5, sourceDuration 4.0, speed 2.0)
      controller.setPlayheadPosition(20.0);

      controller.startClipDrag(clip2, isMoveGesture: true);
      // Try dragging clip2 onto clip1 (1.0s..4.0s): delta = -4.0 -> desired 3.0s..5.0s (overlaps 1.0..4.0!)
      controller.moveClipDragByDelta(-4.0);
      controller.endClipDrag(track);

      final moved = track.clips[1];
      // Gap at 0.0..1.0 is only 1.0s (< 2.0s), so clip2 cannot fit before clip1;
      // must stop flush against clip1.end = 4.0s!
      expect(moved.timelineStartTime, equals(4.0));
      expect(moved.timelineEndTime, equals(6.0));
      // Source timing & playback speed strictly preserved
      expect(moved.sourceStartTime, equals(0.5));
      expect(moved.sourceDuration, equals(4.0));
      expect(moved.timelineDuration, equals(2.0));
      expect(moved.playbackSpeed, equals(2.0));
      controller.dispose();
    });

    test('5. Multi-clip group movement preserves spacing, prevents overlap with common bounded delta, and is atomic for undo/redo', () {
      final controller = TimelineController();
      final project = _createPhase4eProject();
      controller.setProject(project);

      final videoTrack = project.tracks[0];
      final audioTrack = project.tracks[1];
      // Select v-clip-2 (7.0..9.0 on V1) and a-clip-1 (2.0..5.0 on A1)
      // Unselected obstacle v-clip-1 sits at 1.0..4.0 on V1.
      controller.selectClip('v-clip-2');
      controller.selectClip('a-clip-1', toggle: true);
      controller.setPlayheadPosition(20.0);

      controller.startClipDrag(videoTrack.clips[1], isMoveGesture: true);
      // Attempt to move left by -3.5s:
      // a-clip-1 could go to -1.5 (clamped to minDelta = -2.0 -> 0.0s),
      // while v-clip-2 would go to 3.5..5.5 (overlapping v-clip-1 at 1.0..4.0!).
      // Non-overlapping delta for v-clip-2 against v-clip-1 stops at delta = -3.0? No, minDelta = -2.0!
      // At delta = -2.0: v-clip-2 = 5.0..7.0 (valid!), a-clip-1 = 0.0..3.0 (at 0.0s wall!).
      controller.moveClipDragByDelta(-3.5);

      expect(controller.getDragPreviewClip('v-clip-2')!.timelineStartTime, equals(5.0));
      expect(controller.getDragPreviewClip('a-clip-1')!.timelineStartTime, equals(0.0));

      controller.endClipDrag(videoTrack);

      expect(videoTrack.clips[1].timelineStartTime, equals(5.0));
      expect(audioTrack.clips[0].timelineStartTime, equals(0.0));
      // Relative spacing preserved: (7.0 - 2.0) == (5.0 - 0.0) == 5.0s!
      expect(
        videoTrack.clips[1].timelineStartTime - audioTrack.clips[0].timelineStartTime,
        closeTo(5.0, 0.001),
      );

      // Single atomic undo restores both clips across tracks
      controller.undo();
      expect(videoTrack.clips[1].timelineStartTime, equals(7.0));
      expect(audioTrack.clips[0].timelineStartTime, equals(2.0));

      // Single atomic redo re-applies both moves
      controller.redo();
      expect(videoTrack.clips[1].timelineStartTime, equals(5.0));
      expect(audioTrack.clips[0].timelineStartTime, equals(0.0));

      controller.dispose();
    });

    test('6. Multi-clip group stops together when one track hits an obstacle without distorting spacing', () {
      final controller = TimelineController();
      final project = _createPhase4eProject();
      // Move a-clip-1 to 6.0..9.0 so 0.0s wall doesn't interfere first
      project.tracks[1].clips[0] = project.tracks[1].clips[0].copyWith(timelineStartTime: 6.0);
      controller.setProject(project);

      final videoTrack = project.tracks[0];
      final audioTrack = project.tracks[1];
      controller.selectClip('v-clip-2'); // 7.0..9.0
      controller.selectClip('a-clip-1', toggle: true); // 6.0..9.0 (1.0s behind v-clip-2)
      controller.setPlayheadPosition(20.0);

      controller.startClipDrag(videoTrack.clips[1], isMoveGesture: true);
      // Try to move left by -3.5s -> v-clip-2 wants 3.5..5.5 (overlaps v-clip-1 at 1.0..4.0)
      controller.moveClipDragByDelta(-3.5);
      controller.endClipDrag(videoTrack);

      // v-clip-2 must stop at 4.0 (delta = -3.0); a-clip-1 must also move by exactly -3.0 -> 3.0!
      expect(videoTrack.clips[1].timelineStartTime, equals(4.0));
      expect(audioTrack.clips[0].timelineStartTime, equals(3.0));
      expect(
        videoTrack.clips[1].timelineStartTime - audioTrack.clips[0].timelineStartTime,
        closeTo(1.0, 0.001),
      );

      controller.dispose();
    });

    test('7. Locked track clips are blocked from dragging even when part of selection', () {
      final controller = TimelineController();
      final project = _createPhase4eProject(lockAudioTrack: true);
      controller.setProject(project);

      final videoTrack = project.tracks[0];
      final audioTrack = project.tracks[1];
      controller.selectClip('v-clip-2');
      controller.selectClip('a-clip-1', additive: true);

      // Dragging the unlocked video clip moves only unlocked selected clip
      controller.startClipDrag(videoTrack.clips[1], isMoveGesture: true);
      controller.moveClipDragByDelta(1.5);
      controller.endClipDrag(videoTrack);

      expect(videoTrack.clips[1].timelineStartTime, equals(8.5));
      expect(audioTrack.clips[0].timelineStartTime, equals(2.0)); // Locked track untouched

      // Dragging directly on locked track is blocked
      controller.startClipDrag(audioTrack.clips[0], isMoveGesture: true);
      controller.moveClipDragByDelta(2.0);
      controller.endClipDrag(audioTrack);
      expect(audioTrack.clips[0].timelineStartTime, equals(2.0));

      controller.dispose();
    });
  });

  group('Phase 4E: Widget Integration Tests (InteractiveTimeline)', () {
    testWidgets('8. Unselected clip can be selected and dragged in one gesture', (tester) async {
      tester.view.physicalSize = const Size(1400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = TimelineController();
      final project = _createPhase4eProject();
      controller.setProject(project);
      controller.setPlayheadPosition(20.0);

      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: MockMediaPlayerService(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InteractiveTimeline(
              controller: controller,
              playbackController: playbackCtrl,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Ensure nothing is initially selected
      expect(controller.selectedClipIds, isEmpty);

      // Drag unselected v-clip-2 (index 1 on track-v1) right by +100px (+1.0s) after winning slop
      final clip2Finder = find.byType(TimelineClipWidget).at(1);
      final gesture = await tester.startGesture(tester.getCenter(clip2Finder));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(20.0, 0.0)); // Win drag arena (exceed touch slop)
      await tester.pump();
      await gesture.moveBy(const Offset(100.0, 0.0)); // +1.0s displacement
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(controller.selectedClipId, equals('v-clip-2'));
      expect(controller.project!.tracks[0].clips[1].timelineStartTime, closeTo(8.0, 0.01));
      expect(controller.history.canUndo, isTrue);

      playbackCtrl.dispose();
      controller.dispose();
    });

    testWidgets('9. Widget drag engages snap guide within 10px, disengages past 10px, and prevents same-track overlap', (tester) async {
      tester.view.physicalSize = const Size(1400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = TimelineController();
      final project = _createPhase4eProject();
      controller.setProject(project);
      controller.setPlayheadPosition(6.0);

      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: MockMediaPlayerService(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InteractiveTimeline(
              controller: controller,
              playbackController: playbackCtrl,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Drag v-clip-2 (7.0s) left across playhead (6.0s) in small steps
      final clip2Finder = find.byType(TimelineClipWidget).at(1);
      final gesture = await tester.startGesture(tester.getCenter(clip2Finder));
      await tester.pump(const Duration(milliseconds: 50));

      // Win drag arena first, then move -95px -> raw start 6.05s -> snaps to 6.0s!
      await gesture.moveBy(const Offset(-20.0, 0.0));
      await tester.pump();
      await gesture.moveBy(const Offset(-95.0, 0.0));
      await tester.pump();

      expect(find.byKey(const ValueKey('timeline_snap_guide')), findsOneWidget);
      expect(controller.getDragPreviewClip('v-clip-2')!.timelineStartTime, equals(6.0));

      // Move another -18px in small 6px increments -> total -113px -> disengages from 6.0s!
      await gesture.moveBy(const Offset(-6.0, 0.0));
      await tester.pump();
      await gesture.moveBy(const Offset(-6.0, 0.0));
      await tester.pump();
      await gesture.moveBy(const Offset(-6.0, 0.0));
      await tester.pump();

      expect(controller.getDragPreviewClip('v-clip-2')!.timelineStartTime, closeTo(5.87, 0.02));
      expect(find.byKey(const ValueKey('timeline_snap_guide')), findsNothing);

      // Keep dragging hard left into v-clip-1 (1.0..4.0) -> must clamp at 4.0s
      await gesture.moveBy(const Offset(-300.0, 0.0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(controller.project!.tracks[0].clips[1].timelineStartTime, equals(4.0));
      expect(find.byKey(const ValueKey('timeline_snap_guide')), findsNothing);
      // Editing playhead stayed unchanged at 6.0s
      expect(controller.playheadPosition, equals(6.0));

      playbackCtrl.dispose();
      controller.dispose();
    });

    testWidgets('10. Multi-clip group drag in InteractiveTimeline moves all selected unlocked clips with atomic undo', (tester) async {
      tester.view.physicalSize = const Size(1400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = TimelineController();
      final project = _createPhase4eProject();
      controller.setProject(project);
      controller.setPlayheadPosition(20.0);

      controller.selectClip('v-clip-2');
      controller.selectClip('a-clip-1', toggle: true);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InteractiveTimeline(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Drag v-clip-2 right by +120px (+1.2s) after winning touch slop
      final clip2Finder = find.byType(TimelineClipWidget).at(1);
      final gesture = await tester.startGesture(tester.getCenter(clip2Finder));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(20.0, 0.0)); // Win drag arena
      await tester.pump();
      await gesture.moveBy(const Offset(120.0, 0.0)); // +1.2s displacement
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(controller.project!.tracks[0].clips[1].timelineStartTime, closeTo(8.2, 0.01));
      expect(controller.project!.tracks[1].clips[0].timelineStartTime, closeTo(3.2, 0.01));

      controller.undo();
      expect(controller.project!.tracks[0].clips[1].timelineStartTime, equals(7.0));
      expect(controller.project!.tracks[1].clips[0].timelineStartTime, equals(2.0));

      controller.dispose();
    });

    testWidgets('11. Empty-track click clears selection without clearing when clicking clips or breaking ruler scrub', (tester) async {
      tester.view.physicalSize = const Size(1400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = TimelineController();
      final project = _createPhase4eProject();
      controller.setProject(project);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InteractiveTimeline(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Click v-clip-1 -> selects v-clip-1
      final clip1Finder = find.byType(TimelineClipWidget).at(0);
      await tester.tap(clip1Finder);
      await tester.pumpAndSettle();
      expect(controller.selectedClipIds, equals({'v-clip-1'}));

      // Tap empty space to the far right on track-v1 (e.g., at x = 1100px, ~9.7s, past v-clip-2 end at 9.0s)
      final emptyBgFinder = find.byKey(const ValueKey('track_empty_space_track-v1'));
      final bgTopRight = tester.getTopRight(emptyBgFinder);
      await tester.tapAt(bgTopRight + const Offset(-20.0, 20.0));
      await tester.pumpAndSettle();

      expect(controller.selectedClipIds, isEmpty);

      // Select clip again, then verify tapping on trim handle keeps selection & ruler tap still updates playhead
      await tester.tap(clip1Finder);
      await tester.pumpAndSettle();
      expect(controller.selectedClipIds, equals({'v-clip-1'}));

      // Tap ruler at x = 330px (130 header + 200px = 2.0s) -> playhead seeks, selection stays intact
      await tester.tapAt(const Offset(330.0, 15.0));
      await tester.pumpAndSettle();
      expect(controller.playheadPosition, closeTo(2.0, 0.05));
      expect(controller.selectedClipIds, equals({'v-clip-1'}));

      controller.dispose();
    });
  });
}
