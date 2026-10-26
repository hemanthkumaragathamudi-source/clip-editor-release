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
}
