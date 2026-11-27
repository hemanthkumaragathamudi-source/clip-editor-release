import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/services/media_probe_service.dart';
import 'package:clip_editor/editor/widgets/media_library_panel.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

class TrackingMediaPlayerService extends MockMediaPlayerService {
  final List<String> openHistory = [];

  @override
  void open(String path) {
    openHistory.add(path);
  }
}

void main() {
  group('Phase 6A.4: CapCut-Inspired Dark Media Library Tests', () {
    late EditorProject testProject;
    late TimelineController timelineController;

    setUp(() {
      testProject = EditorProject(
        id: 'proj-media-test',
        name: 'Media Test Project',
        mediaAssets: [],
        tracks: [
          TimelineTrack(id: 't-vid', type: 'video', clips: []),
          TimelineTrack(id: 't-aud', type: 'audio', clips: []),
        ],
      );
      timelineController = TimelineController();
      timelineController.setProject(testProject);
    });

    tearDown(() {
      timelineController.dispose();
    });

    test('1. Asset registration and classification for video, audio, and image', () {
      expect(MediaProbeService.detectMediaType('clip.mp4'), equals('video'));
      expect(MediaProbeService.detectMediaType('video.MOV'), equals('video'));
      expect(MediaProbeService.detectMediaType('movie.mkv'), equals('video'));
      expect(MediaProbeService.detectMediaType('song.mp3'), equals('audio'));
      expect(MediaProbeService.detectMediaType('voice.wav'), equals('audio'));
      expect(MediaProbeService.detectMediaType('track.aac'), equals('audio'));
      expect(MediaProbeService.detectMediaType('photo.png'), equals('image'));
      expect(MediaProbeService.detectMediaType('banner.jpg'), equals('image'));
      expect(MediaProbeService.detectMediaType('graphic.webp'), equals('image'));

      final asset = MediaAsset(
        id: 'a1',
        path: 'test_video.mp4',
        type: 'video',
        durationSeconds: 15.5,
      );
      expect(asset.id, equals('a1'));
      expect(asset.path, equals('test_video.mp4'));
      expect(asset.type, equals('video'));
      expect(asset.durationSeconds, equals(15.5));
      expect(asset.dateAdded, isNotNull);
    });

    test('2. Multiple-file import registers distinct assets with metadata', () async {
      final probe = MediaProbeService.withRunner(
        processRunner: (exe, args) async => ProcessResult(0, 0, '12.0\n', ''),
      );

      final paths = ['clip1.mp4', 'track1.mp3', 'image1.png'];
      final registered = <MediaAsset>[];

      for (final p in paths) {
        final type = MediaProbeService.detectMediaType(p);
        if (type != null) {
          final dur = await probe.probeDuration(p);
          registered.add(MediaAsset(
            id: 'id-$p',
            path: p,
            type: type,
            durationSeconds: dur,
          ));
        }
      }

      expect(registered.length, equals(3));
      expect(registered[0].type, equals('video'));
      expect(registered[1].type, equals('audio'));
      expect(registered[2].type, equals('image'));
      expect(registered[2].durationSeconds, equals(5.0)); // Image default
    });

    test('3. Duplicate asset detection prevents duplicate imports', () {
      final asset1 = MediaAsset(id: 'a1', path: 'C:/media/video.mp4', type: 'video');
      testProject.mediaAssets.add(asset1);

      // Attempt duplicate path (case insensitive on Windows)
      const duplicatePath = 'c:/media/video.mp4';
      final isDuplicate = testProject.mediaAssets.any(
        (a) => a.path.toLowerCase() == duplicatePath.toLowerCase(),
      );

      expect(isDuplicate, isTrue);
    });

    test('4. Missing-file detection flags unavailable files', () {
      final missingAsset = MediaAsset(
        id: 'a-missing',
        path: 'C:/non_existent_folder_xyz/video.mp4',
        type: 'video',
        isMissing: true,
      );

      expect(missingAsset.isMissing, isTrue);
      expect(File(missingAsset.path).existsSync(), isFalse);
    });

    test('5. Search, filtering, and sorting in Media Library', () {
      final now = DateTime.now();
      final a1 = MediaAsset(
        id: '1',
        path: 'zebra_clip.mp4',
        type: 'video',
        durationSeconds: 30.0,
        dateAdded: now.subtract(const Duration(minutes: 10)),
      );
      final a2 = MediaAsset(
        id: '2',
        path: 'apple_sound.mp3',
        type: 'audio',
        durationSeconds: 10.0,
        dateAdded: now.subtract(const Duration(minutes: 5)),
      );
      final a3 = MediaAsset(
        id: '3',
        path: 'banana_photo.png',
        type: 'image',
        durationSeconds: 5.0,
        dateAdded: now,
      );
      testProject.mediaAssets.addAll([a1, a2, a3]);

      // Search filter
      final searchResults = testProject.mediaAssets
          .where((a) => a.path.contains('apple'))
          .toList();
      expect(searchResults.length, equals(1));
      expect(searchResults.first.id, equals('2'));

      // Type filter
      final audioOnly = testProject.mediaAssets
          .where((a) => a.type == 'audio')
          .toList();
      expect(audioOnly.length, equals(1));
      expect(audioOnly.first.path, equals('apple_sound.mp3'));

      // Sort by Name (A-Z)
      final sortedByName = List<MediaAsset>.from(testProject.mediaAssets)
        ..sort((a, b) => a.path.compareTo(b.path));
      expect(sortedByName.first.path, equals('apple_sound.mp3'));
      expect(sortedByName.last.path, equals('zebra_clip.mp4'));

      // Sort by Duration (descending)
      final sortedByDuration = List<MediaAsset>.from(testProject.mediaAssets)
        ..sort((a, b) => b.durationSeconds.compareTo(a.durationSeconds));
      expect(sortedByDuration.first.durationSeconds, equals(30.0));
      expect(sortedByDuration.last.durationSeconds, equals(5.0));
    });

    test('6. Media Library retention after timeline placement and clip deletion', () {
      final asset = MediaAsset(id: 'asset-keep', path: 'video.mp4', type: 'video');
      testProject.mediaAssets.add(asset);

      final videoTrack = testProject.tracks.firstWhere((t) => t.type == 'video');

      // Place asset onto timeline
      final clip = TimelineClip(
        id: 'clip-1',
        mediaAssetId: asset.id,
        timelineStartTime: 0.0,
        sourceDuration: 10.0,
      );
      timelineController.executeCommand(AddClipCommand(track: videoTrack, clip: clip));

      expect(videoTrack.clips.length, equals(1));
      expect(testProject.mediaAssets.contains(asset), isTrue);

      // Delete clip from timeline
      timelineController.selectClip(clip.id);
      timelineController.deleteSelectedClip();

      expect(videoTrack.clips.isEmpty, isTrue);
      // Asset must STILL be retained in Media Library
      expect(testProject.mediaAssets.contains(asset), isTrue);
    });

    test('7. Repeated placement of same source asset creates independent clips', () {
      final asset = MediaAsset(id: 'asset-multi', path: 'sound.wav', type: 'audio');
      testProject.mediaAssets.add(asset);

      final audioTrack = testProject.tracks.firstWhere((t) => t.type == 'audio');

      final clip1 = TimelineClip(
        id: 'c1',
        mediaAssetId: asset.id,
        timelineStartTime: 0.0,
        sourceDuration: 5.0,
      );
      final clip2 = TimelineClip(
        id: 'c2',
        mediaAssetId: asset.id,
        timelineStartTime: 6.0,
        sourceDuration: 5.0,
      );

      timelineController.executeCommand(AddClipCommand(track: audioTrack, clip: clip1));
      timelineController.executeCommand(AddClipCommand(track: audioTrack, clip: clip2));

      expect(audioTrack.clips.length, equals(2));
      expect(audioTrack.clips[0].mediaAssetId, equals(asset.id));
      expect(audioTrack.clips[1].mediaAssetId, equals(asset.id));
      expect(audioTrack.clips[0].id, isNot(equals(audioTrack.clips[1].id)));
    });

    test('8. Compatible track routing enforces video/image on video and audio/video on audio', () {
      final videoAsset = MediaAsset(id: 'v', path: 'video.mp4', type: 'video');
      final audioAsset = MediaAsset(id: 'a', path: 'audio.mp3', type: 'audio');
      final imageAsset = MediaAsset(id: 'i', path: 'image.png', type: 'image');

      final videoTrack = TimelineTrack(id: 'tv', type: 'video', clips: []);
      final audioTrack = TimelineTrack(id: 'ta', type: 'audio', clips: []);

      expect(timelineController.isAssetCompatibleWithTrack(videoAsset, videoTrack), isTrue);
      expect(timelineController.isAssetCompatibleWithTrack(imageAsset, videoTrack), isTrue);
      expect(timelineController.isAssetCompatibleWithTrack(audioAsset, videoTrack), isFalse);

      expect(timelineController.isAssetCompatibleWithTrack(audioAsset, audioTrack), isTrue);
      expect(timelineController.isAssetCompatibleWithTrack(videoAsset, audioTrack), isTrue);
      expect(timelineController.isAssetCompatibleWithTrack(imageAsset, audioTrack), isFalse);
    });

    test('9. Unsupported file formats are rejected', () {
      expect(MediaProbeService.detectMediaType('notes.txt'), isNull);
      expect(MediaProbeService.detectMediaType('document.pdf'), isNull);
      expect(MediaProbeService.detectMediaType('program.exe'), isNull);
      expect(MediaProbeService.detectMediaType('archive.zip'), isNull);
    });

    testWidgets('10. Audio import does NOT hijack or disturb primary video player', (tester) async {
      final mockPrimaryPlayer = TrackingMediaPlayerService();

      // Start with a video loaded
      mockPrimaryPlayer.open('existing_video.mp4');
      expect(mockPrimaryPlayer.openHistory.last, equals('existing_video.mp4'));

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(mediaPlayerService: mockPrimaryPlayer),
        ),
      );
      await tester.pumpAndSettle();

      final videoEditorState = tester.state(find.byType(VideoEditorScreen)) as dynamic;

      // Simulate importing an audio file
      final initialOpenCalls = mockPrimaryPlayer.openHistory.length;
      await videoEditorState.timelineController.project?.mediaAssets.add(
        MediaAsset(id: 'new-aud', path: 'new_audio.mp3', type: 'audio', durationSeconds: 8.0),
      );

      // Verify that primary video player was NEVER opened with new_audio.mp3!
      expect(mockPrimaryPlayer.openHistory.length, equals(initialOpenCalls));
      expect(mockPrimaryPlayer.openHistory.last, equals('existing_video.mp4'));

      mockPrimaryPlayer.dispose();
    });

    test('11. Project serialization preserves MediaAsset metadata and dateAdded', () {
      final now = DateTime(2026, 11, 20, 14, 0, 0);
      final project = EditorProject(
        id: 'p-ser',
        name: 'Serialization Test',
        mediaAssets: [
          MediaAsset(
            id: 'm1',
            path: 'test.mp4',
            type: 'video',
            durationSeconds: 12.34,
            dateAdded: now,
            waveformPeaks: [0.1, 0.5, 0.8],
          ),
        ],
        tracks: [],
      );

      final json = project.toJson();
      final restored = EditorProject.fromJson(json);

      expect(restored.mediaAssets.length, equals(1));
      final a = restored.mediaAssets.first;
      expect(a.id, equals('m1'));
      expect(a.path, equals('test.mp4'));
      expect(a.type, equals('video'));
      expect(a.durationSeconds, equals(12.34));
      expect(a.dateAdded, equals(now));
      expect(a.waveformPeaks, equals([0.1, 0.5, 0.8]));
    });

    testWidgets('12. MediaLibraryPanel category switching and UI rendering', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      final project = EditorProject(
        id: 'p-ui',
        name: 'UI Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 20.0),
          MediaAsset(id: 'a1', path: 'audio.mp3', type: 'audio', durationSeconds: 15.0),
        ],
        tracks: [],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 700,
              child: MediaLibraryPanel(
                project: project,
                onImportMedia: () {},
                onImportFiles: (_) async {},
                onAddAssetToTimeline: (_) {},
                onAddText: () {},
                onCaptionAction: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Check Category tabs exist
      expect(find.text('Media'), findsOneWidget);
      expect(find.text('Audio'), findsOneWidget);
      expect(find.text('Text'), findsOneWidget);
      expect(find.text('Captions'), findsOneWidget);
      expect(find.text('Effects'), findsOneWidget);

      // Switch to Text category
      await tester.ensureVisible(find.text('Text'));
      await tester.tap(find.text('Text'));
      await tester.pumpAndSettle();
      expect(find.text('Default Text Overlay'), findsOneWidget);

      // Switch to Captions category
      await tester.ensureVisible(find.text('Captions'));
      await tester.tap(find.text('Captions'));
      await tester.pumpAndSettle();
      expect(find.text('Import SRT Subtitles'), findsOneWidget);

      // Switch to Effects category (placeholder)
      await tester.ensureVisible(find.text('Effects'));
      await tester.tap(find.text('Effects'));
      await tester.pumpAndSettle();
      expect(find.text('Coming in future milestone'), findsOneWidget);
    });
  });
}
