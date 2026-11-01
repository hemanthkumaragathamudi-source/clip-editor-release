import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/widgets/interactive_timeline.dart';
import 'package:clip_editor/editor/widgets/timeline_playhead.dart';

void main() {
  testWidgets('InteractiveTimeline renders with project', (
    WidgetTester tester,
  ) async {
    final controller = TimelineController();
    final project = EditorProject(
      id: 'p1',
      name: 'Test',
      mediaAssets: [],
      tracks: [
        TimelineTrack(
          id: 't-vid',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c1',
              mediaAssetId: 'm1',
              sourceDuration: 5.0,
              timelineStartTime: 0.0,
            ),
          ],
        ),
      ],
    );
    controller.setProject(project);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InteractiveTimeline(controller: controller)),
      ),
    );

    expect(find.text('VIDEO'), findsOneWidget);
    expect(find.byType(TimelinePlayhead), findsOneWidget);
    expect(
      find.textContaining('Clip: 5.0'),
      findsOneWidget,
    ); // Clip duration text
  });
}
