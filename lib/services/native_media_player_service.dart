import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'media_player_service.dart';

class NativeMediaPlayerService implements MediaPlayerService {
  final bool enableVideo;
  late final Player player;
  VideoController? controller;
  bool _initialized = false;
  bool _disposed = false;

  NativeMediaPlayerService({this.enableVideo = true});

  @override
  void initialize() {
    if (_initialized || _disposed) return;
    MediaKit.ensureInitialized();
    player = Player();
    if (enableVideo) {
      controller = VideoController(player);
    }
    _initialized = true;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_initialized) {
      player.dispose();
      _initialized = false;
    }
  }

  @override
  void open(String path) {
    player.open(Media(path), play: false);
    if (_initialized) {
      player.setVolume(_volume * 100.0);
      player.setRate(_playbackRate);
    }
  }

  @override
  Widget buildVideoWidget() {
    if (controller != null) {
      return Video(
        controller: controller!,
        controls: NoVideoControls,
      );
    }
    return const SizedBox.shrink();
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

  double _volume = 1.0;
  @override
  double get volume => _volume;

  @override
  void setVolume(double volume) {
    _volume = volume.clamp(0.0, 1.0);
    if (_initialized) {
      player.setVolume(_volume * 100.0);
    }
  }

  double _playbackRate = 1.0;
  @override
  double get playbackRate => _playbackRate;

  @override
  void setPlaybackRate(double rate) {
    _playbackRate = rate > 0 ? rate : 1.0;
    if (_initialized) {
      player.setRate(_playbackRate);
    }
  }

  @override
  Duration get position => _initialized ? player.state.position : Duration.zero;

  @override
  Stream<Duration> get positionStream => player.stream.position;

  @override
  Stream<Duration> get durationStream => player.stream.duration;

  @override
  Stream<bool> get isPlayingStream => player.stream.playing;
}
