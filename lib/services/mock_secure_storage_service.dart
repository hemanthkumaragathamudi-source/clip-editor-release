import 'secure_storage_service.dart';

class MockSecureStorageService implements SecureStorageService {
  String? _apiKey;

  MockSecureStorageService({String? initialKey}) : _apiKey = initialKey;

  @override
  Future<String?> readApiKey() async {
    return _apiKey;
  }

  @override
  Future<void> writeApiKey(String key) async {
    _apiKey = key;
  }

  @override
  Future<void> deleteApiKey() async {
    _apiKey = null;
  }
}
