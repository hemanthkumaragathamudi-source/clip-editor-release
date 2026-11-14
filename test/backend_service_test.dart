import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:clip_editor/services/backend_service.dart';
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
