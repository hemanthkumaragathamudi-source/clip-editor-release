import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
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

    test('analyzeHighlights throws exception on failure', () async {
      service.portForTesting = port;

      expect(
        () => service.analyzeHighlights(segments: [], requestedCount: 1),
        throwsException,
      );
    });
  });
}
