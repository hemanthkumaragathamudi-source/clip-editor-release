import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:clip_editor/services/transcription_repository.dart';
import 'package:clip_editor/models/transcript_item.dart';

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
  group('Preview Compositor & Subtitle/Text Overlay Tests', () {
    late MockMediaPlayerService mockMediaPlayer;
    late InMemoryProjectStorageService storageService;

    setUp(() {
      mockMediaPlayer = MockMediaPlayerService();
      storageService = InMemoryProjectStorageService();
      TranscriptionRepository.instance.clear();
    });

    testWidgets('Composited preview renders text overlay and caption at active playhead', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      final testProject = EditorProject(
        id: 'p-comp',
        name: 'Compositor Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 20.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-vid',
                mediaAssetId: 'v1',
                timelineStartTime: 0.0,
                sourceDuration: 20.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't-txt',
            type: 'text',
            clips: [
              TimelineClip(
                id: 'c-txt',
                mediaAssetId: '',
                timelineStartTime: 0.0,
                sourceDuration: 5.0,
                textConfig: TextOverlay(
                  text: 'Super Cool Title',
                  fontFamily: 'Arial',
                  fontSize: 28.0,
                  colorHex: '#FFFF00',
                  xPos: 0.5,
                  yPos: 0.3,
                ),
              ),
            ],
          ),
          TimelineTrack(
            id: 't-cap',
            type: 'caption',
            clips: [
              TimelineClip(
                id: 'c-cap',
                mediaAssetId: '',
                timelineStartTime: 0.0,
                sourceDuration: 4.0,
                captionConfig: CaptionSegment(
                  text: 'This is an active caption.',
                  startOffset: 0.0,
                  duration: 4.0,
                ),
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

      // Set our test project
      final videoEditorState = tester.state(find.byType(VideoEditorScreen)) as dynamic;
      videoEditorState.timelineController.setProject(testProject);
      videoEditorState.playbackController.seek(0.0);
      await tester.pumpAndSettle();

      // Playhead is at 0.0: Both text overlay and caption should be rendered in preview!
      expect(find.text('Super Cool Title'), findsOneWidget);
      expect(find.text('This is an active caption.'), findsOneWidget);

      // Seek playhead forward to 4.5s
      videoEditorState.playbackController.seek(4.5);
      await tester.pumpAndSettle();

      // At 4.5s:
      // Caption ended at 4.0s -> should NOT be visible
      expect(find.text('This is an active caption.'), findsNothing);
      // Text overlay active until 5.0s -> should still be visible
      expect(find.text('Super Cool Title'), findsOneWidget);

      // Seek to 6.0s:
      videoEditorState.playbackController.seek(6.0);
      await tester.pumpAndSettle();

      // Neither should be visible
      expect(find.text('Super Cool Title'), findsNothing);
      expect(find.text('This is an active caption.'), findsNothing);
    });

    testWidgets('Hidden text and caption tracks are not rendered in preview', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      final testProject = EditorProject(
        id: 'p-hidden',
        name: 'Hidden Overlay Test',
        mediaAssets: [
          MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 20.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-vid',
                mediaAssetId: 'v1',
                timelineStartTime: 0.0,
                sourceDuration: 20.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't-txt',
            type: 'text',
            isHidden: true, // Hidden
            clips: [
              TimelineClip(
                id: 'c-txt',
                mediaAssetId: '',
                timelineStartTime: 0.0,
                sourceDuration: 10.0,
                textConfig: TextOverlay(text: 'Hidden Text Overlay'),
              ),
            ],
          ),
          TimelineTrack(
            id: 't-cap',
            type: 'caption',
            isHidden: true, // Hidden
            clips: [
              TimelineClip(
                id: 'c-cap',
                mediaAssetId: '',
                timelineStartTime: 0.0,
                sourceDuration: 10.0,
                captionConfig: CaptionSegment(
                  text: 'Hidden Subtitle',
                  startOffset: 0.0,
                  duration: 10.0,
                ),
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

      // Because both tracks are hidden, they should not appear in the composited preview
      expect(find.text('Hidden Text Overlay'), findsNothing);
      expect(find.text('Hidden Subtitle'), findsNothing);
    });

    testWidgets('Add Text action creates new text clip on text track', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayer,
            projectStorageService: storageService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Click "Add Text" button
      final addTextBtn = find.widgetWithText(OutlinedButton, 'Add Text');
      expect(addTextBtn, findsOneWidget);
      await tester.tap(addTextBtn);
      await tester.pumpAndSettle();

      // Newly added text clip 'New Text' should be selected and visible in preview and properties
      expect(find.text('New Text'), findsWidgets);
      expect(find.text('Properties: TEXT'), findsOneWidget);
    });

    testWidgets('Captions menu Import from AI Clip Studio populates caption track', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));

      // Prepopulate AI Clip Studio transcription repository
      TranscriptionRepository.instance.setTranscripts([
        TranscriptItem(
          startTime: const Duration(seconds: 1),
          endTime: const Duration(seconds: 5),
          text: 'AI Transcribed Hook',
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayer,
            projectStorageService: storageService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Captions popup menu
      await tester.tap(find.text('Captions'));
      await tester.pumpAndSettle();

      // Tap 'Import from AI Clip Studio'
      await tester.tap(find.text('Import from AI Clip Studio'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Imported 1 caption segments'), findsOneWidget);
    });
  });
}
