import 'package:flutter/material.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import '../models/transcript_item.dart';
import '../widgets/video_input_section.dart';
import '../widgets/transcript_section.dart';
import '../widgets/export_controls_section.dart';
import '../widgets/completed_clips_section.dart';
import '../widgets/candidate_clip_widget.dart';
import '../models/analysis_models.dart';
import '../services/backend_service.dart';
import '../services/media_player_service.dart';
import '../services/native_media_player_service.dart';
import '../services/secure_storage_service.dart';

class ClipEditorScreen extends StatefulWidget {
  final MediaPlayerService? mediaPlayerService;
  final SecureStorageService? secureStorageService;
  final BackendService? backendService;

  const ClipEditorScreen({
    super.key,
    this.mediaPlayerService,
    this.secureStorageService,
    this.backendService,
  });

  @override
  State<ClipEditorScreen> createState() => _ClipEditorScreenState();
}

class _ClipEditorScreenState extends State<ClipEditorScreen> {
  String? _selectedVideoFilename;
  bool _isLoading = false;
  late final MediaPlayerService _mediaPlayerService;

  late final BackendService _backendService;
  final TextEditingController _apiKeyController = TextEditingController();
  final FocusNode _apiKeyFocusNode = FocusNode();
  final TextEditingController _geminiApiKeyController = TextEditingController();
  final FocusNode _geminiApiKeyFocusNode = FocusNode();
  late final SecureStorageService _secureStorageService;

  @visibleForTesting
  BackendService get backendService => _backendService;

  List<TranscriptItem> _transcripts = [];
  final List<ExportedClip> _completedClips = [];

  List<HighlightCandidate> _candidates = [];
  final Set<String> _selectedCandidateIds = {};
  final List<ExcludedClip> _exclusionHistory = [];
  int _requestedCount = 5;
  bool _isAnalyzing = false;
  bool _isExporting = false;
  String? _analysisNotice;

  @override
  void initState() {
    super.initState();
    _backendService = widget.backendService ?? BackendService();
    _mediaPlayerService =
        widget.mediaPlayerService ?? NativeMediaPlayerService();
    _mediaPlayerService.initialize();

    _secureStorageService =
        widget.secureStorageService ?? DefaultSecureStorageService();

    _loadApiKeys();

    _apiKeyFocusNode.addListener(_onApiKeyFocusChanged);
    _geminiApiKeyFocusNode.addListener(_onGeminiApiKeyFocusChanged);

    _initBackend();
  }

  Future<void> _loadApiKeys() async {
    final groqKey = await _secureStorageService.readApiKey();
    final geminiKey = await _secureStorageService.readGeminiApiKey();
    if (mounted) {
      if (groqKey != null) {
        _apiKeyController.text = groqKey;
      }
      if (geminiKey != null) {
        _geminiApiKeyController.text = geminiKey;
      }
    }
  }

  void _onApiKeyFocusChanged() {
    if (!_apiKeyFocusNode.hasFocus) {
      _saveApiKey();
    }
  }

  void _onGeminiApiKeyFocusChanged() {
    if (!_geminiApiKeyFocusNode.hasFocus) {
      _saveGeminiApiKey();
    }
  }

  Future<void> _saveApiKey() async {
    final key = _apiKeyController.text.trim();
    if (key.isNotEmpty) {
      await _secureStorageService.writeApiKey(key);
    }
  }

  Future<void> _clearApiKey() async {
    await _secureStorageService.deleteApiKey();
    _apiKeyController.clear();
  }

  Future<void> _saveGeminiApiKey() async {
    final key = _geminiApiKeyController.text.trim();
    if (key.isNotEmpty) {
      await _secureStorageService.writeGeminiApiKey(key);
    }
  }

  Future<void> _clearGeminiApiKey() async {
    await _secureStorageService.deleteGeminiApiKey();
    _geminiApiKeyController.clear();
  }

  Future<void> _initBackend() async {
    await _backendService.initBackend();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    if (widget.mediaPlayerService == null) {
      _mediaPlayerService.dispose();
    }
    if (widget.backendService == null) {
      _backendService.stopBackend();
    }
    _apiKeyFocusNode.removeListener(_onApiKeyFocusChanged);
    _apiKeyFocusNode.dispose();
    _apiKeyController.dispose();
    _geminiApiKeyFocusNode.removeListener(_onGeminiApiKeyFocusChanged);
    _geminiApiKeyFocusNode.dispose();
    _geminiApiKeyController.dispose();
    super.dispose();
  }

  Future<void> _handleSelectVideo() async {
    await _saveApiKey();
    await _saveGeminiApiKey();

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
      _candidates.clear();
      _selectedCandidateIds.clear();
      _exclusionHistory.clear();
      _analysisNotice = null;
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
        _candidates.clear();
        _selectedCandidateIds.clear();
        _exclusionHistory.clear();
        _analysisNotice = null;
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

  Future<void> _handleAnalyzeHighlights() async {
    if (_transcripts.isEmpty) return;

    await _saveGeminiApiKey();
    final geminiApiKey = _geminiApiKeyController.text.trim();

    setState(() {
      _isAnalyzing = true;
      _analysisNotice = null;
    });

    try {
      final response = await _backendService.analyzeHighlights(
        segments: _transcripts,
        requestedCount: _requestedCount,
        apiKey: geminiApiKey.isNotEmpty ? geminiApiKey : null,
        excludeClips: _exclusionHistory.isNotEmpty ? _exclusionHistory : null,
      );

      if (!mounted) return;

      setState(() {
        _candidates = response.candidates;
        _analysisNotice = response.notice;

        // Add current candidates to exclusion history for future runs
        for (var c in _candidates) {
          _exclusionHistory.add(
            ExcludedClip(
              id: c.clipId,
              startTime: c.startTime,
              endTime: c.endTime,
              openingWords: c.openingWords,
              closingWords: c.closingWords,
              topic: c.suggestedTitle,
            ),
          );
        }
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Analysis failed: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isAnalyzing = false;
        });
      }
    }
  }

  Future<void> _handleCreateClips() async {
    if (_selectedVideoFilename == null || _selectedCandidateIds.isEmpty) return;

    if (_isExporting) {
      return;
    }

    setState(() {
      _isExporting = true;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Exporting ${_selectedCandidateIds.length} clip(s)...'),
        duration: const Duration(seconds: 2),
      ),
    );

    final clipsToExport = _candidates
        .where((c) => _selectedCandidateIds.contains(c.clipId))
        .map(
          (c) => {
            'id': c.clipId,
            'title': c.suggestedTitle,
            'start_time': c.startTime,
            'end_time': c.endTime,
          },
        )
        .toList();

    try {
      final results = await _backendService.exportClips(
        videoPath: _selectedVideoFilename!,
        clips: clipsToExport,
      );

      if (!mounted) return;

      int successCount = 0;
      int failureCount = 0;

      setState(() {
        for (var result in results) {
          if (result['success'] == true) {
            successCount++;
            final filename = result['filename'] as String;
            final outputPath = result['output_path'] as String;
            if (!_completedClips.any(
              (clip) =>
                  clip.filename == filename && clip.outputPath == outputPath,
            )) {
              _completedClips.add(
                ExportedClip(filename: filename, outputPath: outputPath),
              );
            }
          } else {
            failureCount++;
          }
        }
      });

      if (successCount > 0 && failureCount == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Successfully exported $successCount clip(s).'),
          ),
        );
      } else if (successCount > 0 && failureCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Exported $successCount clip(s), but $failureCount failed.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      } else if (failureCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to export $failureCount clip(s).'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Export failed: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isExporting = false;
        });
      }
    }
  }

  void _handleOpenClip(String path) {
    try {
      final normalizedPath = p.normalize(path);
      if (!File(normalizedPath).existsSync()) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Exported clip file could not be found on disk.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
      if (Platform.isWindows) {
        Process.start('explorer.exe', [normalizedPath]);
      } else if (Platform.isMacOS) {
        Process.start('open', [normalizedPath]);
      } else if (Platform.isLinux) {
        Process.start('xdg-open', [normalizedPath]);
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to open clip: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  void _handleOpenFolder() {
    if (_selectedVideoFilename == null) return;

    // The backend creates a 'ClipEditorExports' folder next to the selected video file.
    try {
      final normalizedDir = p.normalize(
        p.join(p.dirname(_selectedVideoFilename!), 'ClipEditorExports'),
      );
      if (!Directory(normalizedDir).existsSync()) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Export folder does not exist yet. Export a clip first.'),
            backgroundColor: Colors.orange,
          ),
        );
        return;
      }
      if (Platform.isWindows) {
        Process.start('explorer.exe', [normalizedDir]);
      } else if (Platform.isMacOS) {
        Process.start('open', [normalizedDir]);
      } else if (Platform.isLinux) {
        Process.start('xdg-open', [normalizedDir]);
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to open folder: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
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
                    onApiKeySubmitted: (_) => _saveApiKey(),
                    geminiApiKeyController: _geminiApiKeyController,
                    geminiApiKeyFocusNode: _geminiApiKeyFocusNode,
                    onClearGeminiApiKey: _clearGeminiApiKey,
                    onGeminiApiKeySubmitted: (_) => _saveGeminiApiKey(),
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
                  if (_transcripts.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Row(
                        children: [
                          const Text('Request clips:'),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 60,
                            child: DropdownButton<int>(
                              value: _requestedCount,
                              items: List.generate(20, (index) => index + 1)
                                  .map(
                                    (val) => DropdownMenuItem(
                                      value: val,
                                      child: Text(val.toString()),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (val) {
                                if (val != null) {
                                  setState(() => _requestedCount = val);
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed:
                                  _isAnalyzing || !_backendService.isHealthy
                                  ? null
                                  : _handleAnalyzeHighlights,
                              icon: _isAnalyzing
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.auto_awesome),
                              label: const Text('Analyze Highlights'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (_analysisNotice != null && _analysisNotice!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16.0),
                      child: Text(
                        _analysisNotice!,
                        style: const TextStyle(
                          color: Colors.orange,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ),
                  ..._candidates.map(
                    (candidate) => CandidateClipWidget(
                      candidate: candidate,
                      isSelected: _selectedCandidateIds.contains(
                        candidate.clipId,
                      ),
                      onChanged: (bool? selected) {
                        setState(() {
                          if (selected == true) {
                            _selectedCandidateIds.add(candidate.clipId);
                          } else {
                            _selectedCandidateIds.remove(candidate.clipId);
                          }
                        });
                      },
                    ),
                  ),
                  ExportControlsSection(
                    selectedCount: _selectedCandidateIds.length,
                    onCreateClips: _isExporting ? () {} : _handleCreateClips,
                  ),
                  CompletedClipsSection(
                    completedClips: _completedClips,
                    onOpenFolder: _handleOpenFolder,
                    onOpenClip: _handleOpenClip,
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
