import 'dart:async';
import 'dart:convert';
import 'dart:io';


import 'package:flutter/foundation.dart';
import 'package:nsd/nsd.dart' as nsd;

import '../data/repository.dart';
import '../data/secrets.dart';
import '../media/media_store.dart';
import 'identity.dart';
import 'secure_channel.dart';
import 'sync_session.dart';

enum SyncStatus { off, idle, syncing, error }

const serviceType = '_notaspriv._tcp';

class PeerEndpoint {
  final String id;
  final List<InternetAddress> addresses;
  final int port;
  PeerEndpoint(this.id, this.addresses, this.port);
}

/// Payload do QR code de pareamento.
class PairingInvite {
  final String id;
  final String name;
  final List<String> hosts;
  final int port;
  final List<int> secret;
  PairingInvite(this.id, this.name, this.hosts, this.port, this.secret);

  String encode() => jsonEncode({
        'app': 'notas',
        'v': 1,
        'id': id,
        'name': name,
        'hosts': hosts,
        'port': port,
        's': base64.encode(secret),
      });

  static PairingInvite? tryParse(String raw) {
    try {
      final j = jsonDecode(raw) as Map<String, Object?>;
      if (j['app'] != 'notas') return null;
      return PairingInvite(j['id'] as String, j['name'] as String,
          (j['hosts'] as List).cast<String>(), j['port'] as int, base64.decode(j['s'] as String));
    } catch (_) {
      return null;
    }
  }
}

/// Descoberta via mDNS/Bonjour, servidor TCP local, pareamento e sincronização
/// automática com aparelhos pareados na mesma rede.
class SyncService extends ChangeNotifier {
  final NotesRepository repo;
  final MediaStore media;
  final DeviceIdentity identity;
  final PairedDevices paired;
  final bool enableMdns;

  SyncService(this.repo, this.media, this.identity, this.paired, {this.enableMdns = true});

  ServerSocket? _server;
  nsd.Registration? _registration;
  nsd.Discovery? _discovery;
  final Map<String, PeerEndpoint> _peers = {};
  final Set<String> _busy = {};
  Timer? _periodic;
  Timer? _debounce;
  StreamSubscription<Object?>? _localSub;

  SyncStatus status = SyncStatus.off;
  String? lastError;
  DateTime? lastSync;
  PairingInvite? _activeInvite;
  DateTime? _inviteExpiry;
  void Function(PairedDevice)? onPaired;

  int get port => _server?.port ?? 0;
  Iterable<String> get visiblePeers => _peers.keys;

  Future<void> start() async {
    final last = paired.all.map((d) => d.lastSync).fold<int>(0, (a, b) => a > b ? a : b);
    if (last > 0) lastSync = DateTime.fromMillisecondsSinceEpoch(last);
    _server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    _server!.listen(_onIncoming);
    status = SyncStatus.idle;
    notifyListeners();
    if (enableMdns) {
      try {
        _registration = await nsd.register(nsd.Service(
          name: 'notas-${identity.publicId.substring(0, 8).replaceAll(RegExp(r'[^A-Za-z0-9]'), 'x')}',
          type: serviceType,
          port: port,
          txt: {'id': Uint8List.fromList(utf8.encode(identity.publicId))},
        ));
        _discovery = await nsd.startDiscovery(serviceType, ipLookupType: nsd.IpLookupType.any);
        _discovery!.addServiceListener(_onService);
      } catch (e) {
        lastError = 'mDNS indisponível: $e';
        notifyListeners();
      }
    }
    _periodic = Timer.periodic(const Duration(seconds: 30), (_) => syncAll());
    _localSub = repo.localOps.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 2), syncAll);
    });
  }

  void _onService(nsd.Service s, nsd.ServiceStatus st) {
    final raw = s.txt?['id'];
    if (raw == null) return;
    final id = utf8.decode(raw);
    if (id == identity.publicId) return;
    if (st == nsd.ServiceStatus.lost) {
      _peers.remove(id);
    } else if (s.port != null) {
      final addrs = s.addresses ?? [];
      _peers[id] = PeerEndpoint(id, addrs, s.port!);
      if (paired.contains(id)) unawaited(syncWith(id));
    }
    notifyListeners();
  }

  /// Registra um endereço manualmente (útil em testes ou sem mDNS).
  void addPeerEndpoint(PeerEndpoint p) => _peers[p.id] = p;

  Future<void> syncAll() async {
    for (final id in _peers.keys.toList()) {
      if (paired.contains(id)) await syncWith(id);
    }
  }

  void _setStatus(SyncStatus s, {String? error}) {
    status = s;
    if (error != null) lastError = error;
    notifyListeners();
  }

  Future<bool> syncWith(String peerId) async {
    final ep = _peers[peerId];
    if (ep == null || _busy.contains(peerId)) return false;
    // Só o aparelho com id menor inicia, evitando sessões duplicadas.
    if (identity.publicId.compareTo(peerId) > 0 && enableMdns) return false;
    _busy.add(peerId);
    _setStatus(SyncStatus.syncing);
    try {
      final socket = await _connectAny(ep.addresses, ep.port);
      final ch = await SecureChannel.initiate(socket, identity,
          mode: ChannelMode.sync, acceptPeer: (id) => id == peerId && paired.contains(id));
      await _runAndRecord(ch);
      return true;
    } catch (e) {
      _setStatus(SyncStatus.error, error: 'Falha ao sincronizar: $e');
      return false;
    } finally {
      _busy.remove(peerId);
    }
  }

  Future<Socket> _connectAny(List<InternetAddress> addrs, int port) async {
    Object? lastErr;
    final sorted = [...addrs]..sort((a, b) => a.type == InternetAddressType.IPv4 ? -1 : 1);
    for (final a in sorted) {
      try {
        return await Socket.connect(a, port, timeout: const Duration(seconds: 5));
      } catch (e) {
        lastErr = e;
      }
    }
    throw lastErr ?? const SocketException('sem endereço');
  }

  Future<void> _runAndRecord(SecureChannel ch) async {
    try {
      await runSyncSession(ch, repo, media);
      final now = DateTime.now();
      lastSync = now;
      final d = paired[ch.peerId];
      await paired.put(PairedDevice(ch.peerId, d?.name ?? ch.peerName, now.millisecondsSinceEpoch));
      _setStatus(SyncStatus.idle);
    } finally {
      await ch.close();
    }
  }

  Future<void> _onIncoming(Socket socket) async {
    String? peer;
    try {
      final ch = await SecureChannel.respond(socket, identity, authorize: _authorize);
      peer = ch.peerId;
      if (_busy.contains(peer)) {
        await ch.close();
        return;
      }
      _busy.add(peer);
      _setStatus(SyncStatus.syncing);
      await _runAndRecord(ch);
    } catch (e) {
      _setStatus(SyncStatus.error, error: 'Conexão recusada/falhou: $e');
    } finally {
      if (peer != null) _busy.remove(peer);
    }
  }

  Future<bool> _authorize(String peerId, String peerName, ChannelMode mode,
      List<int>? proof, List<int> transcript) async {
    if (mode == ChannelMode.sync) return paired.contains(peerId);
    final invite = _activeInvite;
    if (invite == null || proof == null) return false;
    if (_inviteExpiry != null && DateTime.now().isAfter(_inviteExpiry!)) return false;
    final expected = await SecureChannel.pairingProof(invite.secret, transcript);
    if (!_constantTimeEq(expected, proof)) return false;
    _activeInvite = null;
    final d = PairedDevice(peerId, peerName, 0);
    await paired.put(d);
    onPaired?.call(d);
    return true;
  }

  static bool _constantTimeEq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var r = 0;
    for (var i = 0; i < a.length; i++) {
      r |= a[i] ^ b[i];
    }
    return r == 0;
  }

  /// Lado que mostra o QR (Mac): cria um convite de uso único (5 min).
  Future<PairingInvite> createInvite() async {
    final hosts = <String>[];
    for (final ni in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in ni.addresses) {
        if (!a.isLoopback) hosts.add(a.address);
      }
    }
    final secret = base64Url.decode(base64Url.normalize(Secrets.randomB64(32)));
    _activeInvite = PairingInvite(identity.publicId, identity.name, hosts, port, secret);
    _inviteExpiry = DateTime.now().add(const Duration(minutes: 5));
    return _activeInvite!;
  }

  void cancelInvite() => _activeInvite = null;

  /// Lado que lê o QR (celular): conecta, pareia e já sincroniza.
  Future<void> acceptInvite(PairingInvite inv) async {
    _setStatus(SyncStatus.syncing);
    try {
      final socket = await _connectAny(
          inv.hosts.map((h) => InternetAddress(h)).toList(), inv.port);
      final ch = await SecureChannel.initiate(socket, identity,
          mode: ChannelMode.pair, acceptPeer: (id) => id == inv.id, pairingSecret: inv.secret);
      await paired.put(PairedDevice(inv.id, inv.name, 0));
      _peers.putIfAbsent(inv.id, () => PeerEndpoint(inv.id,
          inv.hosts.map((h) => InternetAddress(h)).toList(), inv.port));
      await _runAndRecord(ch);
    } catch (e) {
      _setStatus(SyncStatus.error, error: 'Pareamento falhou: $e');
      rethrow;
    }
  }

  Future<void> unpair(String id) async {
    await paired.remove(id);
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    _periodic?.cancel();
    _debounce?.cancel();
    await _localSub?.cancel();
    if (_registration != null) await nsd.unregister(_registration!);
    if (_discovery != null) await nsd.stopDiscovery(_discovery!);
    await _server?.close();
    super.dispose();
  }
}
