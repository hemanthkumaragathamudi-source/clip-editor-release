import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models/analysis_models.dart';
import '../models/transcript_item.dart';
import 'media_tool_resolver.dart';
import 'transcription_repository.dart';
import 'windows_process_guardian.dart';

enum BackendMode {
  none,
  managed,
  external,
}

/// Resolved filesystem paths for launching the managed Python backend.
class BackendDeploymentPaths {
  final String rootDirectory;
  final String pythonExecutable;
  final String mainScriptPath;
  final bool isPackaged;

  const BackendDeploymentPaths({
    required this.rootDirectory,
    required this.pythonExecutable,
    required this.mainScriptPath,
    required this.isPackaged,
  });
}

typedef ProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments,
);

class BackendService {
  static const String authTokenHeader = 'X-Clip-Editor-Token';

  static const Duration defaultTranscribeTimeout = Duration(minutes: 10);
  static const Duration defaultAnalyzeHighlightsTimeout = Duration(minutes: 6);
  static const Duration defaultExportClipsTimeout = Duration(minutes: 15);
  static const Duration defaultRenderTimelineTimeout = Duration(seconds: 30);
  static const Duration defaultRenderStatusTimeout = Duration(seconds: 10);
  static const Duration defaultCancelRenderTimeout = Duration(seconds: 10);

  final ProcessTreeGuardian Function()? _processGuardianFactory;
  final bool _deliverAuthTokenViaStdinWhenInjected;
  final Duration _transcribeTimeout;
  final Duration _analyzeHighlightsTimeout;
  final Duration _exportClipsTimeout;
  final Duration _renderTimelineTimeout;
  final Duration _renderStatusTimeout;
  final Duration _cancelRenderTimeout;

  BackendService({
    @visibleForTesting ProcessTreeGuardian Function()? processGuardianFactory,
    @visibleForTesting bool deliverAuthTokenViaStdinWhenInjected = false,
    Duration transcribeTimeout = defaultTranscribeTimeout,
    Duration analyzeHighlightsTimeout = defaultAnalyzeHighlightsTimeout,
    Duration exportClipsTimeout = defaultExportClipsTimeout,
    Duration renderTimelineTimeout = defaultRenderTimelineTimeout,
    Duration renderStatusTimeout = defaultRenderStatusTimeout,
    Duration cancelRenderTimeout = defaultCancelRenderTimeout,
  })  : _processGuardianFactory = processGuardianFactory,
        _deliverAuthTokenViaStdinWhenInjected =
            deliverAuthTokenViaStdinWhenInjected,
        _transcribeTimeout = transcribeTimeout,
        _analyzeHighlightsTimeout = analyzeHighlightsTimeout,
        _exportClipsTimeout = exportClipsTimeout,
        _renderTimelineTimeout = renderTimelineTimeout,
        _renderStatusTimeout = renderStatusTimeout,
        _cancelRenderTimeout = cancelRenderTimeout;

  Process? _backendProcess;
  ProcessTreeGuardian? _activeGuardian;
  bool _usingInjectedProcess = false;
  int? _port;
  bool _isHealthy = false;
  String? _startupError;
  String? _sessionToken;
  BackendMode _mode = BackendMode.none;
  Future<void>? _initFuture;
  Future<void>? _stopFuture;
  int _lifecycleEpoch = 0;

  bool get isHealthy => _isHealthy;
  int? get port => _port;
  String? get startupError => _startupError;
  BackendMode get mode => _mode;
  bool get isManaged => _mode == BackendMode.managed;
  bool get isExternal => _mode == BackendMode.external;
  @visibleForTesting
  int? get backendProcessPid => _backendProcess?.pid;
  @visibleForTesting
  bool get isStopping => _stopFuture != null;
  @visibleForTesting
  bool get hasSessionToken => _sessionToken != null && _sessionToken!.isNotEmpty;

  @visibleForTesting
  set portForTesting(int p) {
    _port = p;
    _isHealthy = true;
    _mode = BackendMode.external;
  }

  @visibleForTesting
  set sessionTokenForTesting(String? token) {
    _sessionToken = token;
  }

  @visibleForTesting
  set managedProcessForTesting(Process process) {
    _backendProcess = process;
    _activeGuardian = null;
    _usingInjectedProcess = true;
    _mode = BackendMode.managed;
    _isHealthy = true;
  }

  /// Returns candidate packaged Python paths inside [backendDirectory].
  static List<String> getPackagedPythonCandidates({
    required String backendDirectory,
    bool? isWindows,
  }) {
    final windows = isWindows ?? Platform.isWindows;
    final context = windows ? p.windows : p.posix;
    if (windows) {
      return [
        context.join(backendDirectory, 'runtime', 'python.exe'),
        context.join(backendDirectory, 'venv', 'Scripts', 'python.exe'),
      ];
    }
    return [
      context.join(backendDirectory, 'runtime', 'bin', 'python'),
      context.join(backendDirectory, 'venv', 'bin', 'python'),
    ];
  }

  /// Resolves backend runtime paths using executable-relative packaged layout
  /// first, falling back to development workspace paths when running via
  /// `flutter run` or `flutter test`.
  BackendDeploymentPaths resolveBackendDeploymentPaths({
    String? baseDirectory,
    String? pythonExecutablePath,
    String? executablePath,
    String? currentDirectory,
    bool? isWindows,
  }) {
    final windows = isWindows ?? Platform.isWindows;
    final context = windows ? p.windows : p.posix;

    if (baseDirectory != null || pythonExecutablePath != null) {
      final base = baseDirectory ?? currentDirectory ?? Directory.current.path;
      final resolvedPython =
          pythonExecutablePath ??
          resolvePythonExecutable(baseDirectory: base, isWindows: windows);
      final mainPyPath = context.join(base, 'backend', 'main.py');
      if (!File(mainPyPath).existsSync()) {
        throw FileSystemException(
          'Backend script not found at "$mainPyPath".',
          mainPyPath,
        );
      }
      return BackendDeploymentPaths(
        rootDirectory: base,
        pythonExecutable: resolvedPython,
        mainScriptPath: mainPyPath,
        isPackaged: false,
      );
    }

    final resolvedExe = executablePath ?? Platform.resolvedExecutable;
    final exeDir = context.dirname(resolvedExe);
    final packagedBackendDir = context.join(exeDir, 'backend');
    final packagedMainPy = context.join(packagedBackendDir, 'main.py');

    if (File(packagedMainPy).existsSync()) {
      for (final candidate in getPackagedPythonCandidates(
        backendDirectory: packagedBackendDir,
        isWindows: windows,
      )) {
        if (File(candidate).existsSync()) {
          return BackendDeploymentPaths(
            rootDirectory: exeDir,
            pythonExecutable: candidate,
            mainScriptPath: packagedMainPy,
            isPackaged: true,
          );
        }
      }
      throw FileSystemException(
        'Packaged Python runtime executable not found under "$packagedBackendDir".',
        packagedMainPy,
      );
    }

    final candidateDevRoots = <String>[
      currentDirectory ?? Directory.current.path,
    ];
    var probeDir = exeDir;
    for (int i = 0; i < 6; i++) {
      final parent = context.dirname(probeDir);
      if (parent == probeDir) break;
      probeDir = parent;
      if (!candidateDevRoots.contains(probeDir)) {
        candidateDevRoots.add(probeDir);
      }
    }

    for (final root in candidateDevRoots) {
      final devMainPy = context.join(root, 'backend', 'main.py');
      final devPython = getPythonExecutablePath(
        baseDirectory: root,
        isWindows: windows,
      );
      if (File(devMainPy).existsSync() && File(devPython).existsSync()) {
        return BackendDeploymentPaths(
          rootDirectory: root,
          pythonExecutable: devPython,
          mainScriptPath: devMainPy,
          isPackaged: false,
        );
      }
    }

    final fallbackBase = currentDirectory ?? Directory.current.path;
    final resolvedPython = resolvePythonExecutable(
      baseDirectory: fallbackBase,
      isWindows: windows,
    );
    final fallbackMainPy = context.join(fallbackBase, 'backend', 'main.py');
    if (!File(fallbackMainPy).existsSync()) {
      throw FileSystemException(
        'Backend script not found at "$fallbackMainPy".',
        fallbackMainPy,
      );
    }
    return BackendDeploymentPaths(
      rootDirectory: fallbackBase,
      pythonExecutable: resolvedPython,
      mainScriptPath: fallbackMainPy,
      isPackaged: false,
    );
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

  String _generateSessionToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  Map<String, String> _buildAuthHeaders({Map<String, String>? extra}) {
    final headers = <String, String>{};
    if (extra != null) {
      headers.addAll(extra);
    }
    final token = _sessionToken;
    if (token != null && token.isNotEmpty) {
      headers[authTokenHeader] = token;
    }
    return headers;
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
      bool authRequired = false;
      if (isHealth200) {
        try {
          final data = jsonDecode(healthRes.body);
          if (data is Map && data['status'] == 'ok') {
            isStatusOk = true;
            authRequired = data['auth_required'] == true;
          }
        } catch (_) {}
      }

      if (!isStatusOk || authRequired) {
        if (kDebugMode && authRequired) {
          debugPrint(
            '[BackendService] External backend on port $port requires session auth; starting managed backend instead.',
          );
        }
        return false;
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
    final startEpoch = _lifecycleEpoch;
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
      if (startEpoch != _lifecycleEpoch) {
        return;
      }

      if (isCompatible) {
        _port = defaultExternalPort;
        _isHealthy = true;
        _mode = BackendMode.external;
        _backendProcess = null;
        _activeGuardian = null;
        _usingInjectedProcess = false;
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
      expectedEpoch: startEpoch,
    );
  }

  Future<void> _startManagedBackend({
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    ProcessStarter? processStarter,
    int? expectedEpoch,
  }) async {
    final startEpoch = expectedEpoch ?? _lifecycleEpoch;
    Process? spawnedProcess;
    ProcessTreeGuardian? guardian;

    try {
      _startupError = null;
      final freePort = await _getFreePort();
      if (startEpoch != _lifecycleEpoch) {
        return;
      }
      _port = freePort;

      final deployment = resolveBackendDeploymentPaths(
        baseDirectory: baseDirectory,
        pythonExecutablePath: pythonExecutablePath,
      );
      final pythonPath = deployment.pythonExecutable;
      final mainPyPath = deployment.mainScriptPath;

      if (kDebugMode) {
        debugPrint(
          '[BackendService] Starting managed python backend using $pythonPath on port $_port...',
        );
      }

      final backendEnv = processStarter == null
          ? MediaToolResolver.buildBackendEnvironment()
          : null;
      final sessionToken = _generateSessionToken();
      final useStdinAuth =
          processStarter == null || _deliverAuthTokenViaStdinWhenInjected;
      final launchArgs = <String>[
        mainPyPath,
        '--port',
        '$_port',
        if (useStdinAuth) '--auth-token-stdin',
      ];

      if (processStarter != null) {
        spawnedProcess = await processStarter(pythonPath, launchArgs);
      } else {
        spawnedProcess = await Process.start(
          pythonPath,
          launchArgs,
          workingDirectory: p.dirname(mainPyPath),
          environment: backendEnv,
        );
      }

      if (useStdinAuth) {
        try {
          spawnedProcess.stdin.writeln(sessionToken);
          await spawnedProcess.stdin.flush();
          await spawnedProcess.stdin.close();
        } catch (_) {}
      }

      final usingInjectedStarter = processStarter != null;
      if (!usingInjectedStarter || _processGuardianFactory != null) {
        guardian = _processGuardianFactory?.call() ?? WindowsProcessGuardian();
        guardian.attachProcess(spawnedProcess);
      }

      if (startEpoch != _lifecycleEpoch) {
        _sessionToken = null;
        await _terminateProcessHandle(
          spawnedProcess,
          guardian: guardian,
          allowGuardianTermination:
              !usingInjectedStarter || _processGuardianFactory != null,
        );
        return;
      }

      _backendProcess = spawnedProcess;
      _activeGuardian = guardian;
      _usingInjectedProcess = usingInjectedStarter;
      _sessionToken = sessionToken;
      _mode = BackendMode.managed;

      spawnedProcess.stdout.transform(utf8.decoder).listen(
        (data) {
          if (kDebugMode) debugPrint('Backend stdout: $data');
        },
        onError: (_) {},
      );
      spawnedProcess.stderr.transform(utf8.decoder).listen(
        (data) {
          if (kDebugMode) debugPrint('Backend stderr: $data');
        },
        onError: (_) {},
      );

      // Poll until healthy
      final success = await _waitForBackend(
        shouldAbort: () => startEpoch != _lifecycleEpoch,
      );
      if (startEpoch != _lifecycleEpoch) {
        if (identical(_backendProcess, spawnedProcess)) {
          _backendProcess = null;
          _activeGuardian = null;
          _usingInjectedProcess = false;
          _sessionToken = null;
        }
        await _terminateProcessHandle(
          spawnedProcess,
          guardian: guardian,
          allowGuardianTermination:
              !usingInjectedStarter || _processGuardianFactory != null,
        );
        return;
      }

      if (!success) {
        if (kDebugMode) {
          debugPrint(
            '[BackendService] Managed backend failed to become healthy.',
          );
        }
        _startupError =
            'Backend process started on port $_port but failed to respond to health checks.';
        _isHealthy = false;
        _mode = BackendMode.none;
        _port = null;
        if (identical(_backendProcess, spawnedProcess)) {
          _backendProcess = null;
          _activeGuardian = null;
          _usingInjectedProcess = false;
          _sessionToken = null;
        }
        await _terminateProcessHandle(
          spawnedProcess,
          guardian: guardian,
          allowGuardianTermination:
              !usingInjectedStarter || _processGuardianFactory != null,
        );
      } else {
        if (kDebugMode) {
          debugPrint(
            '[BackendService] Selected port: $_port. Backend ownership: managed',
          );
        }
      }
    } catch (e) {
      if (spawnedProcess != null && identical(_backendProcess, spawnedProcess)) {
        _backendProcess = null;
        _activeGuardian = null;
        _usingInjectedProcess = false;
        _sessionToken = null;
      }
      if (spawnedProcess != null) {
        await _terminateProcessHandle(
          spawnedProcess,
          guardian: guardian,
          allowGuardianTermination:
              processStarter == null || _processGuardianFactory != null,
        );
      }
      _startupError = e.toString();
      if (kDebugMode) {
        debugPrint('[BackendService] Failed to start managed backend: $e');
      }
      _isHealthy = false;
      _port = null;
      _sessionToken = null;
      _mode = BackendMode.none;
      if (rethrowOnError) {
        rethrow;
      }
    }
  }

  Future<void> _terminateProcessHandle(
    Process process, {
    ProcessTreeGuardian? guardian,
    bool allowGuardianTermination = true,
  }) async {
    if (allowGuardianTermination && guardian != null) {
      try {
        await guardian.terminateAndWait(process);
        return;
      } catch (_) {}
    }

    try {
      process.kill();
    } catch (_) {}

    try {
      await process.exitCode.timeout(
        const Duration(seconds: 3),
        onTimeout: () => -1,
      );
    } catch (_) {}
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

  /// Idempotently stops an owned managed backend and any child processes.
  /// Never terminates an externally adopted backend.
  Future<void> stopBackend() {
    _lifecycleEpoch++;
    final activeStop = _stopFuture;
    if (activeStop != null) {
      return activeStop;
    }

    late final Future<void> stopOp;
    stopOp = _performStopBackend().whenComplete(() {
      if (identical(_stopFuture, stopOp)) {
        _stopFuture = null;
      }
    });
    _stopFuture = stopOp;
    return stopOp;
  }

  Future<void> _performStopBackend() async {
    final mode = _mode;
    final proc = _backendProcess;
    final guardian = _activeGuardian;
    final usingInjected = _usingInjectedProcess;

    _backendProcess = null;
    _activeGuardian = null;
    _usingInjectedProcess = false;
    _sessionToken = null;
    _isHealthy = false;
    _port = null;
    _mode = BackendMode.none;

    if (mode == BackendMode.external) {
      if (kDebugMode) {
        debugPrint('[BackendService] Leaving external backend process running.');
      }
      return;
    }

    if (proc != null) {
      if (kDebugMode) {
        debugPrint(
          '[BackendService] Stopping managed backend process tree (PID ${proc.pid})...',
        );
      }
      await _terminateProcessHandle(
        proc,
        guardian: guardian,
        allowGuardianTermination:
            !usingInjected || _processGuardianFactory != null,
      );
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

  Future<http.Response> _sendWithTimeout(
    Future<http.Response> Function() requestFn, {
    required Duration timeout,
    required String operationLabel,
  }) async {
    try {
      return await requestFn().timeout(timeout);
    } on TimeoutException {
      throw Exception('$operationLabel timed out after ${timeout.inSeconds}s.');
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

    final response = await _sendWithTimeout(
      () => http.post(
        uri,
        headers: _buildAuthHeaders(extra: {'Content-Type': 'application/json'}),
        body: jsonEncode(bodyData),
      ),
      timeout: _transcribeTimeout,
      operationLabel: 'Video transcription request',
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

    final response = await _sendWithTimeout(
      () => http.post(
        uri,
        headers: _buildAuthHeaders(extra: {'Content-Type': 'application/json'}),
        body: jsonEncode(bodyData),
      ),
      timeout: _analyzeHighlightsTimeout,
      operationLabel: 'Highlight analysis request',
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

    final response = await _sendWithTimeout(
      () => http.post(
        uri,
        headers: _buildAuthHeaders(extra: {'Content-Type': 'application/json'}),
        body: jsonEncode(bodyData),
      ),
      timeout: _exportClipsTimeout,
      operationLabel: 'Clip export request',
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

    final response = await _sendWithTimeout(
      () => http.post(
        uri,
        headers: _buildAuthHeaders(extra: {'Content-Type': 'application/json'}),
        body: jsonEncode(bodyData),
      ),
      timeout: _renderTimelineTimeout,
      operationLabel: 'Timeline render start request',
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
    final response = await _sendWithTimeout(
      () => http.get(uri, headers: _buildAuthHeaders()),
      timeout: _renderStatusTimeout,
      operationLabel: 'Render status request',
    );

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
    final response = await _sendWithTimeout(
      () => http.post(uri, headers: _buildAuthHeaders()),
      timeout: _cancelRenderTimeout,
      operationLabel: 'Cancel render job request',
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
    bool Function()? shouldAbort,
  }) async {
    final uri = Uri.parse('http://127.0.0.1:$port/health');

    for (int i = 0; i < maxRetries; i++) {
      if (shouldAbort?.call() == true) {
        return false;
      }
      try {
        final response = await http
            .get(uri, headers: _buildAuthHeaders())
            .timeout(const Duration(seconds: 1));
        if (shouldAbort?.call() == true) {
          return false;
        }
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
      if (shouldAbort?.call() == true) {
        return false;
      }
      await Future.delayed(delay);
    }
    return false;
  }

  Future<bool> _waitForBackend({
    int maxRetries = 10,
    Duration delay = const Duration(milliseconds: 500),
    bool Function()? shouldAbort,
  }) async {
    if (_port == null) return false;
    return checkHealth(
      _port!,
      maxRetries: maxRetries,
      delay: delay,
      shouldAbort: shouldAbort,
    );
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
