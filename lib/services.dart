import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'data/repository.dart';
import 'data/secrets.dart';
import 'data/sqlcipher_store.dart';
import 'media/media_server.dart';
import 'media/media_store.dart';
import 'sync/identity.dart';
import 'sync/sync_service.dart';
import 'ui/theme.dart';

/// Serviços compartilhados do app.
class AppServices {
  final NotesRepository repo;
  final MediaStore media;
  final MediaServer mediaServer;
  final ThemeController theme;
  final SyncService? sync;
  final Map<String, Uint8List> _mediaCache = {};

  AppServices(this.repo, this.media, this.mediaServer, this.theme, this.sync);

  static late AppServices instance;

  static Future<AppServices> init({bool withSync = true}) async {
    final store = await SqlCipherOpStore.open(await Secrets.dbPassword());
    final repo = await NotesRepository.open(store, await Secrets.nodeId());
    final dir = await getApplicationSupportDirectory();
    final key = base64Url.decode(base64Url.normalize(await Secrets.mediaKey()));
    final media = MediaStore(Directory('${dir.path}/media'), key);
    final server = MediaServer(media);
    await server.start();
    final theme = ThemeController();
    await theme.load();
    SyncService? sync;
    if (withSync) {
      final identity = await DeviceIdentity.load();
      final paired = PairedDevices();
      await paired.load();
      sync = SyncService(repo, media, identity, paired);
    }
    final services = instance = AppServices(repo, media, server, theme, sync);
    // Sobe a sincronização (mDNS/Bonjour) em segundo plano para não atrasar a
    // exibição da interface: o registro/descoberta pode levar vários segundos,
    // e no macOS aguarda a permissão de rede local.
    if (sync != null) {
      unawaited(sync.start().catchError((Object _) {}));
    }
    return services;
  }

  /// Bytes decifrados mantidos apenas em memória.
  Future<Uint8List?> mediaBytes(String id) async {
    final c = _mediaCache[id];
    if (c != null) return c;
    if (!media.has(id)) return null;
    final b = await media.readAll(id);
    if (_mediaCache.length > 40) _mediaCache.remove(_mediaCache.keys.first);
    return _mediaCache[id] = b;
  }
}
