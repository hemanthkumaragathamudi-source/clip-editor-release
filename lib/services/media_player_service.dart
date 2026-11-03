import 'package:flutter/widgets.dart';

abstract class MediaPlayerService {
  void initialize();
  void dispose();
  void open(String path);
  Widget buildVideoWidget();

  void play();
  void pause();
  void seek(Duration position);

  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get isPlayingStream;
}
