import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_clip_widget.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

class TrackingMediaPlayerService extends MockMediaPlayerService {
  int playCallCount = 0;
  int pauseCallCount = 0;
  int openCallCount = 0;
  final List<Duration> seekPositions = [];
  bool isPlaying = false;
  Duration currentPosition = Duration.zero;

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
  void open(String path) {
    openCallCount++;
  }

  @override
  void seek(Duration position) {
    seekPositions.add(position);
    currentPosition = position;
  }
}

EditorProject _createTestProject() {
  return EditorProject(
    id: 'proj-phase-4c',
    name: 'Phase 4C Test Project',
    mediaAssets: [
      MediaAsset(
        id: 'asset-1',
        path: 'C:/media/video1.mp4',
        type: 'video',
        durationSeconds: 15.0,
      ),
      MediaAsset(
        id: 'asset-2',
        path: 'C:/media/video2.mp4',
        type: 'video',
        durationSeconds: 15.0,
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 'track-v1',
        type: 'video',
        clips: [
          TimelineClip(
            id: 'clip-1',
            mediaAssetId: 'asset-1',
            timelineStartTime: 2.0,
            sourceStartTime: 0.0,
            sourceDuration: 3.0, // Ends at 5.0s
          ),
          TimelineClip(
            id: 'clip-2',
            mediaAssetId: 'asset-2',
            timelineStartTime: 6.0,
            sourceStartTime: 1.0,
            sourceDuration: 4.0, // Ends at 10.0s
          ),
        ],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 4C: Trim Boundary Clamping & Adjacent-Clip Protection (Unit Tests)', () {
    test('1. getAdjacentClipBounds detects preceding and subsequent clip boundaries correctly', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      final track = project.tracks.first;
      final clip1 = track.clips[0];
      final clip2 = track.clips[1];

      final bounds1 = controller.getAdjacentClipBounds(track, clip1);
      expect(bounds1.minStartTime, equals(0.0));
      expect(bounds1.maxEndTime, equals(6.0)); // Boundary of clip-2

      final bounds2 = controller.getAdjacentClipBounds(track, clip2);
      expect(bounds2.minStartTime, equals(5.0)); // Boundary of clip-1 (2.0 + 3.0)
      expect(bounds2.maxEndTime, equals(double.infinity));
    });

    test('2. clampClipToSourceBounds maintains positive timeline start and valid duration', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      final invalidClip = TimelineClip(
        id: 'clip-invalid',
        mediaAssetId: 'asset-1',
        timelineStartTime: -5.0,
        sourceStartTime: -2.0,
        sourceDuration: 0.01,
      );

      final clamped = controller.clampClipToSourceBounds(invalidClip);
      expect(clamped.timelineStartTime, greaterThanOrEqualTo(0.0));
      expect(clamped.sourceStartTime, greaterThanOrEqualTo(0.0));
      expect(clamped.sourceDuration, greaterThanOrEqualTo(0.1));
    });
  });

  group('Phase 4C: Snap Guide Unit & State Tests', () {
    test('3. Snap guide notifier updates on snap lock and clears on clearSnapGuide', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      expect(controller.snapGuideNotifier.value, isNull);

      // Snap playhead near clip-1 start (2.0s)
      final snapped = controller.snapPlayhead(2.05, pixelsPerSecond: 100.0);
      expect(snapped, equals(2.0));
      expect(controller.snapGuideNotifier.value, equals(2.0));
      expect(controller.activeSnapTime, equals(2.0));

      // Clear snap guide
      controller.clearSnapGuide();
      expect(controller.snapGuideNotifier.value, isNull);
      expect(controller.activeSnapTime, isNull);
    });

    test('4. Disabling snapping clears snap guide and suppresses updates', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      controller.snapPlayhead(2.02);
      expect(controller.snapGuideNotifier.value, isNotNull);

      controller.toggleSnapping();
      expect(controller.isSnappingEnabled, isFalse);
      expect(controller.snapGuideNotifier.value, isNull);

      final time = controller.snapPlayhead(2.02);
      expect(time, equals(2.02));
      expect(controller.snapGuideNotifier.value, isNull);
    });
  });

  group('Phase 4C: Split-at-Playhead Usability & Selection Continuity', () {
    test('5. Split fallback automatically targets topmost eligible clip when no clip is selected', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      // Verify no clip is selected
      controller.clearSelection();
      expect(controller.selectedClipId, isNull);

      // Park playhead inside clip-1 (at 3.5s; clip-1 runs from 2.0s to 5.0s)
      controller.setPlayheadPosition(3.5);

      controller.splitSelectedClipAtPlayhead();

      final track = controller.project!.tracks.first;
      expect(track.clips.length, equals(3)); // clip-1 split into two, plus clip-2

      final leftClip = track.clips[0];
      final rightClip = track.clips[1];

      expect(leftClip.timelineStartTime, equals(2.0));
      expect(leftClip.timelineDuration, closeTo(1.5, 0.001));

      expect(rightClip.timelineStartTime, equals(3.5));
      expect(rightClip.timelineDuration, closeTo(1.5, 0.001));

      // Selection continuity: right split clip is selected
      expect(controller.selectedClipId, equals(rightClip.id));
    });

    test('6. Split does not occur on locked track', () {
      final controller = TimelineController();
      final project = _createTestProject();
      project.tracks.first.isLocked = true;
      controller.setProject(project);

      controller.setPlayheadPosition(3.5);
      controller.splitSelectedClipAtPlayhead();

      // No split should occur
      expect(controller.project!.tracks.first.clips.length, equals(2));
    });

    test('7. Split does not occur within edge margin (< 0.05s)', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      // Place playhead at 2.01s (only 0.01s into clip-1)
      controller.setPlayheadPosition(2.01);
      controller.splitSelectedClipAtPlayhead();

      expect(controller.project!.tracks.first.clips.length, equals(2));
    });
  });

  group('Phase 4C: Live Trim Preview & Playhead Invariance (Unit / Controller)', () {
    test('8. previewScrub pauses playback and seeks without modifying editing playheadPosition', () {
      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);
      controller.setPlayheadPosition(2.0);

      final mockPlayer = TrackingMediaPlayerService();
      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: mockPlayer,
      );

      // Simulate playback running
      playbackCtrl.play();
      expect(playbackCtrl.isPlaying, isTrue);

      // Call previewScrub for an in-point at 7.5s
      playbackCtrl.previewScrub(7.5);

      // Playback must be paused
      expect(playbackCtrl.isPlaying, isFalse);
      expect(playbackCtrl.isPreviewScrubbing, isTrue);

      // Editing playhead must remain unchanged at 2.0s
      expect(controller.playheadPosition, equals(2.0));

      // Playback position notifier reflects the preview target
      expect(playbackCtrl.playbackPositionNotifier.value, equals(7.5));

      // End preview scrub
      playbackCtrl.endPreviewScrub();
      expect(playbackCtrl.isPreviewScrubbing, isFalse);

      // Editing playhead remains completely preserved
      expect(controller.playheadPosition, equals(2.0));

      playbackCtrl.dispose();
      controller.dispose();
    });
  });

  group('Phase 4C: Widget Integration Tests (InteractiveTimeline & Trim Gestures)', () {
    testWidgets('9. Left trim handle shows trim delta badge and adjacent-clip clamping', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      final mockPlayer = TrackingMediaPlayerService();
      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: mockPlayer,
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

      // Find clip-2 (starts at 6.0s, ends at 10.0s; clip-1 ends at 5.0s)
      final clipWidgets = find.byType(TimelineClipWidget);
      expect(clipWidgets, findsNWidgets(2));

      final clip2Finder = clipWidgets.at(1);
      // Tap to select clip-2
      await tester.tap(clip2Finder);
      await tester.pumpAndSettle();
      expect(controller.selectedClipId, equals('clip-2'));

      // Find left trim handle on clip-2
      final clip2TopLeft = tester.getTopLeft(clip2Finder);
      final leftHandleOffset = clip2TopLeft + const Offset(5.0, 15.0);

      final gesture = await tester.startGesture(leftHandleOffset);
      await tester.pump(const Duration(milliseconds: 100)); // Win gesture arena

      // Drag to the right by increments to pass slop and deliver updates
      await gesture.moveBy(const Offset(25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(25.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));

      // Verify trim delta badge appears with 'In:' text
      final badgeFinder = find.byKey(const ValueKey('trim_delta_badge'));
      expect(badgeFinder, findsOneWidget);
      expect(find.textContaining('In:'), findsOneWidget);

      await gesture.up();
      await tester.pumpAndSettle();

      // Badge must disappear after gesture ends
      expect(find.byKey(const ValueKey('trim_delta_badge')), findsNothing);

      // Verify clip-2 start time moved rightwards to > 6.5s
      final updatedClip2 = controller.project!.tracks.first.clips[1];
      expect(updatedClip2.timelineStartTime, greaterThan(6.5));

      playbackCtrl.dispose();
      controller.dispose();
    });

    testWidgets('10. Right trim handle shows trim delta badge with Out: text', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      final mockPlayer = TrackingMediaPlayerService();
      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: mockPlayer,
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

      final clipWidgets = find.byType(TimelineClipWidget);
      final clip1Finder = clipWidgets.at(0);

      await tester.tap(clip1Finder);
      await tester.pumpAndSettle();

      // Find right trim handle on clip-1 (ends at 5.0s, adjacent clip-2 starts at 6.0s)
      final clip1TopRight = tester.getTopRight(clip1Finder);
      final rightHandleOffset = clip1TopRight + const Offset(-5.0, 15.0);

      final gesture = await tester.startGesture(rightHandleOffset);
      await tester.pump(const Duration(milliseconds: 100));

      // Drag right by 50px (0.5s)
      await gesture.moveBy(const Offset(50.0, 0.0));
      await tester.pump();

      // Verify badge with 'Out:' text
      expect(find.byKey(const ValueKey('trim_delta_badge')), findsOneWidget);
      expect(find.textContaining('Out:'), findsOneWidget);

      await gesture.up();
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('trim_delta_badge')), findsNothing);

      playbackCtrl.dispose();
      controller.dispose();
    });

    testWidgets('11. Snap guideline overlay appears during snap lock and dismisses on release', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);

      final mockPlayer = TrackingMediaPlayerService();
      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: mockPlayer,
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

      // Initially no snap guide
      expect(find.byKey(const ValueKey('timeline_snap_guide')), findsNothing);

      // Trigger snapping via controller
      controller.snapPlayhead(2.02, pixelsPerSecond: 100.0);
      await tester.pump();

      // Snap guide should now be visible
      expect(find.byKey(const ValueKey('timeline_snap_guide')), findsOneWidget);

      // Clear snap guide
      controller.clearSnapGuide();
      await tester.pump();

      expect(find.byKey(const ValueKey('timeline_snap_guide')), findsNothing);

      playbackCtrl.dispose();
      controller.dispose();
    });

    testWidgets('12. Edge-panning triggers during drag and stops cleanly on gesture release', (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = TimelineController();
      final project = _createTestProject();
      controller.setProject(project);
      controller.setScrollOffset(100.0);

      final mockPlayer = TrackingMediaPlayerService();
      final playbackCtrl = TimelinePlaybackController(
        timelineController: controller,
        mediaPlayerService: mockPlayer,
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

      final clipWidgets = find.byType(TimelineClipWidget);
      final clip1Finder = clipWidgets.at(0);
      await tester.tap(clip1Finder);
      await tester.pumpAndSettle();

      // Drag clip toward left edge (< 40px edge zone)
      final center = tester.getCenter(clip1Finder);
      final gesture = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 100));

      // Move gesture leftwards towards viewport edge
      await gesture.moveBy(const Offset(-150.0, 0.0));
      await tester.pump(const Duration(milliseconds: 100));

      // Release gesture
      await gesture.up();
      await tester.pumpAndSettle();

      // Edge scrolling should be completely stopped
      final dynamic timelineState = tester.state(find.byType(InteractiveTimeline));
      expect(timelineState.isEdgeScrolling, isFalse);

      playbackCtrl.dispose();
      controller.dispose();
    });
  });
}
