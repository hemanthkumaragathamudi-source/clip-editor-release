import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models/analysis_models.dart';
import '../models/transcript_item.dart';

class BackendService {
  Process? _backendProcess;
  int? _port;
  bool _isHealthy = false;

  bool get isHealthy => _isHealthy;
  int? get port => _port;

  @visibleForTesting
  set portForTesting(int p) {
    _port = p;
    _isHealthy = true;
  }

  Future<void> startBackend() async {
    // Attempt to start the backend on a free port
    try {
      _port = await _getFreePort();

      // The path to the Python backend script will depend on execution context,
      // but for this milestone we assume we are running from the app root and
      // python is in the PATH (or we are in a dev environment).
      // We'll launch Python using 'python' assuming it's configured for the environment.
      final mainPyPath = p.join(Directory.current.path, 'backend', 'main.py');

      if (kDebugMode) {
        debugPrint(
          'Starting python backend from $mainPyPath on port $_port...',
        );
      }

      _backendProcess = await Process.start('python', [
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
        _isHealthy = false;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Failed to start backend: $e');
      _isHealthy = false;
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
      final errorBody = jsonDecode(response.body);
      throw Exception(errorBody['detail'] ?? 'Failed to transcribe video');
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
      final errorBody = jsonDecode(response.body);
      throw Exception(errorBody['detail'] ?? 'Failed to analyze highlights');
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

    final bodyData = {
      'video_path': videoPath,
      'clips': clips,
    };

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
      final errorBody = jsonDecode(response.body);
      throw Exception(errorBody['detail'] ?? 'Failed to export clips');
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
