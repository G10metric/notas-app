import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

class MediaMeta {
  final String mime;
  final int size;
  MediaMeta(this.mime, this.size);
}

/// Armazena mídias criptografadas em blocos AES-256-GCM independentes
/// (permite leitura aleatória para o player de vídeo sem decifrar o arquivo
/// todo e sem nunca gravar o conteúdo aberto em disco).
///
/// Formato: (cabeçalho 512 B cifrado][bloco 64 KiB cifrado]...
/// Cada bloco cifrado = nonce(12) + texto cifrado + MAC(16).
/// AAD = "id:índice" impede troca/reordenação de blocos.
class MediaStore {
  static const headerPlain = 512;
  static const chunkPlain = 64 * 1024;
  static const overhead = 28;

  final Directory dir;
  final SecretKey _key;
  final _aes = AesGcm.with256bits();

  MediaStore(this.dir, List<int> keyBytes) : _key = SecretKey(keyBytes);

  File _file(String id) => File('${dir.path}/$id.enc');

  bool has(String id) => _file(id).existsSync();

  List<String> ids() {
    if (!dir.existsSync()) return [];
    return dir
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where((n) => n.endsWith('.enc'))
        .map((n) => n.substring(0, n.length - 4))
        .toList();
  }

  static String newMediaId() {
    final r = Random.secure();
    return 'm${List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join()}';
  }

  Future<List<int>> _seal(String id, int index, List<int> plain) async {
    final box = await _aes.encrypt(plain,
        secretKey: _key, nonce: _aes.newNonce(), aad: utf8.encode('$id:$index'));
    return [...box.nonce, ...box.cipherText, ...box.mac.bytes];
  }

  Future<List<int>> _open(String id, int index, List<int> sealed) async {
    final box = SecretBox(sealed.sublist(12, sealed.length - 16),
        nonce: sealed.sublist(0, 12), mac: Mac(sealed.sublist(sealed.length - 16)));
    return _aes.decrypt(box, secretKey: _key, aad: utf8.encode('$id:$index'));
  }

  /// Gravação incremental (usada na importação e na sincronização).
  Future<MediaWriter> writer(String id, String mime, int size) async {
    await dir.create(recursive: true);
    final tmp = File('${dir.path}/$id.part');
    final sink = tmp.openWrite();
    final header = utf8.encode(jsonEncode({'mime': mime, 'size': size}));
    final padded = Uint8List(headerPlain)..setAll(0, header);
    sink.add(await _seal(id, 0, padded));
    return MediaWriter._(this, id, sink, tmp);
  }

  Future<String> importFile(File source, String mime) async {
    final id = newMediaId();
    final size = await source.length();
    final w = await writer(id, mime, size);
    await for (final chunk in source.openRead()) {
      await w.add(chunk);
    }
    await w.close();
    return id;
  }

  Future<String> importBytes(List<int> data, String mime, {String? id}) async {
    final mid = id ?? newMediaId();
    final w = await writer(mid, mime, data.length);
    await w.add(data);
    await w.close();
    return mid;
  }

  Future<MediaMeta> meta(String id) async {
    final raf = await _file(id).open();
    try {
      final sealed = await raf.read(headerPlain + overhead);
      final plain = await _open(id, 0, sealed);
      final end = plain.indexOf(0);
      final j = jsonDecode(utf8.decode(end < 0 ? plain : plain.sublist(0, end)))
          as Map<String, Object?>;
      return MediaMeta(j['mime'] as String, j['size'] as int);
    } finally {
      await raf.close();
    }
  }

  /// Lê o intervalo [start, end) do conteúdo aberto (somente em memória).
  Future<Uint8List> readRange(String id, int start, int end) async {
    final out = BytesBuilder(copy: false);
    final raf = await _file(id).open();
    try {
      final first = start ~/ chunkPlain;
      final last = (end - 1) ~/ chunkPlain;
      final total = (await raf.length()) - headerPlain - overhead;
      for (var c = first; c <= last; c++) {
        final offset = headerPlain + overhead + c * (chunkPlain + overhead);
        final len = min(chunkPlain + overhead, total - c * (chunkPlain + overhead));
        if (len <= overhead) break;
        await raf.setPosition(offset);
        final plain = await _open(id, c + 1, await raf.read(len));
        final cs = c * chunkPlain;
        final from = max(0, start - cs);
        final to = min(plain.length, end - cs);
        if (to > from) out.add(plain.sublist(from, to));
      }
    } finally {
      await raf.close();
    }
    return out.takeBytes();
  }

  Future<Uint8List> readAll(String id) async {
    final m = await meta(id);
    return readRange(id, 0, m.size);
  }

  Future<void> delete(String id) async {
    if (has(id)) await _file(id).delete();
  }
}

class MediaWriter {
  final MediaStore _store;
  final String id;
  final IOSink _sink;
  final File _tmp;
  final _buf = BytesBuilder();
  int _index = 1;

  MediaWriter._(this._store, this.id, this._sink, this._tmp);

  Future<void> add(List<int> data) async {
    _buf.add(data);
    while (_buf.length >= MediaStore.chunkPlain) {
      final all = _buf.takeBytes();
      _sink.add(await _store._seal(id, _index++, all.sublist(0, MediaStore.chunkPlain)));
      _buf.add(all.sublist(MediaStore.chunkPlain));
    }
  }

  Future<void> close() async {
    if (_buf.length > 0) {
      _sink.add(await _store._seal(id, _index++, _buf.takeBytes()));
    }
    await _sink.close();
    await _tmp.rename(_store._file(id).path);
  }

  Future<void> abort() async {
    await _sink.close();
    if (await _tmp.exists()) await _tmp.delete();
  }
}
