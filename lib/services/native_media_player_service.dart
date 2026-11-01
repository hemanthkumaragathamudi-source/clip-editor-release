import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'media_player_service.dart';

class NativeMediaPlayerService implements MediaPlayerService {
  late final Player player;
  late final VideoController controller;

  @override
  void initialize() {
    MediaKit.ensureInitialized();
    player = Player();
    controller = VideoController(player);
  }

  @override
  void dispose() {
    player.dispose();
  }

  @override
  void open(String path) {
    player.open(Media(path));
  }

  @override
  Widget buildVideoWidget() {
    return Video(controller: controller);
  }

  @override
  void play() {
    player.play();
  }

  @override
  void pause() {
    player.pause();
  }

  @override
  void seek(Duration position) {
    player.seek(position);
  }

  @override
  Stream<Duration> get positionStream => player.stream.position;

  @override
  Stream<Duration> get durationStream => player.stream.duration;

  @override
  Stream<bool> get isPlayingStream => player.stream.playing;
}
