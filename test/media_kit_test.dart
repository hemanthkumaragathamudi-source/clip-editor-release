import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

void main() {
  testWidgets('MediaKit init', (WidgetTester tester) async {
    MediaKit.ensureInitialized();
    final player = Player();
    final _ = VideoController(player);
    expect(player, isNotNull);
  });
}
