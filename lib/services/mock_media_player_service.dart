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

  Duration _position = Duration.zero;
  @override
  Duration get position => _position;
  set position(Duration pos) => _position = pos;

  @override
  void seek(Duration position) {
    _position = position;
  }

  double _playbackRate = 1.0;
  @override
  double get playbackRate => _playbackRate;

  @override
  void setPlaybackRate(double rate) {
    _playbackRate = rate > 0 ? rate : 1.0;
  }

  double _volume = 1.0;
  @override
  double get volume => _volume;

  @override
  void setVolume(double volume) {
    _volume = volume.clamp(0.0, 1.0);
  }

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  // Default to empty, but can be overridden in tests
  Stream<Duration> _durationStream = const Stream.empty();

  void setMockDurationStream(Stream<Duration> stream) {
    _durationStream = stream;
  }

  @override
  Stream<Duration> get durationStream => _durationStream;

  @override
  Stream<bool> get isPlayingStream => const Stream.empty();
}
