import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract class SecureStorageService {
  Future<String?> readApiKey();
  Future<void> writeApiKey(String key);
  Future<void> deleteApiKey();
}

class DefaultSecureStorageService implements SecureStorageService {
  final _storage = const FlutterSecureStorage(
    wOptions: WindowsOptions(
      useBackwardCompatibility: false,
    ),
  );
  static const _apiKeyKey = 'groq_api_key';

  @override
  Future<String?> readApiKey() async {
    try {
      final value = await _storage.read(key: _apiKeyKey);
      if (kDebugMode) {
        debugPrint('Secure storage read success: ${value != null ? 'Found key' : 'Key not found'}');
      }
      return value;
    } catch (e) {
      debugPrint('Secure storage read error: $e');
      return null;
    }
  }

  @override
  Future<void> writeApiKey(String key) async {
    try {
      await _storage.write(key: _apiKeyKey, value: key);
      if (kDebugMode) {
        debugPrint('Secure storage write success');
      }
    } catch (e) {
      debugPrint('Secure storage write error: $e');
    }
  }

  @override
  Future<void> deleteApiKey() async {
    try {
      await _storage.delete(key: _apiKeyKey);
      if (kDebugMode) {
        debugPrint('Secure storage delete success');
      }
    } catch (e) {
      debugPrint('Secure storage delete error: $e');
    }
  }
}
