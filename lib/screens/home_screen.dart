import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'clip_editor_screen.dart';
import '../editor/screens/video_editor_screen.dart';
import '../services/backend_service.dart';
import '../services/media_player_service.dart';
import '../services/native_media_player_service.dart';

class HomeScreen extends StatefulWidget {
  final MediaPlayerService? mediaPlayerService;
  final BackendService? backendService;
  @visibleForTesting
  final bool? ownsBackendForTesting;

  const HomeScreen({
    super.key,
    this.mediaPlayerService,
    this.backendService,
    this.ownsBackendForTesting,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;

  late final MediaPlayerService _editorMediaPlayer;
  late final BackendService _backendService;
  AppLifecycleListener? _lifecycleListener;
  bool _ownsBackendService = false;
  bool _videoEditorMounted = false;

  @visibleForTesting
  BackendService get backendService => _backendService;

  @override
  void initState() {
    super.initState();
    _editorMediaPlayer =
        widget.mediaPlayerService ?? NativeMediaPlayerService();
    _editorMediaPlayer.initialize();

    if (widget.backendService != null) {
      _backendService = widget.backendService!;
      _ownsBackendService = widget.ownsBackendForTesting ?? false;
    } else {
      _backendService = BackendService();
      _ownsBackendService = widget.ownsBackendForTesting ?? true;
    }

    _lifecycleListener = AppLifecycleListener(
      onExitRequested: _handleExitRequested,
    );

    _initBackend();
  }

  Future<ui.AppExitResponse> _handleExitRequested() async {
    if (_ownsBackendService) {
      await _backendService.stopBackend();
    }
    return ui.AppExitResponse.exit;
  }

  Future<void> _initBackend() async {
    await _backendService.initBackend();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    _lifecycleListener = null;
    if (widget.mediaPlayerService == null && !_videoEditorMounted) {
      _editorMediaPlayer.dispose();
    }
    if (_ownsBackendService) {
      _backendService.stopBackend();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _videoEditorMounted = true;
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
                ExcludeFocus(
                  excluding: _selectedIndex != 0,
                  child: ClipEditorScreen(
                    mediaPlayerService: widget.mediaPlayerService,
                    backendService: _backendService,
                  ),
                ),
                ExcludeFocus(
                  excluding: _selectedIndex != 1,
                  child: VideoEditorScreen(
                    mediaPlayerService: _editorMediaPlayer,
                    backendService: _backendService,
                    isActive: _selectedIndex == 1,
                    disposeMediaPlayer: widget.mediaPlayerService == null,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
