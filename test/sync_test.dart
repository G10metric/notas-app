import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notas/core/tree.dart';
import 'package:notas/data/op_store.dart';
import 'package:notas/data/repository.dart';
import 'package:notas/media/media_store.dart';
import 'package:notas/sync/identity.dart';
import 'package:notas/sync/secure_channel.dart';
import 'package:notas/sync/sync_service.dart';

class Device {
  final NotesRepository repo;
  final MediaStore media;
  final SyncService sync;
  Device(this.repo, this.media, this.sync);
}

Future<Device> makeDevice(String name, Directory tmp) async {
  final rnd = Random(name.hashCode);
  final id = await DeviceIdentity.fromSeed(List.generate(32, (_) => rnd.nextInt(256)), name);
  final repo = await NotesRepository.open(MemoryOpStore(), name);
  final media = MediaStore(Directory('${tmp.path}/$name'), List.generate(32, (i) => i + name.length));
  final sync = SyncService(repo, media, id, PairedDevices(persist: false), enableMdns: false);
  await sync.start();
  return Device(repo, media, sync);
}

PeerEndpoint endpointOf(Device d) =>
    PeerEndpoint(d.sync.identity.publicId, [InternetAddress.loopbackIPv4], d.sync.port);

Set<String> noteTexts(NotesRepository r, String note) =>
    r.tree(note).flatten(respectCollapsed: false).map((f) => runsToPlain(f.block['text'])).toSet();

void main() {
  late Directory tmp;
  late Device mac;
  late Device phone;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('notas_sync');
    mac = await makeDevice('mac', tmp);
    phone = await makeDevice('phone', tmp);
  });

  tearDown(() async {
    await mac.sync.dispose();
    await phone.sync.dispose();
    await tmp.delete(recursive: true);
  });

  Future<void> pair() async {
    final invite = await mac.sync.createInvite();
    final parsed = PairingInvite.tryParse(invite.encode())!;
    final local = PairingInvite(parsed.id, parsed.name, ['127.0.0.1'], parsed.port, parsed.secret);
    await phone.sync.acceptInvite(local);
    mac.sync.addPeerEndpoint(endpointOf(phone));
  }

  test('código manual curto faz ida e volta de IP, porta e segredo', () {
    final invite = PairingInvite('id', 'Mac', ['192.168.0.42'], 51234,
        [1, 2, 3, 4, 5, 6, 7, 8]);
    final code = invite.manualCode();
    expect(code, isNotNull);
    expect(code!.length, lessThan(30));
    final parsed = PairingInvite.parseManual(code)!;
    expect(parsed.ip, '192.168.0.42');
    expect(parsed.port, 51234);
    expect(parsed.secret, [1, 2, 3, 4, 5, 6, 7, 8]);
    // Tolera caracteres ambíguos digitados (O→0, I/L→1) e minúsculas.
    expect(PairingInvite.parseManual(code.toLowerCase()), isNotNull);
  });

  test('pareamento por convite autentica os dois lados e sincroniza', () async {
    final n = mac.repo.createNote();
    await pair();
    expect(mac.sync.paired.contains(phone.sync.identity.publicId), isTrue);
    expect(phone.sync.paired.contains(mac.sync.identity.publicId), isTrue);
    expect(phone.repo.notes().map((e) => e.id), contains(n));
    expect(phone.sync.lastSync, isNotNull);
  });

  test('convite com segredo errado é recusado', () async {
    final invite = await mac.sync.createInvite();
    final bad = PairingInvite(invite.id, invite.name, ['127.0.0.1'], invite.port, List.filled(32, 7));
    await expectLater(phone.sync.acceptInvite(bad), throwsA(anything));
    expect(mac.sync.paired.contains(phone.sync.identity.publicId), isFalse);
  });

  test('aparelho não pareado não consegue sincronizar', () async {
    final intruder = await makeDevice('intruso', tmp);
    // O intruso finge conhecer o Mac, mas o Mac não o conhece.
    await intruder.sync.paired.put(PairedDevice(mac.sync.identity.publicId, 'mac', 0));
    intruder.sync.addPeerEndpoint(endpointOf(mac));
    mac.repo.createNote();
    final ok = await intruder.sync.syncWith(mac.sync.identity.publicId);
    expect(ok, isFalse);
    expect(intruder.repo.notes(), isEmpty);
    await intruder.sync.dispose();
  });

  test('edições simultâneas offline nos dois aparelhos se juntam sem perda', () async {
    final note = mac.repo.createNote();
    final first = mac.repo.tree(note).children('').first.id;
    mac.repo.set(first, 'text', [{'x': 'Compras'}]);
    final item = mac.repo.createBlock(note, BlockType.todo, afterId: first,
        fields: {'text': [{'x': 'leite'}]});
    await pair();

    // Offline: ambos editam a mesma nota (inclusive o mesmo bloco).
    mac.repo.set(item, 'text', [{'x': 'leite integral'}]);
    mac.repo.createBlock(note, BlockType.todo, afterId: item, fields: {'text': [{'x': 'pão'}]});
    await Future<void>.delayed(const Duration(milliseconds: 5));
    phone.repo.set(item, 'text', [{'x': 'leite desnatado'}]);
    phone.repo.createBlock(note, BlockType.todo, afterId: item, fields: {'text': [{'x': 'café'}]});
    phone.repo.toggleTodo(item);

    final ok = await phone.sync.syncWith(mac.sync.identity.publicId);
    expect(ok, isTrue);

    final macTexts = noteTexts(mac.repo, note);
    final phoneTexts = noteTexts(phone.repo, note);
    expect(macTexts, phoneTexts);
    expect(macTexts, containsAll(['Compras', 'pão', 'café', 'leite integral', 'leite desnatado']));
    expect(mac.repo.replica[item]!['checked'], isTrue);
    expect(mac.repo.snapshot(note), phone.repo.snapshot(note));
  });

  test('mídias sincronizam de forma incremental e criptografadas', () async {
    await pair();
    final bytes = List.generate(300 * 1024, (i) => i % 251);
    final id = await mac.media.importBytes(bytes, 'image/gif');
    final raw = await File('${tmp.path}/mac/$id.enc').readAsBytes();
    // Conteúdo cifrado: o trecho aberto não aparece no arquivo.
    expect(_indexOf(raw, bytes.sublist(1000, 1032)), -1);

    await phone.sync.syncWith(mac.sync.identity.publicId);
    expect(phone.media.has(id), isTrue);
    expect(await phone.media.readAll(id), bytes);
    expect((await phone.media.meta(id)).mime, 'image/gif');

    // Segunda rodada não reenvia a mídia.
    final id2 = await phone.media.importBytes([1, 2, 3], 'image/png');
    await phone.sync.syncWith(mac.sync.identity.publicId);
    expect(await mac.media.readAll(id2), [1, 2, 3]);
    expect(await mac.media.readRange(id, 70000, 70010), bytes.sublist(70000, 70010));
  });

  test('canal cifrado recusa par com identidade inesperada', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final a = await DeviceIdentity.fromSeed(List.filled(32, 1), 'a');
    final b = await DeviceIdentity.fromSeed(List.filled(32, 2), 'b');
    server.listen((s) async {
      try {
        await SecureChannel.respond(s, b, authorize: (id, name, mode, proof, th) async => true);
      } catch (_) {}
    });
    final s = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
    await expectLater(
        SecureChannel.initiate(s, a, mode: ChannelMode.sync, acceptPeer: (id) => false),
        throwsA(isA<HandshakeError>()));
    await server.close();
  });
}

int _indexOf(List<int> hay, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= hay.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}
