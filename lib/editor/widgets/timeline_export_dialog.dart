import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;

import '../models/project_models.dart';
import '../../services/backend_service.dart';

/// Modal dialog for configuring and executing timeline video export via FFmpeg.
class TimelineExportDialog extends StatefulWidget {
  final EditorProject project;
  final BackendService backendService;
  final ValueChanged<ExportSettings>? onExportSettingsChanged;

  const TimelineExportDialog({
    super.key,
    required this.project,
    required this.backendService,
    this.onExportSettingsChanged,
  });

  /// Resolves a safe user-owned default directory for exported videos.
  /// Prefers Videos, then Documents, then user home, falling back to systemTemp.
  static String resolveDefaultExportDirectory({
    Map<String, String>? environment,
    bool? isWindows,
    bool Function(String path)? directoryExists,
  }) {
    final windows = isWindows ?? Platform.isWindows;
    final context = windows ? p.windows : p.posix;
    final env = environment ?? Platform.environment;
    final existsFn = directoryExists ?? (path) => Directory(path).existsSync();

    final home = windows
        ? (env['USERPROFILE'] ?? env['HOME'])
        : (env['HOME'] ?? env['USERPROFILE']);

    if (home != null && home.trim().isNotEmpty) {
      final trimmedHome = home.trim();
      final candidates = windows
          ? [
              context.join(trimmedHome, 'Videos'),
              context.join(trimmedHome, 'Documents'),
              trimmedHome,
            ]
          : [
              context.join(trimmedHome, 'Videos'),
              context.join(trimmedHome, 'Movies'),
              context.join(trimmedHome, 'Documents'),
              trimmedHome,
            ];
      for (final candidate in candidates) {
        try {
          if (existsFn(candidate)) {
            return candidate;
          }
        } catch (_) {}
      }
    }

    return Directory.systemTemp.path;
  }

  @override
  State<TimelineExportDialog> createState() => _TimelineExportDialogState();
}

class _TimelineExportDialogState extends State<TimelineExportDialog> {
  // Export Settings
  String _resolutionTier = '1080p'; // '1080p' or '720p'
  String _aspectRatio = '16:9'; // '16:9' or '9:16'
  int _fps = 30; // 24, 30, 60

  late final TextEditingController _outputPathController;

  bool _isRendering = false;
  String? _currentJobId;
  double _progress = 0.0;
  double? _etaSeconds;
  String _status = 'ready'; // 'ready', 'rendering', 'completed', 'cancelled', 'failed'
  String? _errorMessage;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    // Default from project export settings if present
    final initialSettings = widget.project.exportSettings;
    if (initialSettings != null) {
      _fps = initialSettings.fps > 0 ? initialSettings.fps : 30;
      if (initialSettings.resolutionHeight > initialSettings.resolutionWidth) {
        _aspectRatio = '9:16';
        _resolutionTier = initialSettings.resolutionHeight >= 1080 ? '1080p' : '720p';
      } else {
        _aspectRatio = '16:9';
        _resolutionTier = initialSettings.resolutionWidth >= 1920 ? '1080p' : '720p';
      }
    }

    final safeName = widget.project.name.replaceAll(RegExp(r'[^\w\s-]'), '').trim().replaceAll(' ', '_');
    final filename = '${safeName.isNotEmpty ? safeName : "Exported_Video"}.mp4';

    final defaultDir = TimelineExportDialog.resolveDefaultExportDirectory();
    final defaultOut = p.join(defaultDir, filename);
    _outputPathController = TextEditingController(text: defaultOut);
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _outputPathController.dispose();
    super.dispose();
  }

  int get _computedWidth {
    if (_aspectRatio == '9:16') {
      return _resolutionTier == '1080p' ? 1080 : 720;
    } else {
      return _resolutionTier == '1080p' ? 1920 : 1280;
    }
  }

  int get _computedHeight {
    if (_aspectRatio == '9:16') {
      return _resolutionTier == '1080p' ? 1920 : 1280;
    } else {
      return _resolutionTier == '1080p' ? 1080 : 720;
    }
  }

  Future<void> _handleBrowseDestination() async {
    final defaultName = p.basename(_outputPathController.text);
    try {
      final dir = await FilePicker.getDirectoryPath(
        dialogTitle: 'Select export directory',
      );
      if (dir != null && mounted) {
        setState(() {
          _outputPathController.text = p.join(dir, defaultName);
        });
      }
    } catch (e) {
      debugPrint('Error picking directory: $e');
    }
  }

  Future<void> _startExport() async {
    final outputPath = _outputPathController.text.trim();
    if (outputPath.isEmpty) {
      setState(() {
        _errorMessage = 'Please specify an output file destination.';
      });
      return;
    }

    // Check if destination file already exists
    bool overwriteConfirmed = false;
    final file = File(outputPath);
    if (file.existsSync()) {
      final shouldOverwrite = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('File Already Exists'),
          content: Text(
            'The file "${p.basename(outputPath)}" already exists at this destination. Do you want to overwrite it?',
          ),
          actions: [
            TextButton(
              key: const ValueKey('cancel_overwrite_button'),
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              key: const ValueKey('confirm_overwrite_button'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Overwrite'),
            ),
          ],
        ),
      );

      if (shouldOverwrite != true) {
        // User declined overwrite: cancel export without contacting render endpoint
        return;
      }
      overwriteConfirmed = true;
    }

    setState(() {
      _isRendering = true;
      _status = 'rendering';
      _progress = 0.0;
      _etaSeconds = null;
      _errorMessage = null;
    });

    final confirmedSettings = ExportSettings(
      format: 'mp4',
      resolutionWidth: _computedWidth,
      resolutionHeight: _computedHeight,
      fps: _fps,
    );
    widget.onExportSettingsChanged?.call(confirmedSettings);

    final exportSettings = confirmedSettings.toJson();

    try {
      final res = await widget.backendService.renderTimeline(
        projectJson: widget.project.toJson(),
        outputPath: outputPath,
        exportSettings: exportSettings,
        overwrite: overwriteConfirmed,
      );

      final jobId = res['job_id'] as String;
      _currentJobId = jobId;

      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(const Duration(milliseconds: 500), (_) => _pollStatus(jobId));
    } catch (e) {
      final sanitizedMsg = e.toString().replaceFirst('Exception: ', '');
      if (kDebugMode) {
        debugPrint('[TimelineExportDialog] Export request failed: $sanitizedMsg');
      }
      if (mounted) {
        setState(() {
          _status = 'failed';
          _errorMessage = sanitizedMsg;
          _isRendering = false;
        });
      }
    }
  }

  Future<void> _pollStatus(String jobId) async {
    try {
      final statusRes = await widget.backendService.getRenderJobStatus(jobId);
      if (!mounted) return;

      final currentStatus = statusRes['status'] as String;
      final currentProg = (statusRes['progress'] as num?)?.toDouble() ?? 0.0;
      final eta = (statusRes['eta_seconds'] as num?)?.toDouble();
      final err = statusRes['error'] as String?;

      setState(() {
        _status = currentStatus;
        _progress = currentProg;
        _etaSeconds = eta;
        _errorMessage = err;
      });

      if (currentStatus == 'completed' || currentStatus == 'failed' || currentStatus == 'cancelled') {
        _pollTimer?.cancel();
        _pollTimer = null;
        _isRendering = false;
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[TimelineExportDialog] Polling failed for job $jobId: $e');
      }
      // Temporary network poll error, ignore or handle
    }
  }

  Future<void> _cancelExport() async {
    final jobId = _currentJobId;
    if (jobId == null) return;

    _pollTimer?.cancel();
    _pollTimer = null;

    try {
      await widget.backendService.cancelRenderJob(jobId);
    } catch (_) {}

    if (mounted) {
      setState(() {
        _status = 'cancelled';
        _errorMessage = 'Export was cancelled.';
        _isRendering = false;
      });
    }
  }

  void _openFileLocation(String filePath) {
    try {
      if (Platform.isWindows) {
        Process.run('explorer.exe', ['/select,', p.normalize(filePath)]);
      } else if (Platform.isMacOS) {
        Process.run('open', ['-R', filePath]);
      } else if (Platform.isLinux) {
        Process.run('xdg-open', [p.dirname(filePath)]);
      }
    } catch (e) {
      debugPrint('Error opening file location: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      child: Container(
        width: 520,
        padding: const EdgeInsets.all(24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.movie_creation, color: Colors.blueAccent, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _isRendering ? 'Rendering Video...' : 'Export Timeline Video',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  if (!_isRendering)
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                ],
              ),
              const Divider(height: 24),

              if (_status == 'completed') ...[
                _buildSuccessView(),
              ] else if (_isRendering || _status == 'rendering') ...[
                _buildProgressView(),
              ] else ...[
                _buildConfigurationView(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConfigurationView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_errorMessage != null)
          Container(
            padding: const EdgeInsets.all(10),
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(
              color: _status == 'cancelled' ? Colors.orange.shade100 : Colors.red.shade100,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: _status == 'cancelled' ? Colors.orange : Colors.red),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _status == 'cancelled' ? Icons.info : Icons.error,
                  color: _status == 'cancelled' ? Colors.orange.shade800 : Colors.red,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _status == 'cancelled' ? 'Export Cancelled' : 'Export Failed',
                        style: TextStyle(
                          color: _status == 'cancelled' ? Colors.orange.shade900 : Colors.red.shade900,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _errorMessage!,
                        style: TextStyle(
                          color: _status == 'cancelled' ? Colors.orange.shade900 : Colors.red.shade900,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

        // Aspect Ratio selection
        const Text('Aspect Ratio', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('16:9 Landscape'),
              selected: _aspectRatio == '16:9',
              onSelected: (val) {
                if (val) setState(() => _aspectRatio = '16:9');
              },
            ),
            ChoiceChip(
              label: const Text('9:16 Vertical'),
              selected: _aspectRatio == '9:16',
              onSelected: (val) {
                if (val) setState(() => _aspectRatio = '9:16');
              },
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Resolution selection
        const Text('Resolution', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: Text(_aspectRatio == '16:9' ? '1080p (1920x1080)' : '1080p (1080x1920)'),
              selected: _resolutionTier == '1080p',
              onSelected: (val) {
                if (val) setState(() => _resolutionTier = '1080p');
              },
            ),
            ChoiceChip(
              label: Text(_aspectRatio == '16:9' ? '720p (1280x720)' : '720p (720x1280)'),
              selected: _resolutionTier == '720p',
              onSelected: (val) {
                if (val) setState(() => _resolutionTier = '720p');
              },
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Frame rate selection
        const Text('Framerate', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [24, 30, 60].map((f) {
            return ChoiceChip(
              label: Text('$f FPS'),
              selected: _fps == f,
              onSelected: (val) {
                if (val) setState(() => _fps = f);
              },
            );
          }).toList(),
        ),
        const SizedBox(height: 14),

        // Output destination
        const Text('Output Destination (.mp4)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _outputPathController,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                  hintText: 'C:\\path\\to\\output.mp4',
                ),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              onPressed: _handleBrowseDestination,
              icon: const Icon(Icons.folder_open, size: 18),
              label: const Text('Browse...'),
            ),
          ],
        ),
        const SizedBox(height: 24),

        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            const SizedBox(width: 12),
            ElevatedButton.icon(
              onPressed: _startExport,
              icon: const Icon(Icons.file_upload),
              label: const Text('Export Video'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blueAccent,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildProgressView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        LinearProgressIndicator(
          value: (_progress / 100.0).clamp(0.0, 1.0),
          minHeight: 10,
          borderRadius: BorderRadius.circular(5),
        ),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Rendering: ${_progress.toStringAsFixed(1)}%',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            if (_etaSeconds != null)
              Text(
                'ETA: ~${_etaSeconds!.toStringAsFixed(0)}s remaining',
                style: const TextStyle(color: Colors.black54, fontSize: 12),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          'Encoding to: ${_outputPathController.text}',
          style: const TextStyle(fontSize: 11, color: Colors.black45),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            OutlinedButton.icon(
              onPressed: _cancelExport,
              icon: const Icon(Icons.cancel, color: Colors.red),
              label: const Text('Cancel Export', style: TextStyle(color: Colors.red)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSuccessView() {
    final finalPath = _outputPathController.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        const Center(
          child: Icon(Icons.check_circle, color: Colors.green, size: 54),
        ),
        const SizedBox(height: 12),
        const Center(
          child: Text(
            'Export Complete!',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.green),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: Text(
            'Saved to: $finalPath',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: Colors.black87),
          ),
        ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ElevatedButton.icon(
              onPressed: () => _openFileLocation(finalPath),
              icon: const Icon(Icons.folder),
              label: const Text('Open File Location'),
            ),
            const SizedBox(width: 12),
            OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      ],
    );
  }
}
