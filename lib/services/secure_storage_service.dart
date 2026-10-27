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
    return await _storage.read(key: _apiKeyKey);
  }

  @override
  Future<void> writeApiKey(String key) async {
    await _storage.write(key: _apiKeyKey, value: key);
  }

  @override
  Future<void> deleteApiKey() async {
    await _storage.delete(key: _apiKeyKey);
  }
}
