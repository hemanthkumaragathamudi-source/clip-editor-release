import 'secure_storage_service.dart';

class MockSecureStorageService implements SecureStorageService {
  static String? _staticApiKey;

  MockSecureStorageService({String? initialKey}) {
    if (initialKey != null) {
      _staticApiKey = initialKey;
    }
  }

  static void clear() {
    _staticApiKey = null;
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
}
