import 'package:flutter/material.dart';
import 'media_player_service.dart';

class MockMediaPlayerService implements MediaPlayerService {
  @override
  void initialize() {}

  @override
  void dispose() {}

  @override
  void open(String path) {}

  @override
  Widget buildVideoWidget() {
    return Container(
      color: Colors.black,
      child: const Center(
        child: Text('Mock Video Player', style: TextStyle(color: Colors.white)),
      ),
    );
  }

  @override
  void play() {}

  @override
  void pause() {}

  @override
  void seek(Duration position) {}

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration> get durationStream => const Stream.empty();

  @override
  Stream<bool> get isPlayingStream => const Stream.empty();
}
