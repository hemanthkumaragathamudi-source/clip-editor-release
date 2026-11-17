import 'package:flutter/widgets.dart';

abstract class MediaPlayerService {
  void initialize();
  void dispose();
  void open(String path);
  Widget buildVideoWidget();

  void play();
  void pause();
  void seek(Duration position);
  void setVolume(double volume); // 0.0 to 1.0
  double get volume;

  void setPlaybackRate(double rate);
  double get playbackRate;
  Duration get position;

  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get isPlayingStream;
}
