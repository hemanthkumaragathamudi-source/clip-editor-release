import 'package:flutter/widgets.dart';

abstract class MediaPlayerService {
  void initialize();
  void dispose();
  void open(String path);
  Widget buildVideoWidget();
}
