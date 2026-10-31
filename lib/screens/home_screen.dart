import 'package:flutter/material.dart';
import 'clip_editor_screen.dart';
import '../editor/screens/video_editor_screen.dart';
import '../services/media_player_service.dart';
import '../services/mock_media_player_service.dart';

class HomeScreen extends StatefulWidget {
  final MediaPlayerService? mediaPlayerService;

  const HomeScreen({super.key, this.mediaPlayerService});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;

  late final MediaPlayerService _editorMediaPlayer;

  @override
  void initState() {
    super.initState();
    _editorMediaPlayer = widget.mediaPlayerService ?? MockMediaPlayerService();
  }

  @override
  void dispose() {
    if (widget.mediaPlayerService == null) {
      _editorMediaPlayer.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            selectedIndex: _selectedIndex,
            onDestinationSelected: (int index) {
              setState(() {
                _selectedIndex = index;
              });
            },
            labelType: NavigationRailLabelType.all,
            destinations: const <NavigationRailDestination>[
              NavigationRailDestination(
                icon: Icon(Icons.cut),
                selectedIcon: Icon(Icons.cut_outlined),
                label: Text('AI Clip Studio'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.video_library),
                selectedIcon: Icon(Icons.video_library_outlined),
                label: Text('Video Editor'),
              ),
            ],
          ),
          const VerticalDivider(thickness: 1, width: 1),
          Expanded(
            child: IndexedStack(
              index: _selectedIndex,
              children: [
                ClipEditorScreen(mediaPlayerService: widget.mediaPlayerService),
                VideoEditorScreen(mediaPlayerService: _editorMediaPlayer),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
