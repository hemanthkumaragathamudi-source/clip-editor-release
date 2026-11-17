import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:flutter/material.dart';

void main() {
  testWidgets('MockMediaPlayerService builds properly', (
    WidgetTester tester,
  ) async {
    final service = MockMediaPlayerService();

    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: service.buildVideoWidget())),
    );

    expect(find.text('Mock Video Player'), findsOneWidget);
  });

  test('MockMediaPlayerService implements new playback methods', () {
    final service = MockMediaPlayerService();
    // They are no-ops but should not throw
    service.play();
    service.pause();
    service.seek(Duration.zero);
    service.setPlaybackRate(1.5);

    expect(service.playbackRate, 1.5);
    expect(service.position, Duration.zero);
    expect(service.positionStream, isNotNull);
    expect(service.durationStream, isNotNull);
    expect(service.isPlayingStream, isNotNull);
  });
}
