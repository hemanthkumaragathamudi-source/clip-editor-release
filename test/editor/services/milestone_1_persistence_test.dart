import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/services/media_probe_service.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

class RecordingMockMediaPlayerService extends MockMediaPlayerService {
  final List<String> openCalls = [];
  final List<String> pauseCalls = [];

  @override
  void open(String path) {
    openCalls.add(path);
  }

  @override
  void pause() {
    pauseCalls.add('pause');
  }
}

void main() {
  group('Milestone 1 — Project Persistence and Open/Save UX Modernization Tests', () {
    late Directory tempDir;
    late ProjectStorageService storageService;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('milestone_1_test_');
      storageService = ProjectStorageService();
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    // 1. Loading directly from a .json file
    test('1. Loading directly from a .json file', () async {
      final project = EditorProject(
        id: 'proj-direct-file',
        name: 'Direct File Project',
        mediaAssets: [],
        tracks: [
          TimelineTrack(id: 't1', type: 'video', clips: []),
        ],
      );

      final customFilePath = p.join(tempDir.path, 'my_custom_project.json');
      await storageService.saveProject(project, customFilePath);

      expect(await File(customFilePath).exists(), isTrue);

      final loaded = await storageService.loadProject(customFilePath);
      expect(loaded, isNotNull);
      expect(loaded!.id, equals('proj-direct-file'));
      expect(loaded.name, equals('Direct File Project'));
      expect(loaded.tracks.length, equals(1));
    });

    // 2. Loading from the parent project directory
    test('2. Loading from the parent project directory (project.json and .clipproj fallback)', () async {
      // 2a. Default project.json in directory
      final project = EditorProject(
        id: 'proj-dir-load',
        name: 'Directory Load Project',
        mediaAssets: [],
        tracks: [],
      );

      await storageService.saveProject(project, tempDir.path);
      expect(await File(p.join(tempDir.path, 'project.json')).exists(), isTrue);

      final loadedFromDir = await storageService.loadProject(tempDir.path);
      expect(loadedFromDir, isNotNull);
      expect(loadedFromDir!.id, equals('proj-dir-load'));

      // 2b. Directory containing .clipproj instead of project.json
      final clipprojSubdir = Directory(p.join(tempDir.path, 'clipproj_dir'));
      await clipprojSubdir.create();
      final clipprojFile = File(p.join(clipprojSubdir.path, 'sample.clipproj'));
      await clipprojFile.writeAsString(jsonEncode({
        'id': 'clipproj-id',
        'name': 'Clipproj Project',
        'formatVersion': 1,
        'mediaAssets': [],
        'tracks': [],
      }));

      final loadedClipproj = await storageService.loadProject(clipprojSubdir.path);
      expect(loadedClipproj, isNotNull);
      expect(loadedClipproj!.id, equals('clipproj-id'));
    });

    // 3. Invalid JSON handling
    test('3. Invalid JSON handling throws descriptive FormatException', () async {
      final corruptedFile = File(p.join(tempDir.path, 'corrupted.json'));
      await corruptedFile.writeAsString('{ "id": "test", broken json ...');

      expect(
        () => storageService.loadProject(corruptedFile.path),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('Invalid JSON syntax in project file'),
        )),
      );
    });

    // 4. Unsupported project format handling
    test('4. Unsupported project format and corrupted schema handling', () async {
      // 4a. Unsupported future formatVersion
      final futureVersionFile = File(p.join(tempDir.path, 'future.json'));
      await futureVersionFile.writeAsString(jsonEncode({
        'id': 'future-id',
        'name': 'Future Project',
        'formatVersion': 99,
        'mediaAssets': [],
        'tracks': [],
      }));

      expect(
        () => storageService.loadProject(futureVersionFile.path),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('Unsupported project format version: 99'),
        )),
      );

      // 4b. Root is not a JSON object
      final arrayFile = File(p.join(tempDir.path, 'array.json'));
      await arrayFile.writeAsString(jsonEncode(['item1', 'item2']));

      expect(
        () => storageService.loadProject(arrayFile.path),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('root must be a JSON object'),
        )),
      );

      // 4c. Missing required fields
      final missingFieldsFile = File(p.join(tempDir.path, 'missing_id.json'));
      await missingFieldsFile.writeAsString(jsonEncode({
        'name': 'No ID Project',
      }));

      expect(
        () => storageService.loadProject(missingFieldsFile.path),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains("missing or invalid 'id'"),
        )),
      );
    });

    // 5. Relative media path recovery
    test('5. Relative media path recovery when original absolute path is missing', () async {
      // Create local file alongside the project file in tempDir
      final localMediaFile = File(p.join(tempDir.path, 'When_IRS_Takes_152k_Without_Warning_C01.mp4'));
      await localMediaFile.writeAsString('dummy mp4 content');

      // Create a project pointing to a different non-existent absolute path on D: drive
      final nonExistentOldPath = 'D:\\OldMachine\\Videos\\When_IRS_Takes_152k_Without_Warning_C01.mp4';
      final project = EditorProject(
        id: 'rel-recovery-proj',
        name: 'Relink Test',
        mediaAssets: [
          MediaAsset(
            id: 'asset-1',
            path: nonExistentOldPath,
            type: 'video',
            durationSeconds: 111.41,
          ),
        ],
        tracks: [],
      );

      final projectFilePath = p.join(tempDir.path, 'project.json');
      await storageService.saveProject(project, projectFilePath);

      // Load project from directory
      final loaded = await storageService.loadProject(tempDir.path);
      expect(loaded, isNotNull);
      final asset = loaded!.mediaAssets.first;

      // Assert path was safely updated to the local resolved path
      expect(asset.isMissing, isFalse);
      expect(asset.path, equals(localMediaFile.path));
    });

    // 6. Missing media preservation
    test('6. Missing media preservation preserves metadata without deleting asset', () async {
      final project = EditorProject(
        id: 'missing-preservation-proj',
        name: 'Preserve Missing Assets',
        mediaAssets: [
          MediaAsset(
            id: 'missing-asset-id',
            path: 'C:\\totally\\nonexistent\\ghost_file.mp4',
            type: 'video',
            durationSeconds: 88.5,
            waveformPeaks: [0.12, 0.45, 0.98],
          ),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'missing-asset-id',
                sourceStartTime: 0.0,
                sourceDuration: 88.5,
                timelineStartTime: 0.0,
              ),
            ],
          ),
        ],
      );

      final projectFilePath = p.join(tempDir.path, 'project.json');
      await storageService.saveProject(project, projectFilePath);

      final loaded = await storageService.loadProject(tempDir.path);
      expect(loaded, isNotNull);
      expect(loaded!.mediaAssets.length, equals(1));

      final asset = loaded.mediaAssets.first;
      expect(asset.isMissing, isTrue);
      expect(asset.id, equals('missing-asset-id'));
      expect(asset.durationSeconds, equals(88.5));
      expect(asset.waveformPeaks, equals([0.12, 0.45, 0.98]));

      // Verify track and clip were preserved
      expect(loaded.tracks.first.clips.length, equals(1));
      expect(loaded.tracks.first.clips.first.mediaAssetId, equals('missing-asset-id'));
    });

    // 7. Project-file drag-and-drop routing
    test('7. Project-file drag-and-drop classification logic', () async {
      final testPaths = [
        'C:\\projects\\my_edit.json',
        'C:\\projects\\my_film.clipproj',
        'C:\\media\\b-roll.mp4',
        'C:\\media\\voiceover.wav',
        'C:\\media\\photo.png',
      ];

      final projectFiles = <String>[];
      final mediaFiles = <String>[];

      for (final rawPath in testPaths) {
        final ext = p.extension(rawPath).toLowerCase();
        if (ext == '.json' || ext == '.clipproj') {
          projectFiles.add(rawPath);
        } else {
          mediaFiles.add(rawPath);
        }
      }

      // Assert project files are segregated
      expect(projectFiles, equals([
        'C:\\projects\\my_edit.json',
        'C:\\projects\\my_film.clipproj',
      ]));

      // Assert media files are segregated
      expect(mediaFiles, equals([
        'C:\\media\\b-roll.mp4',
        'C:\\media\\voiceover.wav',
        'C:\\media\\photo.png',
      ]));

      // Assert project files are NEVER recognized as media types
      for (final pf in projectFiles) {
        expect(MediaProbeService.detectMediaType(pf), isNull);
      }
    });

    // 8. Normal media drag-and-drop regression
    test('8. Normal media drag-and-drop detection regression', () {
      expect(MediaProbeService.detectMediaType('video.mp4'), equals('video'));
      expect(MediaProbeService.detectMediaType('clip.mov'), equals('video'));
      expect(MediaProbeService.detectMediaType('audio.mp3'), equals('audio'));
      expect(MediaProbeService.detectMediaType('music.wav'), equals('audio'));
      expect(MediaProbeService.detectMediaType('image.png'), equals('image'));
      expect(MediaProbeService.detectMediaType('project.json'), isNull);
      expect(MediaProbeService.detectMediaType('project.clipproj'), isNull);
    });

    // 9. Video playback refusing missing assets
    test('9. Video playback refusing missing assets and suppressing open() calls', () {
      final mockPlayer = RecordingMockMediaPlayerService();
      final timelineController = TimelineController();

      // Create asset marked missing or pointing to non-existent file
      final missingAsset = MediaAsset(
        id: 'asset-missing',
        path: 'C:\\does_not_exist\\missing_video.mp4',
        type: 'video',
        durationSeconds: 10.0,
        isMissing: true,
      );

      final project = EditorProject(
        id: 'test-proj',
        name: 'Missing Playback Test',
        mediaAssets: [missingAsset],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-missing',
                mediaAssetId: 'asset-missing',
                sourceStartTime: 0.0,
                sourceDuration: 10.0,
                timelineStartTime: 0.0,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);

      final playbackController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: mockPlayer,
      );

      // Playback tick at 1.0s where the missing clip is active
      playbackController.seek(1.0);

      // Assert open() was NEVER called for the missing asset!
      expect(mockPlayer.openCalls, isEmpty);
      expect(playbackController.activeAsset, isNotNull);
      expect(playbackController.activeAsset!.isMissing, isTrue);

      playbackController.dispose();
      timelineController.dispose();
    });

    // 10. Complete save and reopen restoration of video and audio tracks, trims, volume, and waveforms
    test('10. Save and reopen restoration of complete editing session', () async {
      final mediaFile1 = File(p.join(tempDir.path, 'video1.mp4'));
      await mediaFile1.writeAsString('video data');
      final mediaFile2 = File(p.join(tempDir.path, 'audio1.wav'));
      await mediaFile2.writeAsString('audio data');

      final asset1 = MediaAsset(
        id: 'asset-vid-1',
        path: mediaFile1.path,
        type: 'video',
        durationSeconds: 60.0,
        waveformPeaks: [0.1, 0.2, 0.3, 0.4, 0.5],
      );

      final asset2 = MediaAsset(
        id: 'asset-aud-1',
        path: mediaFile2.path,
        type: 'audio',
        durationSeconds: 30.0,
        waveformPeaks: [0.8, 0.7, 0.6],
      );

      final videoClip = TimelineClip(
        id: 'vc-1',
        mediaAssetId: 'asset-vid-1',
        sourceStartTime: 5.5,
        sourceDuration: 20.0,
        timelineStartTime: 2.0,
        posX: 10.0,
        posY: -5.0,
        scale: 1.2,
        rotation: 45.0,
        opacity: 0.85,
        playbackSpeed: 1.5,
        volume: 0.75,
        isMuted: false,
        fadeInSeconds: 1.0,
        fadeOutSeconds: 2.0,
      );

      final audioClip = TimelineClip(
        id: 'ac-1',
        mediaAssetId: 'asset-aud-1',
        sourceStartTime: 0.0,
        sourceDuration: 15.0,
        timelineStartTime: 5.0,
        volume: 0.5,
        isMuted: true,
        fadeInSeconds: 0.5,
        fadeOutSeconds: 0.5,
      );

      final originalProject = EditorProject(
        id: 'session-restore-proj',
        name: 'Full Restoration Session',
        formatVersion: 1,
        exportSettings: ExportSettings(
          format: 'mp4',
          resolutionWidth: 1920,
          resolutionHeight: 1080,
          fps: 60,
        ),
        mediaAssets: [asset1, asset2],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [videoClip],
            volume: 0.9,
            isLocked: true,
            isMuted: false,
            isHidden: false,
          ),
          TimelineTrack(
            id: 't-aud',
            type: 'audio',
            clips: [audioClip],
            volume: 0.6,
            isLocked: false,
            isMuted: true,
            isHidden: false,
          ),
        ],
      );

      final projectFilePath = p.join(tempDir.path, 'restoration_test.json');
      await storageService.saveProject(originalProject, projectFilePath);

      final restoredProject = await storageService.loadProject(projectFilePath);
      expect(restoredProject, isNotNull);

      // Verify Project Header
      expect(restoredProject!.id, equals('session-restore-proj'));
      expect(restoredProject.name, equals('Full Restoration Session'));
      expect(restoredProject.formatVersion, equals(1));
      expect(restoredProject.exportSettings?.fps, equals(60));
      expect(restoredProject.exportSettings?.resolutionWidth, equals(1920));
      expect(restoredProject.exportSettings?.resolutionHeight, equals(1080));

      // Verify Assets
      expect(restoredProject.mediaAssets.length, equals(2));
      final rAsset1 = restoredProject.mediaAssets[0];
      expect(rAsset1.id, equals('asset-vid-1'));
      expect(rAsset1.durationSeconds, equals(60.0));
      expect(rAsset1.waveformPeaks, equals([0.1, 0.2, 0.3, 0.4, 0.5]));
      expect(rAsset1.isMissing, isFalse);

      final rAsset2 = restoredProject.mediaAssets[1];
      expect(rAsset2.id, equals('asset-aud-1'));
      expect(rAsset2.waveformPeaks, equals([0.8, 0.7, 0.6]));
      expect(rAsset2.isMissing, isFalse);

      // Verify Tracks
      expect(restoredProject.tracks.length, equals(2));
      final rVidTrack = restoredProject.tracks[0];
      expect(rVidTrack.id, equals('t-vid'));
      expect(rVidTrack.volume, equals(0.9));
      expect(rVidTrack.isLocked, isTrue);
      expect(rVidTrack.isMuted, isFalse);

      final rAudTrack = restoredProject.tracks[1];
      expect(rAudTrack.id, equals('t-aud'));
      expect(rAudTrack.volume, equals(0.6));
      expect(rAudTrack.isMuted, isTrue);

      // Verify Video Clip Properties
      final rVidClip = rVidTrack.clips.first;
      expect(rVidClip.id, equals('vc-1'));
      expect(rVidClip.sourceStartTime, equals(5.5));
      expect(rVidClip.sourceDuration, equals(20.0));
      expect(rVidClip.timelineStartTime, equals(2.0));
      expect(rVidClip.posX, equals(10.0));
      expect(rVidClip.posY, equals(-5.0));
      expect(rVidClip.scale, equals(1.2));
      expect(rVidClip.rotation, equals(45.0));
      expect(rVidClip.opacity, equals(0.85));
      expect(rVidClip.playbackSpeed, equals(1.5));
      expect(rVidClip.volume, equals(0.75));
      expect(rVidClip.isMuted, isFalse);
      expect(rVidClip.fadeInSeconds, equals(1.0));
      expect(rVidClip.fadeOutSeconds, equals(2.0));

      // Verify Audio Clip Properties
      final rAudClip = rAudTrack.clips.first;
      expect(rAudClip.id, equals('ac-1'));
      expect(rAudClip.sourceStartTime, equals(0.0));
      expect(rAudClip.sourceDuration, equals(15.0));
      expect(rAudClip.timelineStartTime, equals(5.0));
      expect(rAudClip.volume, equals(0.5));
      expect(rAudClip.isMuted, isTrue);
      expect(rAudClip.fadeInSeconds, equals(0.5));
      expect(rAudClip.fadeOutSeconds, equals(0.5));
    });
  });
}
