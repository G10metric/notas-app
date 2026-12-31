import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'identity.dart';

class HandshakeError implements Exception {
  final String message;
  HandshakeError(this.message);
  @override
  String toString() => 'HandshakeError: $message';
}

/// Lê frames com prefixo de tamanho (4 bytes big-endian) de um socket.
class FrameReader {
  final _buf = BytesBuilder();
  final _frames = <Uint8List>[];
  Completer<void>? _waiter;
  bool _closed = false;
  Object? _error;
  late final StreamSubscription<Uint8List> _sub;

  FrameReader(Stream<Uint8List> stream) {
    _sub = stream.listen(_onData, onDone: () {
      _closed = true;
      _wake();
    }, onError: (Object e) {
      _error = e;
      _wake();
    });
  }

  void _wake() {
    final w = _waiter;
    _waiter = null;
    w?.complete();
  }

  void _onData(Uint8List data) {
    _buf.add(data);
    var bytes = _buf.takeBytes();
    var off = 0;
    while (bytes.length - off >= 4) {
      final len = ByteData.sublistView(bytes, off, off + 4).getUint32(0);
      if (len > 64 * 1024 * 1024) {
        _error = HandshakeError('frame grande demais');
        break;
      }
      if (bytes.length - off - 4 < len) break;
      _frames.add(Uint8List.sublistView(bytes, off + 4, off + 4 + len));
      off += 4 + len;
    }
    if (off < bytes.length) _buf.add(Uint8List.sublistView(bytes, off));
    _wake();
  }

  Future<Uint8List> next({Duration timeout = const Duration(seconds: 60)}) async {
    while (_frames.isEmpty) {
      if (_error != null) throw _error!;
      if (_closed) throw const SocketException('conexão fechada');
      _waiter = Completer<void>();
      await _waiter!.future.timeout(timeout);
    }
    return _frames.removeAt(0);
  }

  Future<void> cancel() => _sub.cancel();
}

void writeFrame(Socket s, List<int> payload) {
  final h = ByteData(4)..setUint32(0, payload.length);
  s.add(h.buffer.asUint8List());
  s.add(payload);
}

enum ChannelMode { sync, pair }

/// Resultado da autorização do lado que responde.
typedef Authorize = Future<bool> Function(
    String peerId, String peerName, ChannelMode mode, List<int>? proof, List<int> transcript);

/// Canal autenticado e cifrado de ponta a ponta entre dois aparelhos.
///
/// Handshake (inspirado no Noise XX com chaves estáticas assinadas):
///  1. I→R: chave efêmera X25519 de I, identidade Ed25519 de I
///  2. R→I: chave efêmera de R, identidade de R, assinatura de R sobre a transcrição
///  3. I→R: assinatura de I sobre a transcrição (+ prova HMAC do segredo do QR no pareamento)
/// Chaves de sessão = HKDF(X25519(eI, eR), transcrição). Mensagens: AES-256-GCM
/// com nonce por contador (protege contra replay/reordenação).
class SecureChannel {
  final Socket socket;
  final FrameReader _reader;
  final SecretKey _sendKey;
  final SecretKey _recvKey;
  final String peerId;
  final String peerName;
  int _sendCtr = 0;
  int _recvCtr = 0;
  static final _aes = AesGcm.with256bits();

  SecureChannel._(this.socket, this._reader, this._sendKey, this._recvKey, this.peerId, this.peerName);

  static List<int> _nonce(int ctr) {
    final b = ByteData(12)..setUint64(4, ctr);
    return b.buffer.asUint8List();
  }

  static Future<List<int>> _hash(List<List<int>> parts) async {
    final all = <int>[];
    for (final p in parts) {
      all.addAll((ByteData(4)..setUint32(0, p.length)).buffer.asUint8List());
      all.addAll(p);
    }
    return (await Sha256().hash(all)).bytes;
  }

  static Future<(SecretKey, SecretKey)> _deriveKeys(
      SimpleKeyPair eph, List<int> peerEph, List<int> th) async {
    final shared = await X25519().sharedSecretKey(
        keyPair: eph, remotePublicKey: SimplePublicKey(peerEph, type: KeyPairType.x25519));
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final i2r = await hkdf.deriveKey(secretKey: shared, nonce: th, info: utf8.encode('notas i2r'));
    final r2i = await hkdf.deriveKey(secretKey: shared, nonce: th, info: utf8.encode('notas r2i'));
    return (i2r, r2i);
  }

  static Future<List<int>> pairingProof(List<int> secret, List<int> transcript) async =>
      (await Hmac.sha256().calculateMac(transcript, secretKey: SecretKey(secret))).bytes;

  static Future<SecureChannel> initiate(
    Socket socket,
    DeviceIdentity me, {
    required ChannelMode mode,
    required bool Function(String peerId) acceptPeer,
    List<int>? pairingSecret,
  }) async {
    final reader = FrameReader(socket);
    try {
      final eph = await X25519().newKeyPair();
      final ephPub = (await eph.extractPublicKey()).bytes;
      final m1 = utf8.encode(jsonEncode({
        'v': 1,
        'mode': mode.name,
        'e': base64.encode(ephPub),
        'id': me.publicId,
        'name': me.name,
      }));
      writeFrame(socket, m1);
      final m2raw = await reader.next(timeout: const Duration(seconds: 15));
      final m2 = jsonDecode(utf8.decode(m2raw)) as Map<String, Object?>;
      final peerId = m2['id'] as String;
      final peerEph = base64.decode(m2['e'] as String);
      final th2 = await _hash([utf8.encode('notas-v1'), m1, peerEph, utf8.encode(peerId), utf8.encode(m2['name'] as String)]);
      if (!await DeviceIdentity.verify(peerId, th2, base64.decode(m2['sig'] as String))) {
        throw HandshakeError('assinatura do par inválida');
      }
      if (!acceptPeer(peerId)) throw HandshakeError('aparelho não pareado');
      final th3 = await _hash([th2, utf8.encode('I')]);
      writeFrame(socket, utf8.encode(jsonEncode({
        'sig': base64.encode(await me.sign(th3)),
        if (pairingSecret != null) 'proof': base64.encode(await pairingProof(pairingSecret, th3)),
      })));
      final (i2r, r2i) = await _deriveKeys(eph, peerEph, th3);
      final ch = SecureChannel._(socket, reader, i2r, r2i, peerId, m2['name'] as String);
      final ok = await ch.recv(timeout: const Duration(seconds: 15));
      if (ok['ok'] != true) throw HandshakeError('recusado pelo par');
      return ch;
    } catch (_) {
      await reader.cancel();
      socket.destroy();
      rethrow;
    }
  }

  static Future<SecureChannel> respond(Socket socket, DeviceIdentity me,
      {required Authorize authorize}) async {
    final reader = FrameReader(socket);
    try {
      final m1 = await reader.next(timeout: const Duration(seconds: 15));
      final j1 = jsonDecode(utf8.decode(m1)) as Map<String, Object?>;
      final peerId = j1['id'] as String;
      final peerName = j1['name'] as String;
      final mode = ChannelMode.values.byName(j1['mode'] as String);
      final peerEph = base64.decode(j1['e'] as String);
      final eph = await X25519().newKeyPair();
      final ephPub = (await eph.extractPublicKey()).bytes;
      final th2 = await _hash([utf8.encode('notas-v1'), m1, ephPub, utf8.encode(me.publicId), utf8.encode(me.name)]);
      writeFrame(socket, utf8.encode(jsonEncode({
        'e': base64.encode(ephPub),
        'id': me.publicId,
        'name': me.name,
        'sig': base64.encode(await me.sign(th2)),
      })));
      final m3 = jsonDecode(utf8.decode(await reader.next(timeout: const Duration(seconds: 30))))
          as Map<String, Object?>;
      final th3 = await _hash([th2, utf8.encode('I')]);
      if (!await DeviceIdentity.verify(peerId, th3, base64.decode(m3['sig'] as String))) {
        throw HandshakeError('assinatura do par inválida');
      }
      final proof = m3['proof'] == null ? null : base64.decode(m3['proof'] as String);
      if (!await authorize(peerId, peerName, mode, proof, th3)) {
        throw HandshakeError('aparelho não autorizado');
      }
      final (i2r, r2i) = await _deriveKeys(eph, peerEph, th3);
      final ch = SecureChannel._(socket, reader, r2i, i2r, peerId, peerName);
      await ch.send({'ok': true});
      return ch;
    } catch (_) {
      await reader.cancel();
      socket.destroy();
      rethrow;
    }
  }

  Future<void> _sendChain = Future.value();

  Future<void> send(Map<String, Object?> msg) {
    final next = _sendChain.then((_) async {
      final box = await _aes.encrypt(utf8.encode(jsonEncode(msg)),
          secretKey: _sendKey, nonce: _nonce(_sendCtr++));
      writeFrame(socket, [...box.cipherText, ...box.mac.bytes]);
      await socket.flush();
    });
    _sendChain = next.catchError((_) {});
    return next;
  }

  Future<Map<String, Object?>> recv({Duration timeout = const Duration(seconds: 60)}) async {
    final f = await _reader.next(timeout: timeout);
    final box = SecretBox(f.sublist(0, f.length - 16),
        nonce: _nonce(_recvCtr++), mac: Mac(f.sublist(f.length - 16)));
    final plain = await _aes.decrypt(box, secretKey: _recvKey);
    return jsonDecode(utf8.decode(plain)) as Map<String, Object?>;
  }

  Future<void> close() async {
    await _reader.cancel();
    try {
      await socket.close();
    } catch (_) {}
    socket.destroy();
  }
}
