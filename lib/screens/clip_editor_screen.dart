import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import '../models/transcript_item.dart';
import '../widgets/video_input_section.dart';
import '../widgets/transcript_section.dart';
import '../widgets/export_controls_section.dart';
import '../widgets/completed_clips_section.dart';
import '../services/backend_service.dart';
import '../services/media_player_service.dart';
import '../services/native_media_player_service.dart';
import '../services/secure_storage_service.dart';

class ClipEditorScreen extends StatefulWidget {
  final MediaPlayerService? mediaPlayerService;
  final SecureStorageService? secureStorageService;

  const ClipEditorScreen({
    super.key,
    this.mediaPlayerService,
    this.secureStorageService,
  });

  @override
  State<ClipEditorScreen> createState() => _ClipEditorScreenState();
}

class _ClipEditorScreenState extends State<ClipEditorScreen> {
  String? _selectedVideoFilename;
  bool _isLoading = false;
  late final MediaPlayerService _mediaPlayerService;

  final BackendService _backendService = BackendService();
  final TextEditingController _apiKeyController = TextEditingController();
  final FocusNode _apiKeyFocusNode = FocusNode();
  late final SecureStorageService _secureStorageService;

  List<TranscriptItem> _transcripts = [];
  final List<String> _completedClips = [];

  @override
  void initState() {
    super.initState();
    _mediaPlayerService =
        widget.mediaPlayerService ?? NativeMediaPlayerService();
    _mediaPlayerService.initialize();

    _secureStorageService =
        widget.secureStorageService ?? DefaultSecureStorageService();

    _loadApiKey();

    _apiKeyFocusNode.addListener(_onApiKeyFocusChanged);

    _initBackend();
  }

  Future<void> _loadApiKey() async {
    debugPrint('[Diagnostic] _loadApiKey entered');
    final key = await _secureStorageService.readApiKey();
    debugPrint('[Diagnostic] _loadApiKey read key, exists: ${key != null && key.isNotEmpty}');
    if (key != null && mounted) {
      _apiKeyController.text = key;
    }
    debugPrint('[Diagnostic] _loadApiKey exited');
  }

  void _onApiKeyFocusChanged() {
    if (!_apiKeyFocusNode.hasFocus) {
      _saveApiKey();
    }
  }

  Future<void> _saveApiKey() async {
    debugPrint('[Diagnostic] _saveApiKey entered');
    final key = _apiKeyController.text.trim();
    if (key.isNotEmpty) {
      await _secureStorageService.writeApiKey(key);
      debugPrint('[Diagnostic] _saveApiKey completed');
    } else {
      debugPrint('[Diagnostic] _saveApiKey skipped (key is empty)');
    }
  }

  Future<void> _clearApiKey() async {
    await _secureStorageService.deleteApiKey();
    _apiKeyController.clear();
  }

  Future<void> _initBackend() async {
    await _backendService.startBackend();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _mediaPlayerService.dispose();
    _backendService.stopBackend();
    _apiKeyFocusNode.removeListener(_onApiKeyFocusChanged);
    _apiKeyFocusNode.dispose();
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _handleSelectVideo() async {
    await _saveApiKey();

    setState(() {
      _isLoading = true;
    });

    final result = await FilePicker.pickFile(type: FileType.video);

    if (result != null && result.path != null) {
      final path = result.path!;
      setState(() {
        _selectedVideoFilename = path;
      });
      _mediaPlayerService.open(path);

      _transcripts.clear();
    }

    setState(() {
      _isLoading = false;
    });
  }

  Future<void> _handleTranscribe() async {
    await _saveApiKey();

    if (_selectedVideoFilename == null) return;

    final apiKey = _apiKeyController.text.trim();
    if (apiKey.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please enter a Groq API Key before transcribing.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      final result = await _backendService.transcribeVideo(
        _selectedVideoFilename!,
        apiKey: apiKey,
      );

      if (!mounted) return;

      final segmentsData = result['segments'] as List<dynamic>;
      final parsedSegments = segmentsData.map((data) {
        final startSecs = (data['start_time'] as num).toDouble();
        final endSecs = (data['end_time'] as num).toDouble();
        return TranscriptItem(
          startTime: Duration(milliseconds: (startSecs * 1000).toInt()),
          endTime: Duration(milliseconds: (endSecs * 1000).toInt()),
          text: data['text'] as String,
        );
      }).toList();

      setState(() {
        _transcripts = parsedSegments;
      });

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Transcription complete.')));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Transcription failed: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  void _handleCreateClips() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Clip export not available in this milestone.'),
      ),
    );
  }

  void _handleOpenFolder() {
    // Illustrative logic to open the output folder
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Opened output folder (Illustrative)')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Clip Editor'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0),
            child: Center(
              child: Row(
                children: [
                  Icon(
                    _backendService.isHealthy
                        ? Icons.check_circle
                        : Icons.error,
                    color: _backendService.isHealthy
                        ? Colors.green
                        : Colors.red,
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _backendService.isHealthy
                        ? 'Backend Connected'
                        : 'Backend Disconnected',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Left Column: Input and Segments
          Expanded(
            flex: 2,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  VideoInputSection(
                    filePath: _selectedVideoFilename,
                    isLoading: _isLoading,
                    onSelectVideo: _handleSelectVideo,
                    apiKeyController: _apiKeyController,
                    apiKeyFocusNode: _apiKeyFocusNode,
                    onClearApiKey: _clearApiKey,
                    onApiKeyChanged: (_) => _saveApiKey(),
                  ),
                  if (_selectedVideoFilename != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16.0,
                        vertical: 8.0,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            height: 300,
                            child: _mediaPlayerService.buildVideoWidget(),
                          ),
                          const SizedBox(height: 16),
                          Center(
                            child: ElevatedButton.icon(
                              onPressed:
                                  _isLoading || !_backendService.isHealthy
                                  ? null
                                  : _handleTranscribe,
                              icon: _isLoading
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.transcribe),
                              label: const Text('Transcribe Video'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  TranscriptSection(transcripts: _transcripts),
                  ExportControlsSection(
                    selectedCount: 0,
                    onCreateClips: _handleCreateClips,
                  ),
                ],
              ),
            ),
          ),

          // Right Column: Output
          Expanded(
            flex: 1,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  CompletedClipsSection(
                    completedClips: _completedClips,
                    onOpenFolder: _handleOpenFolder,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
