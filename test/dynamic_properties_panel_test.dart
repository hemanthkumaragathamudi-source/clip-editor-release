import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/widgets/properties_panel.dart';

void main() {
  group('Dynamic Properties Panel Tests', () {
    late TimelineController controller;
    late EditorProject project;
    late TimelineClip videoClip;
    late TimelineClip audioClip;
    late TimelineClip textClip;

    setUp(() {
      controller = TimelineController();

      videoClip = TimelineClip(
        id: 'clip-video-1',
        mediaAssetId: 'asset-video-1',
        timelineStartTime: 1.0,
        sourceStartTime: 0.5,
        sourceDuration: 4.0,
        posX: 0.1,
        posY: 0.2,
        scale: 1.2,
        rotation: 15.0,
        opacity: 0.9,
        playbackSpeed: 1.5,
        volume: 0.8,
      );

      audioClip = TimelineClip(
        id: 'clip-audio-1',
        mediaAssetId: 'asset-audio-1',
        timelineStartTime: 2.0,
        sourceStartTime: 0.0,
        sourceDuration: 6.0,
        volume: 0.75,
        isMuted: false,
        fadeInSeconds: 0.5,
        fadeOutSeconds: 1.0,
      );

      textClip = TimelineClip(
        id: 'clip-text-1',
        mediaAssetId: 'asset-text-1',
        timelineStartTime: 0.0,
        sourceStartTime: 0.0,
        sourceDuration: 3.0,
        textConfig: TextOverlay(
          text: 'Milestone 2 Headline',
          fontFamily: 'Roboto',
          fontSize: 32.0,
          colorHex: '#FFFF00',
          alignment: 'center',
          xPos: 0.5,
          yPos: 0.8,
        ),
      );

      project = EditorProject(
        id: 'proj-1',
        name: 'Milestone 2 Project',
        mediaAssets: [
          MediaAsset(
            id: 'asset-video-1',
            path: 'video.mp4',
            type: 'video',
            durationSeconds: 10.0,
          ),
          MediaAsset(
            id: 'asset-audio-1',
            path: 'audio.mp3',
            type: 'audio',
            durationSeconds: 15.0,
          ),
        ],
        tracks: [
          TimelineTrack(id: 't-vid', type: 'video', clips: [videoClip]),
          TimelineTrack(id: 't-aud', type: 'audio', clips: [audioClip]),
          TimelineTrack(id: 't-txt', type: 'text', clips: [textClip]),
        ],
      );

      controller.setProject(project);
    });

    tearDown(() {
      controller.dispose();
    });

    testWidgets(
      '1. Displays Project Settings when nothing is selected',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PropertiesPanel(controller: controller)),
          ),
        );

        // Header
        expect(find.text('Project Settings'), findsOneWidget);
        expect(find.text('Project Overview'), findsOneWidget);
        expect(find.text('Format Version'), findsOneWidget);
        expect(find.text('Total Duration'), findsOneWidget);
        expect(find.text('Media Assets'), findsOneWidget);
        expect(find.text('Export Configuration'), findsOneWidget);
        expect(find.text('Resolution'), findsOneWidget);
        expect(find.text('Framerate'), findsOneWidget);
      },
    );

    testWidgets(
      '2. Displays Video Clip Inspector when a video clip is selected',
      (WidgetTester tester) async {
        controller.selectClip('clip-video-1');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PropertiesPanel(controller: controller)),
          ),
        );

        expect(find.text('Properties: VIDEO'), findsOneWidget);
        expect(find.text('Timing & Bounds'), findsOneWidget);
        expect(find.text('Start Time'), findsOneWidget);
        expect(find.text('End Time'), findsOneWidget);
        expect(find.text('Timeline Duration'), findsOneWidget);
        expect(find.text('Source Duration'), findsOneWidget);
        expect(find.text('Source In'), findsOneWidget);
        expect(find.text('Source Out'), findsOneWidget);

        expect(find.text('Transform'), findsOneWidget);
        expect(find.text('Position X'), findsOneWidget);
        expect(find.text('Position Y'), findsOneWidget);
        expect(find.text('Scale'), findsOneWidget);
        expect(find.text('Rotation'), findsOneWidget);
        expect(find.text('Opacity'), findsOneWidget);

        expect(find.text('Playback & Audio'), findsOneWidget);
        expect(find.text('Speed'), findsOneWidget);
        expect(find.text('Volume'), findsOneWidget);
      },
    );

    testWidgets(
      '3. Displays Audio Clip Inspector when an audio clip is selected',
      (WidgetTester tester) async {
        controller.selectClip('clip-audio-1');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PropertiesPanel(controller: controller)),
          ),
        );

        expect(find.text('Properties: AUDIO'), findsOneWidget);
        expect(find.text('Audio Timing'), findsOneWidget);
        expect(find.text('Audio Controls'), findsOneWidget);
        expect(find.text('Volume'), findsOneWidget);
        expect(find.text('Mute'), findsOneWidget);
        expect(find.text('Fade In'), findsOneWidget);
        expect(find.text('Fade Out'), findsOneWidget);
      },
    );

    testWidgets(
      '4. Displays Text Clip Inspector when a text clip is selected',
      (WidgetTester tester) async {
        controller.selectClip('clip-text-1');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PropertiesPanel(controller: controller)),
          ),
        );

        expect(find.text('Properties: TEXT'), findsOneWidget);
        expect(find.text('Text Content'), findsOneWidget);
        expect(find.text('Typography & Style'), findsOneWidget);
        expect(find.text('Milestone 2 Headline'), findsOneWidget);
        expect(find.text('Font Family'), findsOneWidget);
        expect(find.text('Font Size'), findsOneWidget);
        expect(find.text('Color Hex'), findsOneWidget);
        expect(find.text('Alignment'), findsOneWidget);
      },
    );

    testWidgets(
      '5. Editing properties updates underlying model and preserves Undo/Redo',
      (WidgetTester tester) async {
        controller.selectClip('clip-video-1');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PropertiesPanel(controller: controller)),
          ),
        );

        final initialClip = controller.getSelectedClip()!;
        expect(initialClip.opacity, 0.9);

        // Update opacity programmatically via controller
        controller.updateClipProperties(initialClip.copyWith(opacity: 0.45));
        await tester.pumpAndSettle();

        final updatedClip = controller.getSelectedClip()!;
        expect(updatedClip.opacity, 0.45);

        // Verify model in track clips list was updated
        final trackClip = project.tracks.first.clips.first;
        expect(trackClip.opacity, 0.45);

        // Test Undo
        controller.undo();
        await tester.pumpAndSettle();
        expect(controller.getSelectedClip()!.opacity, 0.9);
        expect(project.tracks.first.clips.first.opacity, 0.9);

        // Test Redo
        controller.redo();
        await tester.pumpAndSettle();
        expect(controller.getSelectedClip()!.opacity, 0.45);
        expect(project.tracks.first.clips.first.opacity, 0.45);
      },
    );

    testWidgets(
      '6. Locked track displays lock warning banner and disables editing',
      (WidgetTester tester) async {
        final videoTrack = project.tracks.first;
        controller.toggleTrackLock(videoTrack);
        controller.selectClip('clip-video-1');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PropertiesPanel(controller: controller)),
          ),
        );

        expect(
          find.text('Track is locked. Properties are read-only.'),
          findsOneWidget,
        );

        // Attempting to update properties on locked track is ignored
        final clip = controller.getSelectedClip()!;
        controller.updateClipProperties(clip.copyWith(opacity: 0.1));
        await tester.pumpAndSettle();

        expect(controller.getSelectedClip()!.opacity, 0.9); // Unchanged
      },
    );

    testWidgets(
      '7. Project Overview Total Duration excludes hidden tracks and updates on visibility toggle',
      (WidgetTester tester) async {
        final hiddenLongTrack = TimelineTrack(
          id: 't-hid-long',
          type: 'video',
          isHidden: true,
          clips: [
            TimelineClip(
              id: 'clip-hid-long',
              mediaAssetId: 'a-vid',
              timelineStartTime: 10.0,
              sourceDuration: 15.0, // 25.0s if visible
            ),
          ],
        );
        project.tracks.add(hiddenLongTrack);
        controller.setProject(project);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PropertiesPanel(controller: controller)),
          ),
        );

        // Longest visible clip is clip-audio-1 (2..8s = 8.00s); clip-video-1 ends at 3.67s, clip-text-1 at 3.00s
        expect(find.text('8.00s'), findsOneWidget);
        expect(find.text('25.00s'), findsNothing);

        // Unhiding longer track immediately updates Project Overview Total Duration
        controller.toggleTrackVisibility(hiddenLongTrack);
        await tester.pumpAndSettle();
        expect(find.text('25.00s'), findsOneWidget);
      },
    );
  });
}
