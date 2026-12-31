import 'dart:convert';

import '../core/op.dart';
import '../data/repository.dart';
import '../media/media_store.dart';
import 'secure_channel.dart';

class SessionResult {
  final int opsReceived;
  final int opsSent;
  final int mediaReceived;
  final int mediaSent;
  SessionResult(this.opsReceived, this.opsSent, this.mediaReceived, this.mediaSent);
}

/// Sessão de sincronização simétrica sobre um canal seguro:
/// troca vetores de versão e listas de mídias, envia só o que falta.
Future<SessionResult> runSyncSession(
    SecureChannel ch, NotesRepository repo, MediaStore media) async {
  const batchSize = 400;
  const mediaChunk = 192 * 1024;

  await ch.send({
    't': 'hello',
    'vv': repo.replica.versionVector,
    'media': media.ids(),
  });
  final hello = await ch.recv();
  if (hello['t'] != 'hello') throw StateError('protocolo inesperado');
  final peerVv = (hello['vv'] as Map).cast<String, int>();
  final peerMedia = (hello['media'] as List).cast<String>().toSet();

  var opsSent = 0;
  var mediaSent = 0;

  Future<void> sendAll() async {
    final missing = repo.replica.missingFor(peerVv);
    for (var i = 0; i < missing.length; i += batchSize) {
      final part = missing.skip(i).take(batchSize).map((o) => o.toJson()).toList();
      await ch.send({'t': 'ops', 'ops': part});
    }
    opsSent = missing.length;
    for (final id in media.ids()) {
      if (peerMedia.contains(id)) continue;
      final meta = await media.meta(id);
      await ch.send({'t': 'mbegin', 'id': id, 'mime': meta.mime, 'size': meta.size});
      for (var p = 0; p < meta.size; p += mediaChunk) {
        final end = p + mediaChunk < meta.size ? p + mediaChunk : meta.size;
        await ch.send({'t': 'mchunk', 'd': base64.encode(await media.readRange(id, p, end))});
      }
      await ch.send({'t': 'mend'});
      mediaSent++;
    }
    await ch.send({'t': 'done'});
  }

  var opsReceived = 0;
  var mediaReceived = 0;

  Future<void> receiveAll() async {
    MediaWriter? writer;
    try {
      while (true) {
        final m = await ch.recv(timeout: const Duration(minutes: 2));
        switch (m['t']) {
          case 'ops':
            final ops = (m['ops'] as List)
                .map((j) => Op.fromJson((j as Map).cast<String, Object?>()))
                .toList();
            opsReceived += (await repo.mergeRemote(ops)).length;
          case 'mbegin':
            final id = m['id'] as String;
            if (!RegExp(r'^m[0-9a-f]{16}$').hasMatch(id)) throw StateError('id de mídia inválido');
            writer = await media.writer(id, m['mime'] as String, m['size'] as int);
          case 'mchunk':
            await writer!.add(base64.decode(m['d'] as String));
          case 'mend':
            await writer!.close();
            writer = null;
            mediaReceived++;
          case 'done':
            return;
        }
      }
    } catch (_) {
      await writer?.abort();
      rethrow;
    }
  }

  await Future.wait([sendAll(), receiveAll()]);
  return SessionResult(opsReceived, opsSent, mediaReceived, mediaSent);
}
