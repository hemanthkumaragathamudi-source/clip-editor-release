import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/services/backend_service.dart';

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
  });
}
