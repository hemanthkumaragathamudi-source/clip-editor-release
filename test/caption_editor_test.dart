import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/widgets/properties_panel.dart';

void main() {
  group('Caption Properties Panel Tests', () {
    late TimelineController controller;
    late TimelineTrack captionTrack;
    late TimelineClip captionClip;
    late EditorProject project;

    setUp(() {
      controller = TimelineController();
      captionClip = TimelineClip(
        id: 'cap-1',
        mediaAssetId: '',
        timelineStartTime: 3.0,
        sourceDuration: 4.0,
        captionConfig: CaptionSegment(
          text: 'Initial Caption Text',
          startOffset: 0.0,
          duration: 4.0,
        ),
      );

      captionTrack = TimelineTrack(
        id: 't-cap',
        type: 'caption',
        clips: [captionClip],
      );

      project = EditorProject(
        id: 'p-cap-test',
        name: 'Caption Test',
        mediaAssets: [],
        tracks: [captionTrack],
      );

      controller.setProject(project);
    });

    testWidgets('PropertiesPanel displays caption text and timing when caption clip selected', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: PropertiesPanel(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Initially nothing selected
      expect(find.text('Project Settings'), findsOneWidget);

      // Select caption clip
      controller.selectClip('cap-1');
      await tester.pumpAndSettle();

      expect(find.text('Properties: CAPTION'), findsOneWidget);
      expect(find.text('Caption Content'), findsOneWidget);
      expect(find.text('Initial Caption Text'), findsOneWidget);
      expect(find.text('3.00s'), findsWidgets); // Start time
      expect(find.text('4.00s'), findsWidgets); // Duration
      expect(find.text('7.00s'), findsOneWidget); // End time
    });

    testWidgets('Editing caption text updates clip properties', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: PropertiesPanel(controller: controller),
            ),
          ),
        ),
      );
      controller.selectClip('cap-1');
      await tester.pumpAndSettle();

      // Find caption textfield and enter new text
      final textField = find.widgetWithText(TextField, 'Initial Caption Text');
      expect(textField, findsOneWidget);

      await tester.enterText(textField, 'Updated Subtitle Text');
      await tester.pumpAndSettle();

      final updated = controller.getSelectedClip();
      expect(updated?.captionConfig?.text, 'Updated Subtitle Text');
    });

    testWidgets('Locked caption track disables caption editing', (tester) async {
      captionTrack.isLocked = true;
      controller.notifyListeners();

      await tester.binding.setSurfaceSize(const Size(1000, 800));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: PropertiesPanel(controller: controller),
            ),
          ),
        ),
      );
      controller.selectClip('cap-1');
      await tester.pumpAndSettle();

      expect(find.text('Track is locked. Properties are read-only.'), findsOneWidget);

      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.enabled, isFalse);
    });
  });
}
