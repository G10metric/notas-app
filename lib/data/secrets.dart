import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Segredos guardados no Keychain (macOS) ou Android Keystore
/// (EncryptedSharedPreferences, com chave mestra no Keystore).
class Secrets {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    mOptions: MacOsOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  static String randomB64(int bytes) {
    final r = Random.secure();
    return base64Url.encode(List.generate(bytes, (_) => r.nextInt(256))).replaceAll('=', '');
  }

  static Future<String> getOrCreate(String key, String Function() create) async {
    final v = await _storage.read(key: key);
    if (v != null) return v;
    final nv = create();
    await _storage.write(key: key, value: nv);
    return nv;
  }

  static Future<String?> read(String key) => _storage.read(key: key);
  static Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  static Future<String> dbPassword() => getOrCreate('db_key', () => randomB64(32));
  static Future<String> mediaKey() => getOrCreate('media_key', () => randomB64(32));
  static Future<String> nodeId() => getOrCreate('node_id', () => randomB64(6));
}
