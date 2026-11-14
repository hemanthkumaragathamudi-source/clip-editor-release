import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract class SecureStorageService {
  Future<String?> readApiKey();
  Future<void> writeApiKey(String key);
  Future<void> deleteApiKey();

  Future<String?> readGeminiApiKey();
  Future<void> writeGeminiApiKey(String key);
  Future<void> deleteGeminiApiKey();
}

class DefaultSecureStorageService implements SecureStorageService {
  final _storage = const FlutterSecureStorage(
    wOptions: WindowsOptions(useBackwardCompatibility: false),
  );
  static const _apiKeyKey = 'groq_api_key';
  static const _geminiApiKeyKey = 'gemini_api_key';

  Future<String?> _readKey(String storageKey, String label) async {
    try {
      final value = await _storage.read(key: storageKey);
      return value;
    } catch (e) {
      if (kDebugMode) debugPrint('Secure storage read($label) error: $e');
      return null;
    }
  }

  Future<void> _writeKey(String storageKey, String label, String key) async {
    try {
      await _storage.write(key: storageKey, value: key);
    } catch (e) {
      if (kDebugMode) debugPrint('Secure storage write($label) error: $e');
    }
  }

  Future<void> _deleteKey(String storageKey, String label) async {
    try {
      await _storage.delete(key: storageKey);
    } catch (e) {
      if (kDebugMode) debugPrint('Secure storage delete($label) error: $e');
    }
  }

  @override
  Future<String?> readApiKey() => _readKey(_apiKeyKey, 'groq');

  @override
  Future<void> writeApiKey(String key) => _writeKey(_apiKeyKey, 'groq', key);

  @override
  Future<void> deleteApiKey() => _deleteKey(_apiKeyKey, 'groq');

  @override
  Future<String?> readGeminiApiKey() => _readKey(_geminiApiKeyKey, 'gemini');

  @override
  Future<void> writeGeminiApiKey(String key) =>
      _writeKey(_geminiApiKeyKey, 'gemini', key);

  @override
  Future<void> deleteGeminiApiKey() => _deleteKey(_geminiApiKeyKey, 'gemini');
}
