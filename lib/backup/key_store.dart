import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where small secrets live on this phone.
abstract class SecureKeyStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// iOS Keychain / Android Keystore, through flutter_secure_storage.
///
/// On iOS the item is available after the first unlock and is not copied to
/// other devices or to iCloud backups ("this device only").
class PlatformKeyStore implements SecureKeyStore {
  const PlatformKeyStore();

  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}
