import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// Segredos guardados no Keychain (macOS) ou Android Keystore
/// (EncryptedSharedPreferences, com chave mestra no Keystore).
///
/// Quando o armazenamento seguro do sistema não está disponível (por exemplo
/// um build de desktop sem assinatura, em que o Keychain recusa o acesso),
/// os valores passam a ser guardados num arquivo local na pasta de suporte do
/// app. Isso evita que o app trave na inicialização; um build assinado
/// continua usando o Keychain/Keystore normalmente.
class Secrets {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    mOptions: MacOsOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  static bool _useFallback = false;
  static Map<String, String>? _fallbackCache;

  static String randomB64(int bytes) {
    final r = Random.secure();
    return base64Url.encode(List.generate(bytes, (_) => r.nextInt(256))).replaceAll('=', '');
  }

  static Future<File> _fallbackFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/secrets_fallback.json');
  }

  static Future<Map<String, String>> _loadFallback() async {
    if (_fallbackCache != null) return _fallbackCache!;
    try {
      final f = await _fallbackFile();
      if (await f.exists()) {
        final decoded = jsonDecode(await f.readAsString());
        _fallbackCache = (decoded as Map).map((k, v) => MapEntry('$k', '$v'));
        return _fallbackCache!;
      }
    } catch (_) {}
    return _fallbackCache = {};
  }

  static Future<void> _saveFallback() async {
    final f = await _fallbackFile();
    await f.writeAsString(jsonEncode(_fallbackCache ?? {}));
  }

  static Future<String?> read(String key) async {
    if (!_useFallback) {
      try {
        final v = await _storage.read(key: key);
        if (v != null) return v;
      } catch (_) {
        _useFallback = true;
      }
    }
    // Keychain indisponível, ou devolveu null (acontece em builds sem
    // assinatura): recorre ao arquivo local.
    return (await _loadFallback())[key];
  }

  static Future<void> write(String key, String value) async {
    if (!_useFallback) {
      try {
        await _storage.write(key: key, value: value);
        // Confirma que o valor realmente persistiu. Em builds sem assinatura a
        // gravação pode falhar silenciosamente (a releitura volta null).
        if (await _storage.read(key: key) == value) return;
        _useFallback = true;
      } catch (_) {
        _useFallback = true;
      }
    }
    final m = await _loadFallback();
    m[key] = value;
    await _saveFallback();
  }

  static Future<String> getOrCreate(String key, String Function() create) async {
    final v = await read(key);
    if (v != null) return v;
    final nv = create();
    await write(key, nv);
    return nv;
  }

  static Future<String> dbPassword() => getOrCreate('db_key', () => randomB64(32));
  static Future<String> mediaKey() => getOrCreate('media_key', () => randomB64(32));
  static Future<String> nodeId() => getOrCreate('node_id', () => randomB64(6));
}
