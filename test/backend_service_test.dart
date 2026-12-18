import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/media_tool_resolver.dart';
import 'package:clip_editor/services/windows_process_guardian.dart';
import 'package:clip_editor/models/analysis_models.dart';
import 'package:clip_editor/models/transcript_item.dart';

void main() {
  group('BackendService checkHealth Tests', () {
    HttpServer? server;
    int port = 0;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server!.port;
    });

    tearDown(() async {
      await server?.close(force: true);
    });

    test('isHealthy is true when backend returns status ok', () async {
      server!.listen((HttpRequest request) {
        if (request.uri.path == '/health') {
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'status': 'ok'}))
            ..close();
        } else {
          request.response
            ..statusCode = 404
            ..close();
        }
      });

      final service = BackendService();
      // Fast retries for testing
      final result = await service.checkHealth(
        port,
        maxRetries: 3,
        delay: const Duration(milliseconds: 50),
      );

      expect(result, isTrue);
      expect(service.isHealthy, isTrue);
    });

    test('isHealthy is false when backend returns error', () async {
      server!.listen((HttpRequest request) {
        if (request.uri.path == '/health') {
          request.response
            ..statusCode = 500
            ..close();
        }
      });

      final service = BackendService();
      final result = await service.checkHealth(
        port,
        maxRetries: 2,
        delay: const Duration(milliseconds: 50),
      );

      expect(result, isFalse);
      expect(service.isHealthy, isFalse);
    });

    test('isHealthy is false when server is not running', () async {
      // Close the server immediately
      await server?.close(force: true);

      final service = BackendService();
      final result = await service.checkHealth(
        port,
        maxRetries: 2,
        delay: const Duration(milliseconds: 50),
      );

      expect(result, isFalse);
      expect(service.isHealthy, isFalse);
    });
  });

  group('BackendService transcribeVideo Tests', () {
    HttpServer? server;
    int port = 0;
    late BackendService service;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server!.port;
      service = BackendService();

      // Need to simulate a healthy state by forcing checkHealth to succeed once
      server!.listen((HttpRequest request) async {
        if (request.uri.path == '/health') {
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'status': 'ok'}))
            ..close();
        } else if (request.uri.path == '/transcribe') {
          // Read request body
          final content = await utf8.decoder.bind(request).join();
          final data = jsonDecode(content);

          if (data['file_path'] == 'valid.mp4' &&
              data['api_key'] == 'valid_key') {
            request.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'segments': [
                    {
                      'start_time': 10.0,
                      'end_time': 20.0,
                      'text': 'Hello flutter',
                    },
                  ],
                }),
              )
              ..close();
          } else {
            request.response
              ..statusCode = 400
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'detail': 'Invalid file'}))
              ..close();
          }
        } else if (request.uri.path == '/analyze-highlights') {
          // Read request body
          final content = await utf8.decoder.bind(request).join();
          final data = jsonDecode(content);

          if (data['requested_count'] == 5) {
            request.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'candidates': [
                    {
                      'rank': 1,
                      'clip_id': 'C01',
                      'suggested_title': 'T',
                      'start_time': 0.0,
                      'end_time': 10.0,
                      'estimated_duration_seconds': 10.0,
                      'opening_words': 'O',
                      'closing_words': 'C',
                      'core_moment': 'M',
                      'why_it_could_work': 'W',
                      'hook_assessment': 'H',
                      'suggested_on_screen_hook': null,
                      'editing_notes': 'E',
                      'context_or_risk_notes': 'R',
                      'overall_score': 9.0,
                      'score_rationale': 'SR',
                      'score_breakdown': {
                        'hook_strength': 9.0,
                        'retention_potential': 9.0,
                        'emotional_impact_or_usefulness': 9.0,
                        'standalone_clarity': 9.0,
                        'shareability_or_discussion_potential': 9.0,
                      },
                    },
                  ],
                  'notice': 'Test',
                }),
              )
              ..close();
          } else {
            request.response
              ..statusCode = 400
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'detail': 'Invalid analysis'}))
              ..close();
          }
        } else {
          request.response
            ..statusCode = 404
            ..close();
        }
      });
    });

    tearDown(() async {
      await server?.close(force: true);
    });

    test('transcribeVideo returns map on success', () async {
      service.portForTesting = port;

      final result = await service.transcribeVideo(
        'valid.mp4',
        apiKey: 'valid_key',
      );

      expect(result, isA<Map<String, dynamic>>());
      expect(result['segments'], isA<List<dynamic>>());
      expect(result['segments'].length, 1);
    });

    test('transcribeVideo throws exception on failure', () async {
      service.portForTesting = port;

      expect(
        () => service.transcribeVideo('invalid.mp4', apiKey: 'valid_key'),
        throwsException,
      );
    });

    test(
      'transcribeVideo throws exception when backend is not available',
      () async {
        // Let it remain unhealthy with no port set
        expect(
          () => service.transcribeVideo('valid.mp4', apiKey: 'valid_key'),
          throwsException,
        );
      },
    );

    test(
      'analyzeHighlights returns AnalyzeHighlightsResponse on success',
      () async {
        service.portForTesting = port;

        final result = await service.analyzeHighlights(
          segments: [
            TranscriptItem(
              startTime: Duration.zero,
              endTime: const Duration(seconds: 10),
              text: 'Hello flutter',
            ),
          ],
          requestedCount: 5,
          apiKey: 'valid_key',
        );

        expect(result, isA<AnalyzeHighlightsResponse>());
        expect(result.candidates.length, 1);
        expect(result.candidates.first.clipId, 'C01');
        expect(result.notice, 'Test');
      },
    );

    test(
      'analyzeHighlights succeeds without apiKey to support environment fallback',
      () async {
        service.portForTesting = port;

        final result = await service.analyzeHighlights(
          segments: [
            TranscriptItem(
              startTime: Duration.zero,
              endTime: const Duration(seconds: 10),
              text: 'Hello flutter',
            ),
          ],
          requestedCount: 5,
        );

        expect(result, isA<AnalyzeHighlightsResponse>());
        expect(result.candidates.length, 1);
        expect(result.candidates.first.clipId, 'C01');
      },
    );

    test('analyzeHighlights throws exception on failure', () async {
      service.portForTesting = port;

      expect(
        () => service.analyzeHighlights(segments: [], requestedCount: 1),
        throwsException,
      );
    });
  });

  group('BackendService Error Handling Tests', () {
    HttpServer? server;
    int port = 0;
    late BackendService service;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server!.port;
      service = BackendService();
      service.portForTesting = port;
    });

    tearDown(() async {
      await server?.close(force: true);
    });

    test(
      'does not expose raw HTTP response bodies on HTML or text error',
      () async {
        const rawHtmlBody =
            '<html><body>502 Bad Gateway: upstream server crash trace</body></html>';
        server!.listen((HttpRequest request) {
          request.response
            ..statusCode = 502
            ..headers.contentType = ContentType.html
            ..write(rawHtmlBody)
            ..close();
        });

        expect(
          () => service.transcribeVideo('file.mp4', apiKey: 'key'),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              allOf([
                contains('HTTP 502'),
                isNot(contains('<html>')),
                isNot(contains('trace')),
              ]),
            ),
          ),
        );

        expect(
          () => service.analyzeHighlights(
            segments: [
              TranscriptItem(
                startTime: Duration.zero,
                endTime: const Duration(seconds: 5),
                text: 'test',
              ),
            ],
            requestedCount: 1,
          ),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              allOf([
                contains('HTTP 502'),
                isNot(contains('<html>')),
                isNot(contains('trace')),
              ]),
            ),
          ),
        );

        expect(
          () => service.exportClips(videoPath: 'file.mp4', clips: []),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              allOf([
                contains('HTTP 502'),
                isNot(contains('<html>')),
                isNot(contains('trace')),
              ]),
            ),
          ),
        );
      },
    );

    test('preserves structured JSON detail messages', () async {
      server!.listen((HttpRequest request) {
        request.response
          ..statusCode = 400
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'detail': 'Invalid timestamps in transcript segments.',
            }),
          )
          ..close();
      });

      expect(
        () => service.analyzeHighlights(
          segments: [],
          requestedCount: 1,
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('Invalid timestamps in transcript segments.'),
          ),
        ),
      );
    });
  });

  group('BackendService python executable resolution and startup Tests', () {
    test(
      'getPythonExecutablePath returns Windows Scripts path when isWindows is true',
      () {
        final service = BackendService();
        final path = service.getPythonExecutablePath(
          baseDirectory: r'C:\mock_app',
          isWindows: true,
        );
        expect(path, r'C:\mock_app\backend\venv\Scripts\python.exe');
      },
    );

    test(
      'getPythonExecutablePath returns POSIX bin path when isWindows is false',
      () {
        final service = BackendService();
        final path = service.getPythonExecutablePath(
          baseDirectory: '/mock_app',
          isWindows: false,
        );
        expect(path, '/mock_app/backend/venv/bin/python');
      },
    );

    test(
      'resolvePythonExecutable throws FileSystemException when executable is missing',
      () {
        final tempDir = Directory.systemTemp.createTempSync(
          'backend_test_missing_',
        );
        try {
          final service = BackendService();
          expect(
            () => service.resolvePythonExecutable(baseDirectory: tempDir.path),
            throwsA(
              isA<FileSystemException>().having(
                (e) => e.message,
                'message',
                contains('Python virtual environment executable not found'),
              ),
            ),
          );
        } finally {
          tempDir.deleteSync(recursive: true);
        }
      },
    );

    test('resolvePythonExecutable returns path when executable exists', () {
      final tempDir = Directory.systemTemp.createTempSync(
        'backend_test_exists_',
      );
      try {
        final service = BackendService();
        final expectedPath = service.getPythonExecutablePath(
          baseDirectory: tempDir.path,
        );
        File(expectedPath).createSync(recursive: true);

        final resolved = service.resolvePythonExecutable(
          baseDirectory: tempDir.path,
        );
        expect(resolved, expectedPath);
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'startBackend sets startupError and isHealthy=false when venv is missing',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'backend_test_start_missing_',
        );
        try {
          final service = BackendService();
          await service.startBackend(baseDirectory: tempDir.path);

          expect(service.isHealthy, isFalse);
          expect(service.startupError, isNotNull);
          expect(
            service.startupError,
            contains('Python virtual environment executable not found'),
          );
        } finally {
          tempDir.deleteSync(recursive: true);
        }
      },
    );

    test(
      'startBackend rethrows FileSystemException when rethrowOnError is true',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'backend_test_rethrow_',
        );
        try {
          final service = BackendService();
          expect(
            () => service.startBackend(
              baseDirectory: tempDir.path,
              rethrowOnError: true,
            ),
            throwsA(isA<FileSystemException>()),
          );
        } finally {
          tempDir.deleteSync(recursive: true);
        }
      },
    );

    test(
      'startBackend launches resolved python executable with --port argument',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'backend_test_mock_process_',
        );
        HttpServer? testServer;
        try {
          final service = BackendService();
          final expectedPython = service.getPythonExecutablePath(
            baseDirectory: tempDir.path,
          );
          File(expectedPython).createSync(recursive: true);
          final mainPyPath = p.join(tempDir.path, 'backend', 'main.py');
          File(mainPyPath).createSync(recursive: true);

          String? capturedExecutable;
          List<String>? capturedArgs;

          Future<Process> mockProcessStarter(
            String exec,
            List<String> args,
          ) async {
            capturedExecutable = exec;
            capturedArgs = args;

            final portIndex = args.indexOf('--port');
            final port = int.parse(args[portIndex + 1]);

            testServer = await HttpServer.bind(
              InternetAddress.loopbackIPv4,
              port,
            );
            testServer!.listen((req) {
              if (req.uri.path == '/health') {
                req.response
                  ..statusCode = 200
                  ..headers.contentType = ContentType.json
                  ..write(jsonEncode({'status': 'ok'}))
                  ..close();
              }
            });

            return _FakeProcess();
          }

          await service.startBackend(
            baseDirectory: tempDir.path,
            processStarter: mockProcessStarter,
          );

          expect(service.isHealthy, isTrue);
          expect(capturedExecutable, expectedPython);
          expect(capturedArgs, contains('--port'));
          expect(capturedArgs, contains(mainPyPath));
        } finally {
          await testServer?.close(force: true);
          tempDir.deleteSync(recursive: true);
        }
      },
    );
  });

  group('BackendService Timeline Render Tests', () {
    HttpServer? server;
    int port = 0;
    late BackendService service;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server!.port;
      service = BackendService();
      service.portForTesting = port;

      server!.listen((HttpRequest request) async {
        if (request.uri.path == '/render-timeline' && request.method == 'POST') {
          final content = await utf8.decoder.bind(request).join();
          final data = jsonDecode(content) as Map<String, dynamic>;
          if (data['output_path'] == 'invalid.mp4') {
            request.response
              ..statusCode = 400
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'detail': 'Invalid output path'}))
              ..close();
          } else {
            request.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'job_id': 'job-render-123',
                'status': 'queued',
                'progress': 0.0,
                'output_path': data['output_path'],
              }))
              ..close();
          }
        } else if (request.uri.path == '/render-timeline/job-render-123' && request.method == 'GET') {
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'job_id': 'job-render-123',
              'status': 'rendering',
              'progress': 0.75,
              'eta_seconds': 5.0,
              'output_path': 'C:/media/out.mp4',
            }))
            ..close();
        } else if (request.uri.path == '/render-timeline/job-render-123/cancel' && request.method == 'POST') {
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'job_id': 'job-render-123',
              'status': 'cancelled',
            }))
            ..close();
        } else {
          request.response
            ..statusCode = 404
            ..close();
        }
      });
    });

    tearDown(() async {
      await server?.close(force: true);
    });

    test('renderTimeline sends request and receives job id', () async {
      final res = await service.renderTimeline(
        projectJson: {'name': 'Test'},
        outputPath: 'C:/media/out.mp4',
        exportSettings: {'resolutionWidth': 1920, 'resolutionHeight': 1080},
      );

      expect(res['job_id'], 'job-render-123');
      expect(res['status'], 'queued');
    });

    test('renderTimeline throws exception on error status', () async {
      expect(
        () => service.renderTimeline(
          projectJson: {},
          outputPath: 'invalid.mp4',
          exportSettings: {},
        ),
        throwsException,
      );
    });

    test('getRenderJobStatus returns current progress and eta', () async {
      final status = await service.getRenderJobStatus('job-render-123');

      expect(status['job_id'], 'job-render-123');
      expect(status['status'], 'rendering');
      expect(status['progress'], 0.75);
      expect(status['eta_seconds'], 5.0);
    });

    test('cancelRenderJob returns cancelled status', () async {
      final res = await service.cancelRenderJob('job-render-123');

      expect(res['job_id'], 'job-render-123');
      expect(res['status'], 'cancelled');
    });

    test('renderTimeline throws when backend is unavailable', () async {
      final unavailService = BackendService();
      expect(
        () => unavailService.renderTimeline(
          projectJson: {},
          outputPath: 'out.mp4',
          exportSettings: {},
        ),
        throwsException,
      );
    });
  });

  group('BackendService Lifecycle and Existing Backend Discovery Tests', () {
    test('Backend initialization happening only once when called concurrently', () async {
      final service = BackendService();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;

      server.listen((req) {
        if (req.uri.path == '/health') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'status': 'ok'}))
            ..close();
        } else if (req.uri.path == '/openapi.json') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'paths': {'/render-timeline': {}}}))
            ..close();
        }
      });

      try {
        final f1 = service.initBackend(defaultExternalPort: port);
        final f2 = service.initBackend(defaultExternalPort: port);
        await Future.wait([f1, f2]);

        expect(service.isHealthy, isTrue);
        expect(service.port, port);
        expect(service.isExternal, isTrue);
      } finally {
        await server.close(force: true);
      }
    });

    test('Existing healthy server on port 8000 is adopted and reused', () async {
      final service = BackendService();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;

      server.listen((req) {
        if (req.uri.path == '/health') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'status': 'ok'}))
            ..close();
        } else if (req.uri.path == '/openapi.json') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'paths': {'/render-timeline': {}}}))
            ..close();
        }
      });

      try {
        await service.initBackend(defaultExternalPort: port);

        expect(service.isHealthy, isTrue);
        expect(service.port, port);
        expect(service.isExternal, isTrue);
        expect(service.isManaged, isFalse);
      } finally {
        await server.close(force: true);
      }
    });

    test('No duplicate process launched when port 8000 is healthy', () async {
      final service = BackendService();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;

      server.listen((req) {
        if (req.uri.path == '/health') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'status': 'ok'}))
            ..close();
        } else if (req.uri.path == '/openapi.json') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'paths': {'/render-timeline': {}}}))
            ..close();
        }
      });

      int processStartCallCount = 0;
      Future<Process> mockStarter(String exec, List<String> args) async {
        processStartCallCount++;
        return _FakeProcess();
      }

      try {
        await service.initBackend(
          defaultExternalPort: port,
          processStarter: mockStarter,
        );

        expect(service.isHealthy, isTrue);
        expect(processStartCallCount, 0);
      } finally {
        await server.close(force: true);
      }
    });

    test('Fallback to dynamic-port startup when port 8000 is unavailable', () async {
      final tempDir = Directory.systemTemp.createTempSync('backend_fallback_test_');
      HttpServer? dynamicServer;
      try {
        final service = BackendService();
        final expectedPython = service.getPythonExecutablePath(baseDirectory: tempDir.path);
        File(expectedPython).createSync(recursive: true);
        final mainPyPath = p.join(tempDir.path, 'backend', 'main.py');
        File(mainPyPath).createSync(recursive: true);

        int processStartCallCount = 0;
        int? capturedPort;

        Future<Process> mockStarter(String exec, List<String> args) async {
          processStartCallCount++;
          final portIdx = args.indexOf('--port');
          capturedPort = int.parse(args[portIdx + 1]);

          dynamicServer = await HttpServer.bind(InternetAddress.loopbackIPv4, capturedPort!);
          dynamicServer!.listen((req) {
            if (req.uri.path == '/health') {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'status': 'ok'}))
                ..close();
            }
          });
          return _FakeProcess();
        }

        final unusedSocket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final unusedPort = unusedSocket.port;
        await unusedSocket.close();

        await service.initBackend(
          defaultExternalPort: unusedPort,
          baseDirectory: tempDir.path,
          processStarter: mockStarter,
        );

        expect(service.isHealthy, isTrue);
        expect(service.isManaged, isTrue);
        expect(service.isExternal, isFalse);
        expect(processStartCallCount, 1);
        expect(service.port, capturedPort);
        expect(service.port, isNot(unusedPort));
      } finally {
        await dynamicServer?.close(force: true);
        tempDir.deleteSync(recursive: true);
      }
    });

    test('Unhealthy backend on default port is rejected', () async {
      final service = BackendService();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;

      server.listen((req) {
        req.response
          ..statusCode = 500
          ..close();
      });

      try {
        final isCompatible = await service.verifyBackendCompatibility(port);
        expect(isCompatible, isFalse);
      } finally {
        await server.close(force: true);
      }
    });

    test('Incompatible backend missing /render-timeline is rejected', () async {
      final service = BackendService();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;

      server.listen((req) {
        if (req.uri.path == '/health') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'status': 'ok'}))
            ..close();
        } else if (req.uri.path == '/openapi.json') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'paths': {'/other-endpoint': {}}}))
            ..close();
        }
      });

      try {
        final isCompatible = await service.verifyBackendCompatibility(port);
        expect(isCompatible, isFalse);
      } finally {
        await server.close(force: true);
      }
    });

    test('External backend is not terminated during application disposal', () async {
      final service = BackendService();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;

      server.listen((req) {
        if (req.uri.path == '/health') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'status': 'ok'}))
            ..close();
        } else if (req.uri.path == '/openapi.json') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'paths': {'/render-timeline': {}}}))
            ..close();
        }
      });

      try {
        await service.initBackend(defaultExternalPort: port);
        expect(service.isExternal, isTrue);

        await service.stopBackend();

        expect(service.isHealthy, isFalse);
        expect(service.port, isNull);

        // Verify external server is still listening and healthy
        final testClient = HttpClient();
        final req = await testClient.getUrl(Uri.parse('http://127.0.0.1:$port/health'));
        final res = await req.close();
        expect(res.statusCode, 200);
        testClient.close();
      } finally {
        await server.close(force: true);
      }
    });

    test('Managed backend is disposed exactly once and idempotent', () async {
      final service = BackendService();
      final trackingProcess = _TrackingProcess();

      service.managedProcessForTesting = trackingProcess;
      expect(service.isManaged, isTrue);

      await service.stopBackend();
      expect(trackingProcess.killCount, 1);
      expect(service.isHealthy, isFalse);

      // Subsequent disposal should be a no-op
      await service.stopBackend();
      expect(trackingProcess.killCount, 1);
    });

    test('Packaged executable-relative python runtime wins over CWD', () {
      final root = Directory.systemTemp.createTempSync('backend_pkg_rel_');
      try {
        final exeDir = p.join(root.path, 'app');
        final exePath = p.join(exeDir, 'clip_editor.exe');
        final packagedPy = p.join(exeDir, 'backend', 'runtime', 'python.exe');
        final packagedMain = p.join(exeDir, 'backend', 'main.py');
        final devCwd = p.join(root.path, 'dev_repo');
        final devPy = p.join(devCwd, 'backend', 'venv', 'Scripts', 'python.exe');
        final devMain = p.join(devCwd, 'backend', 'main.py');

        File(exePath).createSync(recursive: true);
        File(packagedPy).createSync(recursive: true);
        File(packagedMain).createSync(recursive: true);
        File(devPy).createSync(recursive: true);
        File(devMain).createSync(recursive: true);

        final service = BackendService();
        final resolved = service.resolveBackendDeploymentPaths(
          executablePath: exePath,
          currentDirectory: devCwd,
          isWindows: true,
        );

        expect(resolved.isPackaged, isTrue);
        expect(resolved.rootDirectory, exeDir);
        expect(resolved.pythonExecutable, packagedPy);
        expect(resolved.mainScriptPath, packagedMain);
      } finally {
        root.deleteSync(recursive: true);
      }
    });

    test('Packaged backend directory throws when bundled Python runtime is missing', () {
      final root = Directory.systemTemp.createTempSync('backend_pkg_missing_');
      try {
        final exeDir = p.join(root.path, 'app');
        final exePath = p.join(exeDir, 'clip_editor.exe');
        final packagedMain = p.join(exeDir, 'backend', 'main.py');
        File(exePath).createSync(recursive: true);
        File(packagedMain).createSync(recursive: true);

        final service = BackendService();
        expect(
          () => service.resolveBackendDeploymentPaths(
            executablePath: exePath,
            currentDirectory: root.path,
            isWindows: true,
          ),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.message,
              'message',
              contains('Packaged Python runtime executable not found'),
            ),
          ),
        );
      } finally {
        root.deleteSync(recursive: true);
      }
    });

    test('Falls back to ancestor dev workspace when executable has no packaged backend', () {
      final root = Directory.systemTemp.createTempSync('backend_dev_ancestor_');
      try {
        final devMain = p.join(root.path, 'backend', 'main.py');
        final devPy = p.join(root.path, 'backend', 'venv', 'Scripts', 'python.exe');
        final nestedExe = p.join(
          root.path,
          'build',
          'windows',
          'x64',
          'runner',
          'Release',
          'clip_editor.exe',
        );
        final unrelatedCwd = p.join(root.path, 'unrelated_cwd');
        Directory(unrelatedCwd).createSync(recursive: true);
        File(devMain).createSync(recursive: true);
        File(devPy).createSync(recursive: true);
        File(nestedExe).createSync(recursive: true);

        final service = BackendService();
        final resolved = service.resolveBackendDeploymentPaths(
          executablePath: nestedExe,
          currentDirectory: unrelatedCwd,
          isWindows: true,
        );

        expect(resolved.isPackaged, isFalse);
        expect(resolved.rootDirectory, root.path);
        expect(resolved.pythonExecutable, devPy);
        expect(resolved.mainScriptPath, devMain);
      } finally {
        root.deleteSync(recursive: true);
      }
    });

    test('MediaToolResolver prefers bundled sidecar binaries and builds child env', () {
      final root = Directory.systemTemp.createTempSync('media_tool_rel_');
      try {
        final exePath = p.join(root.path, 'clip_editor.exe');
        final bundledFfmpeg = p.join(root.path, 'tools', 'ffmpeg', 'bin', 'ffmpeg.exe');
        final bundledFfprobe = p.join(root.path, 'tools', 'ffmpeg', 'bin', 'ffprobe.exe');
        File(exePath).createSync(recursive: true);
        File(bundledFfmpeg).createSync(recursive: true);
        File(bundledFfprobe).createSync(recursive: true);

        expect(
          MediaToolResolver.resolve(
            'ffmpeg',
            executablePath: exePath,
            environment: const {},
            isWindows: true,
          ),
          bundledFfmpeg,
        );
        expect(
          MediaToolResolver.resolve(
            'ffprobe',
            executablePath: exePath,
            environment: const {},
            isWindows: true,
          ),
          bundledFfprobe,
        );

        final env = MediaToolResolver.buildBackendEnvironment(
          executablePath: exePath,
          baseEnvironment: const {'PATH': r'C:\Windows\System32'},
          isWindows: true,
        );
        expect(env, isNotNull);
        expect(env!['CLIP_EDITOR_FFMPEG_PATH'], bundledFfmpeg);
        expect(env['CLIP_EDITOR_FFPROBE_PATH'], bundledFfprobe);
        expect(
          env['PATH'],
          startsWith('${p.join(root.path, 'tools', 'ffmpeg', 'bin')};'),
        );
      } finally {
        root.deleteSync(recursive: true);
      }
    });

    test('Managed backend termination awaits guardian cleanup and clears state', () async {
      final tempDir = Directory.systemTemp.createTempSync('backend_guardian_');
      HttpServer? testServer;
      try {
        final fakeGuardian = _RecordingGuardian();
        final service = BackendService(
          processGuardianFactory: () => fakeGuardian,
        );
        final expectedPython = service.getPythonExecutablePath(
          baseDirectory: tempDir.path,
        );
        File(expectedPython).createSync(recursive: true);
        File(p.join(tempDir.path, 'backend', 'main.py')).createSync(recursive: true);

        final trackingProc = _TrackingProcess();
        await service.startBackend(
          baseDirectory: tempDir.path,
          processStarter: (exec, args) async {
            final port = int.parse(args[args.indexOf('--port') + 1]);
            testServer = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
            testServer!.listen((req) {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'status': 'ok'}))
                ..close();
            });
            return trackingProc;
          },
        );

        expect(service.isHealthy, isTrue);
        expect(fakeGuardian.attachedPids, [trackingProc.pid]);

        // Concurrent/repeated stopBackend calls remain idempotent
        await Future.wait([
          service.stopBackend(),
          service.stopBackend(),
        ]);

        expect(fakeGuardian.terminateCalls, 1);
        expect(service.isHealthy, isFalse);
        expect(service.port, isNull);
        expect(service.mode, BackendMode.none);
      } finally {
        await testServer?.close(force: true);
        tempDir.deleteSync(recursive: true);
      }
    });

    test('stopBackend interrupts in-flight startup polling and terminates spawned process', () async {
      final tempDir = Directory.systemTemp.createTempSync('backend_abort_start_');
      try {
        final fakeGuardian = _RecordingGuardian();
        final service = BackendService(
          processGuardianFactory: () => fakeGuardian,
        );
        final expectedPython = service.getPythonExecutablePath(
          baseDirectory: tempDir.path,
        );
        File(expectedPython).createSync(recursive: true);
        File(p.join(tempDir.path, 'backend', 'main.py')).createSync(recursive: true);

        final trackingProc = _TrackingProcess();
        final processSpawned = Completer<void>();

        final initFuture = service.initBackend(
          checkExisting: false,
          baseDirectory: tempDir.path,
          processStarter: (exec, args) async {
            if (!processSpawned.isCompleted) {
              processSpawned.complete();
            }
            return trackingProc;
          },
        );

        await processSpawned.future;
        await service.stopBackend();
        await initFuture;

        expect(fakeGuardian.terminateCalls, greaterThanOrEqualTo(1));
        expect(service.isHealthy, isFalse);
        expect(service.mode, BackendMode.none);
        expect(service.backendProcessPid, isNull);
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('stopBackend handles already-exited process and guardian errors cleanly', () async {
      final tempDir = Directory.systemTemp.createTempSync('backend_err_stop_');
      HttpServer? testServer;
      try {
        final throwingGuardian = _RecordingGuardian(throwOnTerminate: true);
        final service = BackendService(
          processGuardianFactory: () => throwingGuardian,
        );
        final expectedPython = service.getPythonExecutablePath(
          baseDirectory: tempDir.path,
        );
        File(expectedPython).createSync(recursive: true);
        File(p.join(tempDir.path, 'backend', 'main.py')).createSync(recursive: true);

        final exitedProc = _TrackingProcess(alreadyExited: true);
        await service.startBackend(
          baseDirectory: tempDir.path,
          processStarter: (exec, args) async {
            final port = int.parse(args[args.indexOf('--port') + 1]);
            testServer = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
            testServer!.listen((req) {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'status': 'ok'}))
                ..close();
            });
            return exitedProc;
          },
        );

        await service.stopBackend();
        expect(throwingGuardian.terminateCalls, 1);
        expect(service.isHealthy, isFalse);
        expect(service.backendProcessPid, isNull);
      } finally {
        await testServer?.close(force: true);
        tempDir.deleteSync(recursive: true);
      }
    });

    test('startBackend cleans up partially started process when health checks fail', () async {
      final tempDir = Directory.systemTemp.createTempSync('backend_health_fail_');
      try {
        final fakeGuardian = _RecordingGuardian();
        final service = BackendService(
          processGuardianFactory: () => fakeGuardian,
        );
        final expectedPython = service.getPythonExecutablePath(
          baseDirectory: tempDir.path,
        );
        File(expectedPython).createSync(recursive: true);
        File(p.join(tempDir.path, 'backend', 'main.py')).createSync(recursive: true);

        final trackingProc = _TrackingProcess();
        await service.startBackend(
          baseDirectory: tempDir.path,
          processStarter: (exec, args) async => trackingProc,
        );

        expect(service.isHealthy, isFalse);
        expect(service.mode, BackendMode.none);
        expect(service.backendProcessPid, isNull);
        expect(fakeGuardian.terminateCalls, 1);
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('SEC-04: Managed startup passes session token via stdin, attaches header, and rotates on restart', () async {
      final tempDir = Directory.systemTemp.createTempSync('backend_auth_stdin_');
      HttpServer? testServer;
      try {
        final service = BackendService(
          deliverAuthTokenViaStdinWhenInjected: true,
        );
        final expectedPython = service.getPythonExecutablePath(
          baseDirectory: tempDir.path,
        );
        File(expectedPython).createSync(recursive: true);
        File(p.join(tempDir.path, 'backend', 'main.py')).createSync(recursive: true);

        final capturedTokens = <String>[];
        final seenRequestTokens = <String?>[];
        List<String>? capturedArgs;

        Future<Process> startFakeAuthenticatedServer(String exec, List<String> args) async {
          capturedArgs = args;
          final port = int.parse(args[args.indexOf('--port') + 1]);
          final proc = _StdinRecordingProcess(onLine: (line) {
            capturedTokens.add(line);
          });

          await testServer?.close(force: true);
          testServer = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
          testServer!.listen((req) {
            seenRequestTokens.add(req.headers.value(BackendService.authTokenHeader));
            if (req.uri.path == '/health') {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'status': 'ok', 'auth_required': true}))
                ..close();
            } else if (req.uri.path == '/render-timeline/job-1') {
              final expected = capturedTokens.isNotEmpty ? capturedTokens.last : '';
              final got = req.headers.value(BackendService.authTokenHeader);
              if (got != expected) {
                req.response
                  ..statusCode = 401
                  ..close();
              } else {
                req.response
                  ..statusCode = 200
                  ..headers.contentType = ContentType.json
                  ..write(jsonEncode({'job_id': 'job-1', 'status': 'completed'}))
                  ..close();
              }
            }
          });
          return proc;
        }

        // First launch
        await service.startBackend(
          baseDirectory: tempDir.path,
          processStarter: startFakeAuthenticatedServer,
        );
        expect(service.isHealthy, isTrue);
        expect(service.hasSessionToken, isTrue);
        expect(capturedArgs, contains('--auth-token-stdin'));
        expect(capturedTokens.length, 1);
        expect(capturedArgs!.join(' '), isNot(contains(capturedTokens.first)));

        final status = await service.getRenderJobStatus('job-1');
        expect(status['status'], 'completed');
        expect(seenRequestTokens.last, capturedTokens.first);

        // Shutdown clears session token
        await service.stopBackend();
        expect(service.hasSessionToken, isFalse);

        // Restart generates a fresh distinct token
        await service.startBackend(
          baseDirectory: tempDir.path,
          processStarter: startFakeAuthenticatedServer,
        );
        expect(capturedTokens.length, 2);
        expect(capturedTokens[1], isNot(equals(capturedTokens[0])));

        await service.stopBackend();
      } finally {
        await testServer?.close(force: true);
        tempDir.deleteSync(recursive: true);
      }
    });

    test('SEC-04: External backend reporting auth_required=true is not adopted', () async {
      final service = BackendService();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;

      server.listen((req) {
        if (req.uri.path == '/health') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'status': 'ok', 'auth_required': true}))
            ..close();
        }
      });

      try {
        final compatible = await service.verifyBackendCompatibility(port);
        expect(compatible, isFalse);
      } finally {
        await server.close(force: true);
      }
    });

    test('SEC-09: HTTP API calls enforce timeouts and throw descriptive errors', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final openSockets = <HttpResponse>[];
      server.listen((req) {
        // Intentionally never respond to trigger client timeout
        openSockets.add(req.response);
      });

      const shortTimeout = Duration(milliseconds: 50);
      final service = BackendService(
        transcribeTimeout: shortTimeout,
        analyzeHighlightsTimeout: shortTimeout,
        exportClipsTimeout: shortTimeout,
        renderTimelineTimeout: shortTimeout,
        renderStatusTimeout: shortTimeout,
        cancelRenderTimeout: shortTimeout,
      );
      service.portForTesting = server.port;

      try {
        await expectLater(
          service.transcribeVideo('a.mp4', apiKey: 'k'),
          throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('timed out'))),
        );
        await expectLater(
          service.analyzeHighlights(segments: [], requestedCount: 1),
          throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('timed out'))),
        );
        await expectLater(
          service.exportClips(videoPath: 'a.mp4', clips: []),
          throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('timed out'))),
        );
        await expectLater(
          service.renderTimeline(projectJson: {}, outputPath: 'out.mp4'),
          throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('timed out'))),
        );
        await expectLater(
          service.getRenderJobStatus('job-1'),
          throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('timed out'))),
        );
        await expectLater(
          service.cancelRenderJob('job-1'),
          throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('timed out'))),
        );
      } finally {
        for (final r in openSockets) {
          await r.close();
        }
        await server.close(force: true);
      }
    });
  });
}

class _StdinRecordingProcess implements Process {
  final void Function(String line) onLine;
  late final IOSink _stdinSink;

  _StdinRecordingProcess({required this.onLine}) {
    final controller = StreamController<List<int>>();
    controller.stream.transform(utf8.decoder).listen((chunk) {
      for (final line in chunk.split('\n')) {
        final trimmed = line.trim();
        if (trimmed.isNotEmpty) {
          onLine(trimmed);
        }
      }
    });
    _stdinSink = IOSink(controller.sink);
  }

  @override
  final int pid = 54321;

  @override
  Future<int> get exitCode => Future.value(0);

  @override
  final Stream<List<int>> stdout = const Stream.empty();

  @override
  final Stream<List<int>> stderr = const Stream.empty();

  @override
  IOSink get stdin => _stdinSink;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

class _RecordingGuardian implements ProcessTreeGuardian {
  final bool throwOnTerminate;
  final List<int> attachedPids = [];
  int terminateCalls = 0;

  _RecordingGuardian({this.throwOnTerminate = false});

  @override
  bool attachProcess(Process process) {
    attachedPids.add(process.pid);
    return true;
  }

  @override
  Future<ProcessTerminationResult> terminateAndWait(
    Process process, {
    Duration exitTimeout = const Duration(seconds: 3),
  }) async {
    terminateCalls++;
    if (throwOnTerminate) {
      throw StateError('Simulated termination failure');
    }
    process.kill();
    final code = await process.exitCode.timeout(
      exitTimeout,
      onTimeout: () => -1,
    );
    return ProcessTerminationResult(
      terminatedViaJobObject: true,
      terminatedViaDirectKill: true,
      exitCode: code,
    );
  }
}

class _TrackingProcess implements Process {
  int killCount = 0;
  final bool alreadyExited;
  final Completer<int> _exitCompleter = Completer<int>();

  _TrackingProcess({this.alreadyExited = false}) {
    if (alreadyExited) {
      _exitCompleter.complete(0);
    }
  }

  @override
  final int pid = 99999;

  @override
  Future<int> get exitCode =>
      alreadyExited ? _exitCompleter.future : Future.value(0);

  @override
  final Stream<List<int>> stdout = const Stream.empty();

  @override
  final Stream<List<int>> stderr = const Stream.empty();

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killCount++;
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(0);
    }
    return true;
  }
}

class _FakeProcess implements Process {
  @override
  final int pid = 12345;

  @override
  final Future<int> exitCode = Future.value(0);

  @override
  final Stream<List<int>> stdout = const Stream.empty();

  @override
  final Stream<List<int>> stderr = const Stream.empty();

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}
