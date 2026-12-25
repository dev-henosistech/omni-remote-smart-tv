import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/constants/app_constants.dart';
import '../../core/utils/x509_cert_generator.dart';

/// Manages encrypted TV authentication tokens, cookies, PSKs, and the client
/// X.509 certificate + private key used for Android TV Remote Protocol v2
/// directly in Android Keystore / iOS Keychain.
class SecureTokenStorage {
  SecureTokenStorage({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(encryptedSharedPreferences: true),
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock_this_device,
            ),
          );

  final FlutterSecureStorage _storage;

  String _tokenKey(String deviceId) =>
      '${AppConstants.secureKeyPrefixToken}$deviceId';

  Future<String?> getAuthToken(String deviceId) =>
      _storage.read(key: _tokenKey(deviceId));

  Future<void> saveAuthToken(String deviceId, String token) =>
      _storage.write(key: _tokenKey(deviceId), value: token);

  Future<void> deleteAuthToken(String deviceId) =>
      _storage.delete(key: _tokenKey(deviceId));

  /// Returns the persisted client X.509 certificate bundle for Android TV v2,
  /// generating and securely persisting a fresh RSA-2048 pair on first use.
  Future<ClientCertificateBundle> getOrCreateAndroidTvCertificate() async {
    final existingCert = await _storage.read(
      key: AppConstants.secureKeyAndroidClientCert,
    );
    final existingKey = await _storage.read(
      key: AppConstants.secureKeyAndroidClientKey,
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
    await _storage.write(
      key: AppConstants.secureKeyAndroidClientCert,
      value: bundle.certificatePem,
    );
    await _storage.write(
      key: AppConstants.secureKeyAndroidClientKey,
      value: bundle.privateKeyPem,
    );
    return bundle;
  }
}
