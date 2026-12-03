import 'dart:math' as math;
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
      expect(
        find.descendant(
          of: find.byType(AspectRatio),
          matching: find.text('Super Cool Title'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(AspectRatio),
          matching: find.text('This is an active caption.'),
        ),
        findsOneWidget,
      );

      // Seek playhead forward to 4.5s
      videoEditorState.playbackController.seek(4.5);
      await tester.pumpAndSettle();

      // At 4.5s:
      // Caption ended at 4.0s -> should NOT be visible
      expect(
        find.descendant(
          of: find.byType(AspectRatio),
          matching: find.text('This is an active caption.'),
        ),
        findsNothing,
      );
      // Text overlay active until 5.0s -> should still be visible
      expect(
        find.descendant(
          of: find.byType(AspectRatio),
          matching: find.text('Super Cool Title'),
        ),
        findsOneWidget,
      );

      // Seek to 6.0s:
      videoEditorState.playbackController.seek(6.0);
      await tester.pumpAndSettle();

      // Neither should be visible
      expect(
        find.descendant(
          of: find.byType(AspectRatio),
          matching: find.text('Super Cool Title'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(AspectRatio),
          matching: find.text('This is an active caption.'),
        ),
        findsNothing,
      );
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
      expect(
        find.descendant(
          of: find.byType(AspectRatio),
          matching: find.text('Hidden Text Overlay'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(AspectRatio),
          matching: find.text('Hidden Subtitle'),
        ),
        findsNothing,
      );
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

      // Open Captions popup menu in the timeline toolbar
      await tester.tap(find.byTooltip('Captions & Subtitles'));
      await tester.pumpAndSettle();

      // Tap 'Import from AI Clip Studio'
      await tester.tap(find.text('Import from AI Clip Studio'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Imported 1 caption segments'), findsOneWidget);
    });

    group('Batch 3: Preview Transforms & Parity Tests', () {
      testWidgets('Default transform values render without transform wrappers', (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));

        final testProject = EditorProject(
          id: 'p-default-transforms',
          name: 'Default Transforms Test',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceDuration: 10.0,
                  posX: 0.0,
                  posY: 0.0,
                  scale: 1.0,
                  rotation: 0.0,
                  opacity: 1.0,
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

        final state = tester.state(find.byType(VideoEditorScreen)) as dynamic;
        state.timelineController.setProject(testProject);
        state.playbackController.seek(0.0);
        await tester.pumpAndSettle();

        expect(find.text('Mock Video Player'), findsOneWidget);

        // When all transforms are at default and opacity is 1.0, no Transform.translate,
        // Transform.scale, Transform.rotate, or Opacity wrap the video
        final scaleTransforms = find.byWidgetPredicate(
          (w) => w is Transform && (w.transform.getMaxScaleOnAxis() - 1.0).abs() > 0.001,
        );
        expect(scaleTransforms, findsNothing);

        final translateTransforms = find.byWidgetPredicate(
          (w) => w is Transform && (w.transform.getTranslation().x != 0 || w.transform.getTranslation().y != 0),
        );
        expect(translateTransforms, findsNothing);
      });

      testWidgets('Position changes apply Transform.translate with normalized canvas mapping', (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));

        final testProject = EditorProject(
          id: 'p-pos-transforms',
          name: 'Position Transforms Test',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceDuration: 10.0,
                  posX: 0.4,
                  posY: -0.3,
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

        final state = tester.state(find.byType(VideoEditorScreen)) as dynamic;
        state.timelineController.setProject(testProject);
        state.playbackController.seek(0.0);
        await tester.pumpAndSettle();

        // Verify Transform.translate is present and translates with positive X and negative Y
        final translateFinder = find.byWidgetPredicate((w) {
          if (w is! Transform) return false;
          final trans = w.transform.getTranslation();
          return trans.x > 0 && trans.y < 0;
        });
        expect(translateFinder, findsOneWidget);
      });

      testWidgets('Scale changes apply Transform.scale around center', (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));

        final testProject = EditorProject(
          id: 'p-scale-transforms',
          name: 'Scale Transforms Test',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceDuration: 10.0,
                  scale: 1.8,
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

        final state = tester.state(find.byType(VideoEditorScreen)) as dynamic;
        state.timelineController.setProject(testProject);
        state.playbackController.seek(0.0);
        await tester.pumpAndSettle();

        final scaleFinder = find.byWidgetPredicate((w) {
          if (w is! Transform) return false;
          return (w.transform.getMaxScaleOnAxis() - 1.8).abs() < 0.01;
        });
        expect(scaleFinder, findsOneWidget);
      });

      testWidgets('Rotation changes apply Transform.rotate with angle in radians', (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));

        final testProject = EditorProject(
          id: 'p-rot-transforms',
          name: 'Rotation Transforms Test',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceDuration: 10.0,
                  rotation: 45.0,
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

        final state = tester.state(find.byType(VideoEditorScreen)) as dynamic;
        state.timelineController.setProject(testProject);
        state.playbackController.seek(0.0);
        await tester.pumpAndSettle();

        // 45 degrees = pi/4 radians. Target the video preview transform ancestor specifically:
        final rotateFinder = find.ancestor(
          of: find.text('Mock Video Player'),
          matching: find.byWidgetPredicate((w) {
            if (w is! Transform) return false;
            final cosVal = w.transform.storage[0];
            final sinVal = w.transform.storage[1];
            return (cosVal - math.cos(math.pi / 4)).abs() < 0.01 &&
                   (sinVal - math.sin(math.pi / 4)).abs() < 0.01;
          }),
        );
        expect(rotateFinder, findsOneWidget);
      });

      testWidgets('Opacity applies Opacity widget on video preview', (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));

        final testProject = EditorProject(
          id: 'p-opacity-transforms',
          name: 'Opacity Transforms Test',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceDuration: 10.0,
                  opacity: 0.65,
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

        final state = tester.state(find.byType(VideoEditorScreen)) as dynamic;
        state.timelineController.setProject(testProject);
        state.playbackController.seek(0.0);
        await tester.pumpAndSettle();

        final opacityFinder = find.byWidgetPredicate(
          (w) => w is Opacity && (w.opacity - 0.65).abs() < 0.01,
        );
        expect(opacityFinder, findsOneWidget);
      });

      testWidgets('Video clip fadeInSeconds applies dynamic Opacity fade factor at playhead', (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));

        final testProject = EditorProject(
          id: 'p-fade-transforms',
          name: 'Fade Transforms Test',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceDuration: 10.0,
                  opacity: 1.0,
                  fadeInSeconds: 2.0,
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

        final state = tester.state(find.byType(VideoEditorScreen)) as dynamic;
        state.timelineController.setProject(testProject);

        // At playhead 1.0s, fade factor is 1.0 / 2.0 = 0.5
        state.playbackController.seek(1.0);
        await tester.pumpAndSettle();

        final halfFadeFinder = find.byWidgetPredicate(
          (w) => w is Opacity && (w.opacity - 0.5).abs() < 0.01,
        );
        expect(halfFadeFinder, findsOneWidget);

        // At playhead 2.0s, fade-in is complete (1.0), so no Opacity widget needed
        state.playbackController.seek(2.0);
        await tester.pumpAndSettle();

        final fadeOpacityFinder = find.byWidgetPredicate(
          (w) => w is Opacity && (w.opacity - 0.5).abs() < 0.01,
        );
        expect(fadeOpacityFinder, findsNothing);
      });

      testWidgets('Live property updates while paused immediately refresh preview transforms', (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));

        final clip = TimelineClip(
          id: 'c-v1',
          mediaAssetId: 'v1',
          timelineStartTime: 0.0,
          sourceDuration: 10.0,
          scale: 1.0,
          posX: 0.0,
        );

        final testProject = EditorProject(
          id: 'p-live-update',
          name: 'Live Update Test',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [clip],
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

        final state = tester.state(find.byType(VideoEditorScreen)) as dynamic;
        state.timelineController.setProject(testProject);
        state.playbackController.seek(0.0);
        await tester.pumpAndSettle();

        // Initially at scale 1.0, no scale transform
        final scaleInitial = find.byWidgetPredicate(
          (w) => w is Transform && (w.transform.getMaxScaleOnAxis() - 1.0).abs() > 0.001,
        );
        expect(scaleInitial, findsNothing);

        // Select the clip by ID
        state.timelineController.selectClip(clip.id);
        await tester.pumpAndSettle();

        // While paused, update scale property to 2.5
        state.timelineController.updateClipProperties(clip.copyWith(scale: 2.5));
        await tester.pumpAndSettle();

        // Verify preview reflects scale 2.5 immediately without needing to seek or play!
        final scaleUpdated = find.byWidgetPredicate(
          (w) => w is Transform && (w.transform.getMaxScaleOnAxis() - 2.5).abs() < 0.01,
        );
        expect(scaleUpdated, findsOneWidget);

        // Now update posX to 0.7 while paused
        state.timelineController.updateClipProperties(clip.copyWith(scale: 2.5, posX: 0.7));
        await tester.pumpAndSettle();

        // Verify preview reflects translation immediately!
        final translateUpdated = find.byWidgetPredicate(
          (w) => w is Transform && w.transform.getTranslation().x > 0,
        );
        expect(translateUpdated, findsOneWidget);
      });

      testWidgets('Combined transforms apply scale, rotate, translate, and opacity in correct order', (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));

        final testProject = EditorProject(
          id: 'p-combined-transforms',
          name: 'Combined Transforms Test',
          mediaAssets: [
            MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
          ],
          tracks: [
            TimelineTrack(
              id: 't-vid',
              type: 'video',
              clips: [
                TimelineClip(
                  id: 'c-v1',
                  mediaAssetId: 'v1',
                  timelineStartTime: 0.0,
                  sourceDuration: 10.0,
                  scale: 1.3,
                  rotation: 30.0,
                  posX: 0.2,
                  posY: -0.1,
                  opacity: 0.75,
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

        final state = tester.state(find.byType(VideoEditorScreen)) as dynamic;
        state.timelineController.setProject(testProject);
        state.playbackController.seek(0.0);
        await tester.pumpAndSettle();

        // Verify all four transform widgets exist
        expect(find.byType(Transform), findsWidgets);
        expect(
          find.byWidgetPredicate((w) => w is Opacity && (w.opacity - 0.75).abs() < 0.01),
          findsOneWidget,
        );
      });
    });
  });
}
