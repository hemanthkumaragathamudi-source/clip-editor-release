import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models/analysis_models.dart';
import '../models/transcript_item.dart';

typedef ProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments,
);

class BackendService {
  Process? _backendProcess;
  int? _port;
  bool _isHealthy = false;
  String? _startupError;

  bool get isHealthy => _isHealthy;
  int? get port => _port;
  String? get startupError => _startupError;

  @visibleForTesting
  set portForTesting(int p) {
    _port = p;
    _isHealthy = true;
  }

  /// Returns the expected Python executable path within the project virtual environment.
  /// On Windows: `<baseDirectory>/backend/venv/Scripts/python.exe`
  /// On other platforms: `<baseDirectory>/backend/venv/bin/python`
  String getPythonExecutablePath({
    String? baseDirectory,
    bool? isWindows,
  }) {
    final base = baseDirectory ?? Directory.current.path;
    final windows = isWindows ?? Platform.isWindows;
    final context = windows ? p.windows : p.posix;
    return windows
        ? context.join(base, 'backend', 'venv', 'Scripts', 'python.exe')
        : context.join(base, 'backend', 'venv', 'bin', 'python');
  }

  /// Resolves the virtual environment Python executable and verifies it exists.
  /// Throws [FileSystemException] with a clear error message if missing.
  String resolvePythonExecutable({
    String? baseDirectory,
    bool? isWindows,
  }) {
    final pythonPath = getPythonExecutablePath(
      baseDirectory: baseDirectory,
      isWindows: isWindows,
    );
    if (!File(pythonPath).existsSync()) {
      throw FileSystemException(
        'Python virtual environment executable not found at "$pythonPath". '
        'Please ensure the virtual environment is set up at backend/venv.',
        pythonPath,
      );
    }
    return pythonPath;
  }

  Future<void> startBackend({
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    @visibleForTesting ProcessStarter? processStarter,
  }) async {
    // Attempt to start the backend on a free port
    try {
      _startupError = null;
      _port = await _getFreePort();

      final base = baseDirectory ?? Directory.current.path;
      final pythonPath = pythonExecutablePath ??
          resolvePythonExecutable(baseDirectory: base);

      final mainPyPath = p.join(base, 'backend', 'main.py');
      if (!File(mainPyPath).existsSync()) {
        throw FileSystemException(
          'Backend script not found at "$mainPyPath".',
          mainPyPath,
        );
      }

      if (kDebugMode) {
        debugPrint(
          'Starting python backend using $pythonPath from $mainPyPath on port $_port...',
        );
      }

      final starter = processStarter ?? Process.start;
      _backendProcess = await starter(pythonPath, [
        mainPyPath,
        '--port',
        '$_port',
      ]);

      // Optional: listen to output for debugging (can be removed later)
      _backendProcess?.stdout.transform(utf8.decoder).listen((data) {
        if (kDebugMode) debugPrint('Backend stdout: $data');
      });
      _backendProcess?.stderr.transform(utf8.decoder).listen((data) {
        if (kDebugMode) debugPrint('Backend stderr: $data');
      });

      // Poll until healthy
      bool success = await _waitForBackend();
      if (!success) {
        if (kDebugMode) debugPrint('Backend failed to become healthy.');
        _startupError =
            'Backend process started on port $_port but failed to respond to health checks.';
        _isHealthy = false;
      }
    } catch (e) {
      _startupError = e.toString();
      if (kDebugMode) debugPrint('Failed to start backend: $e');
      _isHealthy = false;
      if (rethrowOnError) {
        rethrow;
      }
    }
  }

  Future<void> stopBackend() async {
    if (_backendProcess != null) {
      if (kDebugMode) debugPrint('Stopping backend process...');
      _backendProcess!.kill();
      _backendProcess = null;
      _isHealthy = false;
    }
  }

  String _extractErrorMessage(http.Response response, String fallbackMessage) {
    try {
      final errorBody = jsonDecode(response.body);
      if (errorBody is Map<String, dynamic>) {
        final detail = errorBody['detail'];
        if (detail is String && detail.trim().isNotEmpty) {
          return detail.trim();
        } else if (detail is List && detail.isNotEmpty) {
          final first = detail.first;
          if (first is Map && first['msg'] != null) {
            return '$fallbackMessage: ${first['msg']} (HTTP ${response.statusCode})';
          }
        }
      }
    } catch (_) {
      // Non-JSON body or decoding failure; do not expose raw response body.
    }
    return '$fallbackMessage (HTTP ${response.statusCode})';
  }

  // Exposed for testing
  Future<Map<String, dynamic>> transcribeVideo(
    String path, {
    String? apiKey,
  }) async {
    if (_port == null || !_isHealthy) {
      throw Exception('Backend is not available');
    }

    final uri = Uri.parse('http://127.0.0.1:$_port/transcribe');
    final bodyData = {'file_path': path};
    if (apiKey != null) {
      bodyData['api_key'] = apiKey;
    }

    final response = await http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(bodyData),
    );

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception(
        _extractErrorMessage(response, 'Failed to transcribe video'),
      );
    }
  }

  Future<AnalyzeHighlightsResponse> analyzeHighlights({
    required List<TranscriptItem> segments,
    required int requestedCount,
    String? apiKey,
    List<ExcludedClip>? excludeClips,
  }) async {
    if (_port == null || !_isHealthy) {
      throw Exception('Backend is not available');
    }

    final uri = Uri.parse('http://127.0.0.1:$_port/analyze-highlights');

    final bodyData = {
      'segments': segments
          .map(
            (s) => {
              'start_time': s.startTime.inMilliseconds / 1000.0,
              'end_time': s.endTime.inMilliseconds / 1000.0,
              'text': s.text,
            },
          )
          .toList(),
      'requested_count': requestedCount,
    };
    if (apiKey != null) {
      bodyData['api_key'] = apiKey;
    }
    if (excludeClips != null) {
      bodyData['exclude_clips'] = excludeClips.map((e) => e.toJson()).toList();
    }

    final response = await http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(bodyData),
    );

    if (response.statusCode == 200) {
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      return AnalyzeHighlightsResponse.fromJson(decoded);
    } else {
      throw Exception(
        _extractErrorMessage(response, 'Failed to analyze highlights'),
      );
    }
  }

  Future<List<Map<String, dynamic>>> exportClips({
    required String videoPath,
    required List<Map<String, dynamic>> clips,
  }) async {
    if (_port == null || !_isHealthy) {
      throw Exception('Backend is not available');
    }

    final uri = Uri.parse('http://127.0.0.1:$_port/export-clips');

    final bodyData = {'video_path': videoPath, 'clips': clips};

    final response = await http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(bodyData),
    );

    if (response.statusCode == 200) {
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final results = decoded['results'] as List<dynamic>;
      return results.cast<Map<String, dynamic>>();
    } else {
      throw Exception(
        _extractErrorMessage(response, 'Failed to export clips'),
      );
    }
  }

  // Exposed for testing
  Future<bool> checkHealth(
    int port, {
    int maxRetries = 10,
    Duration delay = const Duration(milliseconds: 500),
  }) async {
    final uri = Uri.parse('http://127.0.0.1:$port/health');

    for (int i = 0; i < maxRetries; i++) {
      try {
        final response = await http
            .get(uri)
            .timeout(const Duration(seconds: 1));
        if (response.statusCode == 200) {
          final data = jsonDecode(response.body);
          if (data['status'] == 'ok') {
            _isHealthy = true;
            return true;
          }
        }
      } catch (e) {
        // Ignored, try again
      }
      await Future.delayed(delay);
    }
    return false;
  }

  Future<bool> _waitForBackend({
    int maxRetries = 10,
    Duration delay = const Duration(milliseconds: 500),
  }) async {
    if (_port == null) return false;
    return checkHealth(_port!, maxRetries: maxRetries, delay: delay);
  }

  Future<int> _getFreePort() async {
    ServerSocket socket = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    int port = socket.port;
    await socket.close();
    return port;
  }
}
