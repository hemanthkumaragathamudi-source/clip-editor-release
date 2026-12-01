import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/widgets/timeline_track_widget.dart';
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

class _FakeBackendService extends BackendService {
  @override
  Future<void> initBackend({
    int defaultExternalPort = 8000,
    bool checkExisting = true,
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    ProcessStarter? processStarter,
    http.Client? httpClient,
  }) async {}

  @override
  Future<void> stopBackend() async {}

  @override
  bool get isHealthy => true;
}

EditorProject _createPlacementProject({
  bool lockVideo = false,
  bool lockAudio = false,
  List<TimelineClip>? videoClips,
  List<TimelineClip>? audioClips,
  bool includeAudioTrack = true,
}) {
  return EditorProject(
    id: 'proj-6b-t1',
    name: 'Phase 6B Task 1',
    mediaAssets: [
      MediaAsset(
        id: 'asset-v1',
        path: 'C:/media/v1.mp4',
        type: 'video',
        durationSeconds: 4.0,
        isMissing: true,
      ),
      MediaAsset(
        id: 'asset-a1',
        path: 'C:/media/a1.mp3',
        type: 'audio',
        durationSeconds: 3.0,
        isMissing: true,
      ),
      MediaAsset(
        id: 'asset-i1',
        path: 'C:/media/img1.png',
        type: 'image',
        durationSeconds: 0.0,
        isMissing: true,
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 't-vid',
        type: 'video',
        isLocked: lockVideo,
        clips: videoClips ?? [],
      ),
      if (includeAudioTrack)
        TimelineTrack(
          id: 't-aud',
          type: 'audio',
          isLocked: lockAudio,
          clips: audioClips ?? [],
        ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 6B Task 1 - Overlap-Safe & Lock-Safe Clip Placement', () {
    test('1. Insertion into an empty track places clip at playhead and selects it', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPlacementProject();
      controller.setProject(project);
      controller.setPlayheadPosition(2.5);

      final videoAsset = project.mediaAssets[0];
      final inserted = controller.insertAssetAtPlayhead(videoAsset);

      expect(inserted, isNotNull);
      expect(project.tracks[0].clips.length, equals(1));
      expect(inserted!.timelineStartTime, equals(2.5));
      expect(inserted.sourceDuration, equals(4.0));
      expect(controller.selectedClipId, equals(inserted.id));
      expect(controller.history.canUndo, isTrue);

      // Image asset defaults to 5.0s fallback when asset.durationSeconds == 0.0
      controller.setPlayheadPosition(10.0);
      final imageInserted = controller.insertAssetAtPlayhead(project.mediaAssets[2]);
      expect(imageInserted, isNotNull);
      expect(imageInserted!.timelineStartTime, equals(10.0));
      expect(imageInserted.sourceDuration, equals(5.0));
      expect(controller.selectedClipId, equals(imageInserted.id));
    });

    test('2. Insertion into a track containing clips avoids overlap and shifts forward cleanly', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPlacementProject(
        videoClips: [
          TimelineClip(
            id: 'c1',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 0.0,
            sourceDuration: 10.0,
            playbackSpeed: 2.0, // timelineDuration == 5.0 -> ends at 5.0
          ),
          TimelineClip(
            id: 'c2',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 5.0,
            sourceDuration: 4.0, // ends at 9.0
          ),
        ],
      );
      controller.setProject(project);
      controller.setPlayheadPosition(2.0); // Overlaps c1

      final inserted = controller.insertAssetAtPlayhead(project.mediaAssets[0]); // 4.0s
      expect(inserted, isNotNull);
      expect(inserted!.timelineStartTime, equals(9.0));
      expect(
        controller.hasOverlapOnTrack(project.tracks[0], inserted),
        isFalse,
      );
      expect(controller.selectedClipId, equals(inserted.id));
    });

    testWidgets('2b. Media Library quick-add via VideoEditorScreen avoids overlap and selects clip', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createPlacementProject(
        videoClips: [
          TimelineClip(
            id: 'v-existing',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 0.0,
            sourceDuration: 4.0,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            backendService: _FakeBackendService(),
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final v1CardRow = find.ancestor(
        of: find.text('v1.mp4'),
        matching: find.byType(Row),
      );
      final quickAddBtn = find.descendant(
        of: v1CardRow,
        matching: find.byIcon(Icons.add_circle_outline),
      ).first;
      await tester.tap(quickAddBtn);
      await tester.pumpAndSettle();

      final videoTrack = project.tracks.firstWhere((t) => t.type == 'video');
      expect(videoTrack.clips.length, equals(2));
      expect(videoTrack.clips[1].timelineStartTime, equals(4.0));
      expect(find.text('Properties: VIDEO'), findsOneWidget);
    });

    test('3. Drop placement fits beside and between existing clips cleanly', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      controller.toggleSnapping(); // Disable snapping to isolate pure drop placement
      expect(controller.isSnappingEnabled, isFalse);

      final project = _createPlacementProject(
        videoClips: [
          TimelineClip(
            id: 'c1',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 0.0,
            sourceDuration: 5.0,
          ),
          TimelineClip(
            id: 'c2',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 10.0,
            sourceDuration: 5.0,
          ),
        ],
      );
      controller.setProject(project);
      final videoTrack = project.tracks[0];

      // 3a. Exact fit inside [5.0..10.0] gap with a 5.0s asset
      final exactFiveSecAsset = MediaAsset(
        id: 'asset-5s',
        path: 'C:/media/five.mp4',
        type: 'video',
        durationSeconds: 5.0,
      );
      final exactClip = controller.insertAssetOnTrack(
        exactFiveSecAsset,
        videoTrack,
        desiredStartTime: 4.6, // Overlaps c1 slightly -> fits into exact [5.0..10.0] gap
        snap: false,
        allowShiftBackward: true,
      );
      expect(exactClip, isNotNull);
      expect(exactClip!.timelineStartTime, equals(5.0));

      // Reset to [0..5] and [10..15]
      controller.undo();
      expect(videoTrack.clips.length, equals(2));

      // 3b. Drop 4.0s asset at 8.5 (overlaps c2 [10..15]) -> shifts back into [6.0..10.0] between c1 and c2
      final betweenClip = controller.insertAssetOnTrack(
        project.mediaAssets[0], // 4.0s
        videoTrack,
        desiredStartTime: 8.5,
        snap: false,
        allowShiftBackward: true,
      );
      expect(betweenClip, isNotNull);
      expect(betweenClip!.timelineStartTime, equals(6.0));
      expect(controller.hasOverlapOnTrack(videoTrack, betweenClip), isFalse);

      // 3c. Drop another 4.0s asset at 7.0 (remaining [5..6] gap is only 1.0s) -> places beside c2 at 15.0
      final afterClip = controller.insertAssetOnTrack(
        project.mediaAssets[0], // 4.0s
        videoTrack,
        desiredStartTime: 7.0,
        snap: false,
        allowShiftBackward: true,
      );
      expect(afterClip, isNotNull);
      expect(afterClip!.timelineStartTime, equals(15.0));
      expect(controller.hasOverlapOnTrack(videoTrack, afterClip), isFalse);
    });

    testWidgets('3b. DragTarget widget drop onto TimelineTrackWidget places non-overlapping clip and clears snap guide', (tester) async {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPlacementProject(
        videoClips: [
          TimelineClip(
            id: 'c1',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 0.0,
            sourceDuration: 4.0,
          ),
        ],
      );
      controller.setProject(project);
      final videoTrack = project.tracks[0];
      final dragAsset = project.mediaAssets[0]; // 4.0s

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Draggable<MediaAsset>(
                  data: dragAsset,
                  dragAnchorStrategy: pointerDragAnchorStrategy,
                  feedback: const Material(
                    child: SizedBox(width: 40, height: 20),
                  ),
                  child: Container(
                    key: const ValueKey('drag_source'),
                    width: 80,
                    height: 30,
                    color: Colors.blueGrey,
                  ),
                ),
                SizedBox(
                  width: 800,
                  height: 60,
                  child: TimelineTrackWidget(
                    track: videoTrack,
                    controller: controller,
                    pixelsPerSecond: 100.0,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Drop near x = 200 (2.0s, inside c1 [0..4.0]) -> must shift beside c1 at 4.0s
      final sourceCenter = tester.getCenter(find.byKey(const ValueKey('drag_source')));
      final trackTopLeft = tester.getTopLeft(find.byType(TimelineTrackWidget));
      final gesture = await tester.startGesture(sourceCenter);
      await tester.pump();
      await gesture.moveBy(const Offset(0.0, 20.0));
      await tester.pump();
      await gesture.moveTo(trackTopLeft + const Offset(200.0, 30.0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(videoTrack.clips.length, equals(2));
      expect(videoTrack.clips[1].timelineStartTime, equals(4.0));
      expect(controller.selectedClipId, equals(videoTrack.clips[1].id));
      expect(controller.snapGuideNotifier.value, isNull);
    });

    test('4. Duplication skips occupied timeline space and keeps batch duplicates non-overlapping', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final c1 = TimelineClip(
        id: 'c1',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 0.0,
        sourceDuration: 6.0,
        playbackSpeed: 2.0, // timelineDuration = 3.0 -> [0..3]
      );
      final c2 = TimelineClip(
        id: 'c2',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 3.0,
        sourceDuration: 2.0, // [3..5]
      );
      final c3 = TimelineClip(
        id: 'c3',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 8.5,
        sourceDuration: 4.0, // [8.5..12.5] -> leaves 3.5s gap [5.0..8.5]
      );

      final project = _createPlacementProject(videoClips: [c1, c2, c3]);
      controller.setProject(project);
      final videoTrack = project.tracks[0];

      // Duplicate c1 (3.0s): space [3..5] occupied by c2, fits cleanly in [5.0..8.5] gap at 5.0!
      controller.selectClip('c1');
      controller.duplicateSelectedClip();
      expect(videoTrack.clips.length, equals(4));

      final dup1 = controller.getSelectedClip()!;
      expect(dup1.playbackSpeed, equals(2.0));
      expect(dup1.timelineStartTime, equals(5.0));
      expect(controller.hasOverlapOnTrack(videoTrack, dup1), isFalse);

      // Select c1 and c2 together and batch-duplicate: remaining gap [8..8.5] is 0.5s,
      // so both duplicates must land after c3 without overlapping c3 or each other!
      controller.selectClip('c1');
      controller.selectClip('c2', toggle: true);
      final batchDups = controller.duplicateSelectedClips();
      expect(batchDups.length, equals(2));
      expect(batchDups[0].timelineStartTime, equals(12.5)); // [12.5..15.5]
      expect(batchDups[1].timelineStartTime, equals(15.5)); // [15.5..17.5]
      for (final dup in batchDups) {
        expect(controller.hasOverlapOnTrack(videoTrack, dup), isFalse);
      }
    });

    test('4b. Direct DuplicateClipCommand avoids overlapping adjacent clips and undoes cleanly', () {
      final c1 = TimelineClip(
        id: 'c1',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 0.0,
        sourceDuration: 4.0,
      );
      final c2 = TimelineClip(
        id: 'c2',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 4.0,
        sourceDuration: 3.0,
      );
      final track = TimelineTrack(id: 't-v', type: 'video', clips: [c1, c2]);

      final cmd = DuplicateClipCommand(track: track, originalClip: c1);
      cmd.execute();

      expect(track.clips.length, equals(3));
      expect(cmd.duplicatedClip.timelineStartTime, equals(7.0));
      expect(
        TimelinePlacement.hasOverlap(
          track,
          cmd.duplicatedClip.timelineStartTime,
          cmd.duplicatedClip.timelineDuration,
          excludeClipId: cmd.duplicatedClip.id,
        ),
        isFalse,
      );

      cmd.undo();
      expect(track.clips.length, equals(2));
      expect(track.clips.map((c) => c.id).toList(), equals(['c1', 'c2']));
    });

    test('5. Locked track rejects insertion, drop, and duplication (plus track compatibility)', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final lockedClip = TimelineClip(
        id: 'c-locked',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 0.0,
        sourceDuration: 4.0,
      );
      final project = _createPlacementProject(
        lockVideo: true,
        lockAudio: true,
        includeAudioTrack: false, // Also verifies audio asset won't fall back to video track
        videoClips: [lockedClip],
      );
      controller.setProject(project);
      final lockedVideoTrack = project.tracks[0];

      // Quick-add onto locked video track rejected
      expect(controller.insertAssetAtPlayhead(project.mediaAssets[0]), isNull);
      expect(lockedVideoTrack.clips.length, equals(1));
      expect(controller.history.canUndo, isFalse);

      // Quick-add audio asset with no audio track rejected (no fallback to video track!)
      expect(controller.insertAssetAtPlayhead(project.mediaAssets[1]), isNull);
      expect(lockedVideoTrack.clips.length, equals(1));

      // Drop onto locked track rejected
      expect(
        controller.insertAssetOnTrack(
          project.mediaAssets[0],
          lockedVideoTrack,
          desiredStartTime: 10.0,
        ),
        isNull,
      );
      expect(lockedVideoTrack.clips.length, equals(1));

      // Incompatible asset onto unlocked audio track rejected (image on audio)
      final unlockedAudioTrack = TimelineTrack(id: 't-a-unlocked', type: 'audio', clips: []);
      project.tracks.add(unlockedAudioTrack);
      expect(
        controller.insertAssetOnTrack(
          project.mediaAssets[2], // image
          unlockedAudioTrack,
          desiredStartTime: 0.0,
        ),
        isNull,
      );
      expect(unlockedAudioTrack.clips, isEmpty);

      // Duplication on locked track rejected at controller boundary
      controller.selectClip('c-locked');
      expect(controller.duplicateSelectedClips(), isEmpty);
      controller.duplicateSelectedClip();
      expect(lockedVideoTrack.clips.length, equals(1));
      expect(controller.history.canUndo, isFalse);
    });

    testWidgets('5b. VideoEditorScreen quick-add onto locked track rejects cleanly with SnackBar', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createPlacementProject(lockVideo: true);

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            backendService: _FakeBackendService(),
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final v1CardRow = find.ancestor(
        of: find.text('v1.mp4'),
        matching: find.byType(Row),
      );
      final quickAddBtn = find.descendant(
        of: v1CardRow,
        matching: find.byIcon(Icons.add_circle_outline),
      ).first;
      await tester.tap(quickAddBtn);
      await tester.pumpAndSettle();

      expect(project.tracks.first.clips, isEmpty);
      expect(find.text('Video track is locked.'), findsOneWidget);
    });

    test('6. Undo/redo after successful insertion, drop, and duplication restores exact timeline state', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPlacementProject();
      controller.setProject(project);
      final track = project.tracks[0];

      // Step 1: Insert at playhead (0.0)
      final clip1 = controller.insertAssetAtPlayhead(project.mediaAssets[0]);
      expect(clip1, isNotNull);
      expect(track.clips.length, equals(1));

      // Step 2: Drop overlapping at 1.0 -> placed at 4.0
      final clip2 = controller.insertAssetOnTrack(
        project.mediaAssets[0],
        track,
        desiredStartTime: 1.0,
      );
      expect(clip2, isNotNull);
      expect(clip2!.timelineStartTime, equals(4.0));

      // Step 3: Duplicate clip1 -> skips clip2 [4..8] -> placed at 8.0
      controller.selectClip(clip1!.id);
      final dups = controller.duplicateSelectedClips();
      expect(dups.length, equals(1));
      expect(dups.first.timelineStartTime, equals(8.0));
      expect(track.clips.length, equals(3));

      // Undo Step 3
      controller.undo();
      expect(track.clips.map((c) => c.id).toList(), equals([clip1.id, clip2.id]));

      // Undo Step 2
      controller.undo();
      expect(track.clips.map((c) => c.id).toList(), equals([clip1.id]));

      // Undo Step 1
      controller.undo();
      expect(track.clips, isEmpty);
      expect(controller.selectedClipId, isNull);
      expect(controller.history.canUndo, isFalse);

      // Redo all 3 steps
      controller.redo();
      expect(track.clips.length, equals(1));
      controller.redo();
      expect(track.clips.length, equals(2));
      expect(track.clips[1].timelineStartTime, equals(4.0));
      controller.redo();
      expect(track.clips.length, equals(3));
      expect(track.clips.any((c) => c.timelineStartTime == 8.0), isTrue);
    });

    test('7. Rejection when no valid placement is available leaves track and history untouched', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final c1 = TimelineClip(
        id: 'c1',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 0.0,
        sourceDuration: 4.0,
      );
      final c2 = TimelineClip(
        id: 'c2',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 6.0,
        sourceDuration: 4.0,
      );
      final project = _createPlacementProject(videoClips: [c1, c2]);
      controller.setProject(project);
      final videoTrack = project.tracks[0];

      // Remaining gap [4..6] is 2.0s; bounded timeline maxEndTime = 11.0 leaves only [10..11] = 1.0s.
      // Placing a 4.0s clip cannot fit anywhere in [0.0, 11.0].
      expect(
        controller.insertAssetAtPlayhead(
          project.mediaAssets[0],
          maxEndTime: 11.0,
        ),
        isNull,
      );
      expect(
        controller.insertAssetOnTrack(
          project.mediaAssets[0],
          videoTrack,
          desiredStartTime: 5.0,
          maxEndTime: 11.0,
        ),
        isNull,
      );
      controller.selectClip('c1');
      expect(controller.duplicateSelectedClips(maxEndTime: 11.0), isEmpty);

      // Invalid/degenerate parameters
      expect(
        controller.findNonOverlappingStartTime(
          track: videoTrack,
          desiredStartTime: double.nan,
          duration: 4.0,
        ),
        isNull,
      );
      expect(
        controller.findNonOverlappingStartTime(
          track: videoTrack,
          desiredStartTime: 0.0,
          duration: 0.0,
        ),
        isNull,
      );

      expect(videoTrack.clips.length, equals(2));
      expect(controller.history.canUndo, isFalse);
    });

    test('8. Bounded batch duplication is atomic when a later selected clip cannot fit', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final c1 = TimelineClip(
        id: 'c1',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 0.0,
        sourceDuration: 3.0, // [0..3]
      );
      final c2 = TimelineClip(
        id: 'c2',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 3.0,
        sourceDuration: 5.0, // [3..8]
      );
      final a1 = TimelineClip(
        id: 'a1',
        mediaAssetId: 'asset-a1',
        timelineStartTime: 0.0,
        sourceDuration: 9.0, // [0..9] on audio track -> dup needs 18.0
      );
      final project = _createPlacementProject(
        videoClips: [c1, c2],
        audioClips: [a1],
      );
      controller.setProject(project);
      final videoTrack = project.tracks[0];
      final audioTrack = project.tracks[1];

      // Same-track batch: dup(c1) fits in [8..11], leaving only 1.0s before maxEndTime=12.0 for 5.0s c2
      controller.selectClip('c1');
      controller.selectClip('c2', toggle: true);
      expect(controller.duplicateSelectedClips(maxEndTime: 12.0), isEmpty);
      expect(videoTrack.clips.map((c) => c.id).toList(), equals(['c1', 'c2']));
      expect(controller.selectedClipIds, equals({'c1', 'c2'}));
      expect(controller.selectedClipId, equals('c2'));
      expect(controller.history.canUndo, isFalse);

      // Cross-track batch: c1 fits on video within maxEndTime=12.0, a1 cannot fit on audio
      controller.selectClip('c1');
      controller.selectClip('a1', toggle: true);
      expect(controller.duplicateSelectedClips(maxEndTime: 12.0), isEmpty);
      expect(videoTrack.clips.length, equals(2));
      expect(audioTrack.clips.length, equals(1));
      expect(controller.selectedClipIds, equals({'c1', 'a1'}));
      expect(controller.history.canUndo, isFalse);
    });

    test('9. DuplicateClipCommand undo and redo remain symmetric after track lock', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final c1 = TimelineClip(
        id: 'c1',
        mediaAssetId: 'asset-v1',
        timelineStartTime: 0.0,
        sourceDuration: 4.0,
      );
      final project = _createPlacementProject(videoClips: [c1]);
      controller.setProject(project);
      final videoTrack = project.tracks[0];

      // Duplicate while unlocked
      controller.selectClip('c1');
      final dups = controller.duplicateSelectedClips();
      expect(dups.length, equals(1));
      final dupId = dups.first.id;
      expect(videoTrack.clips.length, equals(2));

      // Lock track after duplication
      controller.toggleTrackLock(videoTrack);
      expect(videoTrack.isLocked, isTrue);

      // New user duplication action on locked track is still rejected at controller boundary
      controller.selectClip('c1');
      expect(controller.duplicateSelectedClips(), isEmpty);
      expect(videoTrack.clips.length, equals(2));

      // Undo removes duplicate; Redo restores duplicate symmetrically despite lock state
      controller.undo();
      expect(videoTrack.clips.map((c) => c.id).toList(), equals(['c1']));

      controller.redo();
      expect(videoTrack.clips.map((c) => c.id).toList(), equals(['c1', dupId]));
      expect(videoTrack.clips[1].timelineStartTime, equals(4.0));
    });
  });
}
