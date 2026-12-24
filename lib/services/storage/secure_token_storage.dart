import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/constants/app_constants.dart';
import '../../core/utils/x509_cert_generator.dart';

/// Abstraction over encrypted key-value storage (Android Keystore / iOS Keychain).
abstract class SecureKeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Production secure storage backed by flutter_secure_storage.
class FlutterSecureKeyValueStore implements SecureKeyValueStore {
  FlutterSecureKeyValueStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(encryptedSharedPreferences: true),
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock_this_device,
            ),
          );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// In-memory store for deterministic unit and integration testing.
class InMemorySecureKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }
}

/// Manages encrypted TV authentication tokens, cookies, PSKs, and the client
/// X.509 certificate + private key used for Android TV Remote Protocol v2.
class SecureTokenStorage {
  SecureTokenStorage({SecureKeyValueStore? store})
    : _store = store ?? FlutterSecureKeyValueStore();

  final SecureKeyValueStore _store;

  String _tokenKey(String deviceId) =>
      '${AppConstants.secureKeyPrefixToken}$deviceId';

  Future<String?> getAuthToken(String deviceId) =>
      _store.read(_tokenKey(deviceId));

  Future<void> saveAuthToken(String deviceId, String token) =>
      _store.write(_tokenKey(deviceId), token);

  Future<void> deleteAuthToken(String deviceId) =>
      _store.delete(_tokenKey(deviceId));

  /// Returns the persisted client X.509 certificate bundle for Android TV v2,
  /// generating and securely persisting a fresh RSA-2048 pair on first use.
  Future<ClientCertificateBundle> getOrCreateAndroidTvCertificate() async {
    final existingCert = await _store.read(
      AppConstants.secureKeyAndroidClientCert,
    );
    final existingKey = await _store.read(
      AppConstants.secureKeyAndroidClientKey,
    );
    if (existingCert != null &&
        existingCert.isNotEmpty &&
        existingKey != null &&
        existingKey.isNotEmpty) {
      return ClientCertificateBundle(
        certificatePem: existingCert,
        privateKeyPem: existingKey,
      );
    }

    final bundle = X509CertGenerator.generateSelfSigned(
      commonName: AppConstants.clientDisplayName,
    );
    await _store.write(
      AppConstants.secureKeyAndroidClientCert,
      bundle.certificatePem,
    );
    await _store.write(
      AppConstants.secureKeyAndroidClientKey,
      bundle.privateKeyPem,
    );
    return bundle;
  }
}
