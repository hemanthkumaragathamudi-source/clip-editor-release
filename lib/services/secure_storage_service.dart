import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract class SecureStorageService {
  Future<String?> readApiKey();
  Future<void> writeApiKey(String key);
  Future<void> deleteApiKey();
}

class DefaultSecureStorageService implements SecureStorageService {
  final _storage = const FlutterSecureStorage(
    wOptions: WindowsOptions(useBackwardCompatibility: false),
  );
  static const _apiKeyKey = 'groq_api_key';

  @override
  Future<String?> readApiKey() async {
    debugPrint('[Diagnostic] readApiKey entered');
    try {
      final value = await _storage.read(key: _apiKeyKey);
      debugPrint(
        'Secure storage read success: ${value != null ? 'Found key' : 'Key not found'}',
      );
      debugPrint('[Diagnostic] readApiKey exited');
      return value;
    } catch (e) {
      debugPrint('Secure storage read error: $e');
      debugPrint('[Diagnostic] readApiKey exited with error');
      return null;
    }
  }

  @override
  Future<void> writeApiKey(String key) async {
    debugPrint('[Diagnostic] writeApiKey entered');
    try {
      await _storage.write(key: _apiKeyKey, value: key);
      debugPrint('Secure storage write success');
      debugPrint('[Diagnostic] writeApiKey exited');
    } catch (e) {
      debugPrint('Secure storage write error: $e');
      debugPrint('[Diagnostic] writeApiKey exited with error');
    }
  }

  @override
  Future<void> deleteApiKey() async {
    debugPrint('[Diagnostic] deleteApiKey entered');
    try {
      await _storage.delete(key: _apiKeyKey);
      debugPrint('Secure storage delete success');
      debugPrint('[Diagnostic] deleteApiKey exited');
    } catch (e) {
      debugPrint('Secure storage delete error: $e');
      debugPrint('[Diagnostic] deleteApiKey exited with error');
    }
  }
}
