import 'secure_storage_service.dart';

class MockSecureStorageService implements SecureStorageService {
  static String? _staticApiKey;
  static String? _staticGeminiApiKey;

  MockSecureStorageService({String? initialKey, String? initialGeminiKey}) {
    if (initialKey != null) {
      _staticApiKey = initialKey;
    }
    if (initialGeminiKey != null) {
      _staticGeminiApiKey = initialGeminiKey;
    }
  }

  static void clear() {
    _staticApiKey = null;
    _staticGeminiApiKey = null;
  }

  @override
  Future<String?> readApiKey() async {
    return _staticApiKey;
  }

  @override
  Future<void> writeApiKey(String key) async {
    _staticApiKey = key;
  }

  @override
  Future<void> deleteApiKey() async {
    _staticApiKey = null;
  }

  @override
  Future<String?> readGeminiApiKey() async {
    return _staticGeminiApiKey;
  }

  @override
  Future<void> writeGeminiApiKey(String key) async {
    _staticGeminiApiKey = key;
  }

  @override
  Future<void> deleteGeminiApiKey() async {
    _staticGeminiApiKey = null;
  }
}
