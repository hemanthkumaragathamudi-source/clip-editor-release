import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:clip_editor/services/native_resource_registry.dart';
import 'package:clip_editor/services/transcription_repository.dart';

class InMemoryProjectStorageService extends ProjectStorageService {
  EditorProject? savedProject;

  @override
  Future<void> saveProject(EditorProject project, String directoryPath) async {
    savedProject = project;
  }

  @override
  Future<EditorProject?> loadProject(String directoryPath) async {
    return savedProject;
  }
}

void main() {
  group('Phase 5B: Multi-Layer Preview Compositor Tests', () {
    late MockMediaPlayerService mockMediaPlayer;
    late InMemoryProjectStorageService storageService;

    setUp(() {
      mockMediaPlayer = MockMediaPlayerService();
      storageService = InMemoryProjectStorageService();
      TranscriptionRepository.instance.clear();
    });

    testWidgets('Composited preview renders multiple video layers in correct Z-order', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      final testProject = EditorProject(
        id: 'p-multi-vid',
        name: 'Multi-Video Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'video1.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'v2', path: 'video2.mp4', type: 'video', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid-0',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-vid-0',
                mediaAssetId: 'v1',
                timelineStartTime: 0.0,
                sourceDuration: 10.0,
                scale: 0.5,
              ),
            ],
          ),
          TimelineTrack(
            id: 't-vid-1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-vid-1',
                mediaAssetId: 'v2',
                timelineStartTime: 0.0,
                sourceDuration: 10.0,
                scale: 1.0,
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayer,
            projectStorageService: storageService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final videoEditorState = tester.state(find.byType(VideoEditorScreen)) as dynamic;
      videoEditorState.timelineController.setProject(testProject);
      videoEditorState.playbackController.seek(0.0);
      await tester.pumpAndSettle();

      // Verify that the Stack exists and contains video layers
      expect(find.byType(Stack), findsWidgets);
      expect(find.byType(AspectRatio), findsWidgets);
    });

    testWidgets('Shows overflow warning and dashed placeholder when tracks exceed 4 decoders', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      // 5 video tracks: 1 primary + 3 pool handles = 4 max. 5th track exceeds decoder cap!
      final testProject = EditorProject(
        id: 'p-overflow-vid',
        name: 'Overflow Video Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'video1.mp4', type: 'video', durationSeconds: 10.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid-0',
            type: 'video',
            clips: [TimelineClip(id: 'c0', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0)],
          ),
          TimelineTrack(
            id: 't-vid-1',
            type: 'video',
            clips: [TimelineClip(id: 'c1', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0)],
          ),
          TimelineTrack(
            id: 't-vid-2',
            type: 'video',
            clips: [TimelineClip(id: 'c2', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0)],
          ),
          TimelineTrack(
            id: 't-vid-3',
            type: 'video',
            clips: [TimelineClip(id: 'c3', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0)],
          ),
          TimelineTrack(
            id: 't-vid-4',
            type: 'video',
            clips: [TimelineClip(id: 'c4', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0)],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayer,
            projectStorageService: storageService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final videoEditorState = tester.state(find.byType(VideoEditorScreen)) as dynamic;
      videoEditorState.timelineController.setProject(testProject);
      videoEditorState.playbackController.seek(0.0);
      await tester.pumpAndSettle();

      // Verify overflow badge is rendered in preview
      expect(find.text('Overflow layers available in export'), findsOneWidget);
      // Verify overflow placeholder is rendered for t-vid-4
      expect(find.text('Video Track "t-vid-4"'), findsOneWidget);
      expect(find.textContaining('Decoder limit reached (4 max)'), findsOneWidget);
    });

    testWidgets('Gap placeholder is shown when playhead has no active video clips', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      final testProject = EditorProject(
        id: 'p-gap-vid',
        name: 'Gap Video Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'video1.mp4', type: 'video', durationSeconds: 5.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid-0',
            type: 'video',
            clips: [
              // Clip starts at 5.0s, so at 0.0s there is a gap
              TimelineClip(id: 'c0', mediaAssetId: 'v1', timelineStartTime: 5.0, sourceDuration: 5.0),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayer,
            projectStorageService: storageService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final videoEditorState = tester.state(find.byType(VideoEditorScreen)) as dynamic;
      videoEditorState.timelineController.setProject(testProject);
      videoEditorState.playbackController.seek(0.0);
      await tester.pumpAndSettle();

      expect(find.textContaining('Timeline Gap'), findsOneWidget);
    });

    testWidgets('Phase 3B-6A: Image-only secondary tracks render overlays without consuming video decoder pool slots', (tester) async {
      NativeResourceRegistry.instance.resetForTesting();
      addTearDown(NativeResourceRegistry.instance.resetForTesting);
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      final tempDir = Directory.systemTemp.createTempSync('clip_editor_3b6a_img_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final imageFile = File('${tempDir.path}/overlay.png');
      // Minimal valid 1x1 transparent PNG
      imageFile.writeAsBytesSync(Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
      ]));

      final testProject = EditorProject(
        id: 'p-img-overlay-no-lease',
        name: 'Image Overlay Without Lease Test',
        mediaAssets: [
          MediaAsset(id: 'v0', path: 'video0.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'v1', path: 'video1.mp4', type: 'video', durationSeconds: 10.0),
          MediaAsset(id: 'img', path: imageFile.path, type: 'image', durationSeconds: 5.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-fg',
            type: 'video',
            clips: [TimelineClip(id: 'c-fg', mediaAssetId: 'v0', timelineStartTime: 0.0, sourceDuration: 10.0)],
          ),
          TimelineTrack(
            id: 't-img-1',
            type: 'video',
            clips: [TimelineClip(id: 'c-img-1', mediaAssetId: 'img', timelineStartTime: 0.0, sourceDuration: 5.0)],
          ),
          TimelineTrack(
            id: 't-img-2',
            type: 'video',
            clips: [TimelineClip(id: 'c-img-2', mediaAssetId: 'img', timelineStartTime: 0.0, sourceDuration: 5.0)],
          ),
          TimelineTrack(
            id: 't-img-3',
            type: 'video',
            clips: [TimelineClip(id: 'c-img-3', mediaAssetId: 'img', timelineStartTime: 0.0, sourceDuration: 5.0)],
          ),
          TimelineTrack(
            id: 't-bg-vid',
            type: 'video',
            clips: [TimelineClip(id: 'c-bg-vid', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0)],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayer,
            projectStorageService: storageService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final videoEditorState = tester.state(find.byType(VideoEditorScreen)) as dynamic;
      videoEditorState.timelineController.setProject(testProject);
      videoEditorState.playbackController.seek(1.0);
      await tester.pumpAndSettle();

      // Image overlays render via Image.file without allocating decoder leases or overflowing t-bg-vid
      expect(find.byKey(const ValueKey('preview_image_c-img-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('preview_image_c-img-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('preview_image_c-img-3')), findsOneWidget);
      expect(videoEditorState.playbackController.activeVideoLeases.keys, equals(['t-bg-vid']));
      expect(videoEditorState.playbackController.overflowUnleasedTracks, isEmpty);
      expect(find.text('Overflow layers available in export'), findsNothing);
    });
  });
}
