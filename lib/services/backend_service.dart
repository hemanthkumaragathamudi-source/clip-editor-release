import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models/analysis_models.dart';
import '../models/transcript_item.dart';
import 'transcription_repository.dart';

enum BackendMode {
  none,
  managed,
  external,
}

typedef ProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments,
);

class BackendService {
  Process? _backendProcess;
  int? _port;
  bool _isHealthy = false;
  String? _startupError;
  BackendMode _mode = BackendMode.none;
  Future<void>? _initFuture;

  bool get isHealthy => _isHealthy;
  int? get port => _port;
  String? get startupError => _startupError;
  BackendMode get mode => _mode;
  bool get isManaged => _mode == BackendMode.managed;
  bool get isExternal => _mode == BackendMode.external;

  @visibleForTesting
  set portForTesting(int p) {
    _port = p;
    _isHealthy = true;
    _mode = BackendMode.external;
  }

  @visibleForTesting
  set managedProcessForTesting(Process process) {
    _backendProcess = process;
    _mode = BackendMode.managed;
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

  /// Verifies whether a running backend on [port] is healthy and compatible with
  /// required endpoints (checks /health status 'ok' and /openapi.json contains /render-timeline).
  Future<bool> verifyBackendCompatibility(
    int port, {
    http.Client? client,
    Duration timeout = const Duration(milliseconds: 600),
  }) async {
    final httpClient = client ?? http.Client();
    final shouldClose = client == null;
    try {
      final healthUri = Uri.parse('http://127.0.0.1:$port/health');
      final healthRes = await httpClient.get(healthUri).timeout(timeout);
      final isHealth200 = healthRes.statusCode == 200;
      bool isStatusOk = false;
      if (isHealth200) {
        try {
          final data = jsonDecode(healthRes.body);
          if (data is Map && data['status'] == 'ok') {
            isStatusOk = true;
          }
        } catch (_) {}
      }

      final openapiUri = Uri.parse('http://127.0.0.1:$port/openapi.json');
      final openapiRes = await httpClient.get(openapiUri).timeout(timeout);
      final isOpenapi200 = openapiRes.statusCode == 200;
      bool hasRenderEndpoint = false;
      if (isOpenapi200) {
        try {
          final openapiData = jsonDecode(openapiRes.body);
          if (openapiData is Map && openapiData['paths'] is Map) {
            final paths = openapiData['paths'] as Map;
            hasRenderEndpoint = paths.containsKey('/render-timeline');
          }
        } catch (_) {}
      }

      final isCompatible = isStatusOk && hasRenderEndpoint;

      if (kDebugMode) {
        debugPrint(
          '[BackendService] Health check on port $port: healthy=$isStatusOk, compatible=$hasRenderEndpoint',
        );
      }

      return isCompatible;
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '[BackendService] Health check on port $port failed: $e',
        );
      }
      return false;
    } finally {
      if (shouldClose) {
        httpClient.close();
      }
    }
  }

  /// Initializes the backend with discovery:
  /// 1. Reuses existing healthy backend if already connected.
  /// 2. If [checkExisting] is true, probes [defaultExternalPort] (8000). If compatible, adopts it.
  /// 3. Otherwise starts a managed backend on an ephemeral dynamic port.
  Future<void> initBackend({
    int defaultExternalPort = 8000,
    bool checkExisting = true,
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    @visibleForTesting ProcessStarter? processStarter,
    @visibleForTesting http.Client? httpClient,
  }) async {
    if (_isHealthy && _port != null) {
      if (kDebugMode) {
        debugPrint(
          '[BackendService] Backend already initialized and healthy on port $_port ($_mode). Reusing.',
        );
      }
      return;
    }

    if (_initFuture != null) {
      return _initFuture!;
    }

    _initFuture = _doInitBackend(
      defaultExternalPort: defaultExternalPort,
      checkExisting: checkExisting,
      baseDirectory: baseDirectory,
      pythonExecutablePath: pythonExecutablePath,
      rethrowOnError: rethrowOnError,
      processStarter: processStarter,
      httpClient: httpClient,
    );

    try {
      await _initFuture!;
    } finally {
      _initFuture = null;
    }
  }

  Future<void> _doInitBackend({
    required int defaultExternalPort,
    required bool checkExisting,
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    ProcessStarter? processStarter,
    http.Client? httpClient,
  }) async {
    _startupError = null;

    if (checkExisting) {
      if (kDebugMode) {
        debugPrint(
          '[BackendService] Discovery: Checking for existing backend on port $defaultExternalPort...',
        );
      }

      final isCompatible = await verifyBackendCompatibility(
        defaultExternalPort,
        client: httpClient,
      );

      if (isCompatible) {
        _port = defaultExternalPort;
        _isHealthy = true;
        _mode = BackendMode.external;
        _backendProcess = null;
        if (kDebugMode) {
          debugPrint(
            '[BackendService] Selected port: $_port. Backend ownership: externally adopted',
          );
        }
        return;
      } else {
        if (kDebugMode) {
          debugPrint(
            '[BackendService] Port $defaultExternalPort is unavailable or incompatible. Proceeding with managed backend startup.',
          );
        }
      }
    }

    await _startManagedBackend(
      baseDirectory: baseDirectory,
      pythonExecutablePath: pythonExecutablePath,
      rethrowOnError: rethrowOnError,
      processStarter: processStarter,
    );
  }

  Future<void> _startManagedBackend({
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    ProcessStarter? processStarter,
  }) async {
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
          '[BackendService] Starting managed python backend using $pythonPath on port $_port...',
        );
      }

      final starter = processStarter ?? Process.start;
      _backendProcess = await starter(pythonPath, [
        mainPyPath,
        '--port',
        '$_port',
      ]);
      _mode = BackendMode.managed;

      _backendProcess?.stdout.transform(utf8.decoder).listen((data) {
        if (kDebugMode) debugPrint('Backend stdout: $data');
      });
      _backendProcess?.stderr.transform(utf8.decoder).listen((data) {
        if (kDebugMode) debugPrint('Backend stderr: $data');
      });

      // Poll until healthy
      bool success = await _waitForBackend();
      if (!success) {
        if (kDebugMode) debugPrint('[BackendService] Managed backend failed to become healthy.');
        _startupError =
            'Backend process started on port $_port but failed to respond to health checks.';
        _isHealthy = false;
        _mode = BackendMode.none;
      } else {
        if (kDebugMode) {
          debugPrint(
            '[BackendService] Selected port: $_port. Backend ownership: managed',
          );
        }
      }
    } catch (e) {
      _startupError = e.toString();
      if (kDebugMode) debugPrint('[BackendService] Failed to start managed backend: $e');
      _isHealthy = false;
      _mode = BackendMode.none;
      if (rethrowOnError) {
        rethrow;
      }
    }
  }

  Future<void> startBackend({
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    @visibleForTesting ProcessStarter? processStarter,
    bool checkExisting = false,
    int defaultExternalPort = 8000,
    @visibleForTesting http.Client? httpClient,
  }) async {
    if (checkExisting) {
      return initBackend(
        defaultExternalPort: defaultExternalPort,
        checkExisting: true,
        baseDirectory: baseDirectory,
        pythonExecutablePath: pythonExecutablePath,
        rethrowOnError: rethrowOnError,
        processStarter: processStarter,
        httpClient: httpClient,
      );
    }
    return _startManagedBackend(
      baseDirectory: baseDirectory,
      pythonExecutablePath: pythonExecutablePath,
      rethrowOnError: rethrowOnError,
      processStarter: processStarter,
    );
  }

  Future<void> stopBackend() async {
    if (_mode == BackendMode.managed && _backendProcess != null) {
      if (kDebugMode) debugPrint('[BackendService] Stopping managed backend process...');
      _backendProcess!.kill();
      _backendProcess = null;
    } else if (_mode == BackendMode.external) {
      if (kDebugMode) {
        debugPrint('[BackendService] Leaving external backend process running on port $_port.');
      }
    }
    _isHealthy = false;
    _port = null;
    _mode = BackendMode.none;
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
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final segments = decoded['segments'];
      if (segments is List) {
        final parsed = segments.map((data) {
          final startSeconds = (data['start'] as num?)?.toDouble() ??
              (data['start_time'] as num?)?.toDouble() ??
              0.0;
          final endSeconds = (data['end'] as num?)?.toDouble() ??
              (data['end_time'] as num?)?.toDouble() ??
              (startSeconds + 2.0);
          return TranscriptItem(
            startTime: Duration(milliseconds: (startSeconds * 1000).toInt()),
            endTime: Duration(milliseconds: (endSeconds * 1000).toInt()),
            text: (data['text'] as String?) ?? '',
          );
        }).toList();
        TranscriptionRepository.instance.setTranscripts(parsed);
      }
      return decoded;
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

  Future<Map<String, dynamic>> renderTimeline({
    required Map<String, dynamic> projectJson,
    required String outputPath,
    Map<String, dynamic>? exportSettings,
    bool overwrite = false,
  }) async {
    if (_port == null || !_isHealthy) {
      if (kDebugMode) {
        debugPrint(
          '[BackendService] renderTimeline preflight check failed: '
          'port=$_port, isHealthy=$_isHealthy',
        );
      }
      throw Exception('Backend is not available');
    }

    final uri = Uri.parse('http://127.0.0.1:$_port/render-timeline');
    final bodyData = <String, dynamic>{
      'project': projectJson,
      'output_path': outputPath,
      'overwrite': overwrite,
    };
    if (exportSettings != null) {
      bodyData['export_settings'] = exportSettings;
    }

    if (kDebugMode) {
      debugPrint('[BackendService] POST $uri (overwrite: $overwrite)');
    }

    final response = await http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(bodyData),
    );

    if (kDebugMode) {
      debugPrint(
        '[BackendService] POST $uri -> HTTP ${response.statusCode}',
      );
    }

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      final sanitizedError = _extractErrorMessage(
        response,
        'Failed to start timeline render',
      );
      if (kDebugMode) {
        debugPrint(
          '[BackendService] POST $uri failed: status=${response.statusCode}, error=$sanitizedError',
        );
      }
      throw Exception(sanitizedError);
    }
  }

  Future<Map<String, dynamic>> getRenderJobStatus(String jobId) async {
    if (_port == null || !_isHealthy) {
      if (kDebugMode) {
        debugPrint(
          '[BackendService] getRenderJobStatus preflight check failed: '
          'port=$_port, isHealthy=$_isHealthy',
        );
      }
      throw Exception('Backend is not available');
    }

    final uri = Uri.parse('http://127.0.0.1:$_port/render-timeline/$jobId');
    if (kDebugMode) {
      debugPrint('[BackendService] GET $uri');
    }
    final response = await http.get(uri);

    if (kDebugMode) {
      debugPrint(
        '[BackendService] GET $uri -> HTTP ${response.statusCode}',
      );
    }

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      final sanitizedError = _extractErrorMessage(
        response,
        'Failed to get render job status',
      );
      if (kDebugMode) {
        debugPrint(
          '[BackendService] GET $uri failed: status=${response.statusCode}, error=$sanitizedError',
        );
      }
      throw Exception(sanitizedError);
    }
  }

  Future<Map<String, dynamic>> cancelRenderJob(String jobId) async {
    if (_port == null || !_isHealthy) {
      if (kDebugMode) {
        debugPrint(
          '[BackendService] cancelRenderJob preflight check failed: '
          'port=$_port, isHealthy=$_isHealthy',
        );
      }
      throw Exception('Backend is not available');
    }

    final uri = Uri.parse(
      'http://127.0.0.1:$_port/render-timeline/$jobId/cancel',
    );
    if (kDebugMode) {
      debugPrint('[BackendService] POST $uri');
    }
    final response = await http.post(uri);

    if (kDebugMode) {
      debugPrint(
        '[BackendService] POST $uri -> HTTP ${response.statusCode}',
      );
    }

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      final sanitizedError = _extractErrorMessage(
        response,
        'Failed to cancel render job',
      );
      if (kDebugMode) {
        debugPrint(
          '[BackendService] POST $uri failed: status=${response.statusCode}, error=$sanitizedError',
        );
      }
      throw Exception(sanitizedError);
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
