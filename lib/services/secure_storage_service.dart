import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract class SecureStorageService {
  Future<String?> readApiKey();
  Future<void> writeApiKey(String key);
  Future<void> deleteApiKey();
}

class DefaultSecureStorageService implements SecureStorageService {
  final _storage = const FlutterSecureStorage();
  static const _apiKeyKey = 'groq_api_key';

  @override
  Future<String?> readApiKey() async {
    try {
      return await _storage.read(key: _apiKeyKey);
    } catch (e) {
      debugPrint('Secure storage read error: $e');
      return null;
    }
  }

  @override
  Future<void> writeApiKey(String key) async {
    try {
      await _storage.write(key: _apiKeyKey, value: key);
    } catch (e) {
      debugPrint('Secure storage write error: $e');
    }
  }

  @override
  Future<void> deleteApiKey() async {
    try {
      await _storage.delete(key: _apiKeyKey);
    } catch (e) {
      debugPrint('Secure storage delete error: $e');
    }
  }
}
