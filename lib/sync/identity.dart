import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import '../data/secrets.dart';

/// Identidade de longo prazo do aparelho (par de chaves Ed25519).
class DeviceIdentity {
  final SimpleKeyPair keyPair;
  final String publicId;
  final String name;

  DeviceIdentity(this.keyPair, this.publicId, this.name);

  static Future<DeviceIdentity> fromSeed(List<int> seed, String name) async {
    final kp = await Ed25519().newKeyPairFromSeed(seed);
    final pub = await kp.extractPublicKey();
    return DeviceIdentity(kp, base64.encode(pub.bytes), name);
  }

  static Future<DeviceIdentity> load() async {
    final seed = await Secrets.getOrCreate('identity_seed', () => Secrets.randomB64(32));
    var name = Platform.localHostname;
    if (Platform.isAndroid) name = 'Android';
    if (Platform.isMacOS) name = name.replaceAll('.local', '');
    return fromSeed(base64Url.decode(base64Url.normalize(seed)), name);
  }

  Future<List<int>> sign(List<int> data) async =>
      (await Ed25519().sign(data, keyPair: keyPair)).bytes;

  static Future<bool> verify(String publicId, List<int> data, List<int> sig) {
    final pk = SimplePublicKey(base64.decode(publicId), type: KeyPairType.ed25519);
    return Ed25519().verify(data, signature: Signature(sig, publicKey: pk));
  }
}

class PairedDevice {
  final String id;
  final String name;
  final int lastSync;
  PairedDevice(this.id, this.name, this.lastSync);

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'lastSync': lastSync};
  factory PairedDevice.fromJson(Map<String, Object?> j) =>
      PairedDevice(j['id'] as String, j['name'] as String, (j['lastSync'] as int?) ?? 0);
}

/// Lista de aparelhos pareados, guardada no Keychain/Keystore.
class PairedDevices {
  final Map<String, PairedDevice> _devices = {};
  final bool persist;
  PairedDevices({this.persist = true});

  Iterable<PairedDevice> get all => _devices.values;
  bool contains(String id) => _devices.containsKey(id);
  PairedDevice? operator [](String id) => _devices[id];

  Future<void> load() async {
    final raw = await Secrets.read('paired_devices');
    if (raw == null) return;
    for (final j in (jsonDecode(raw) as List).cast<Map<String, Object?>>()) {
      final d = PairedDevice.fromJson(j);
      _devices[d.id] = d;
    }
  }

  Future<void> put(PairedDevice d) async {
    _devices[d.id] = d;
    if (persist) await Secrets.write('paired_devices', jsonEncode(_devices.values.map((e) => e.toJson()).toList()));
  }

  Future<void> remove(String id) async {
    _devices.remove(id);
    if (persist) await Secrets.write('paired_devices', jsonEncode(_devices.values.map((e) => e.toJson()).toList()));
  }
}
