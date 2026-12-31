import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notas/core/crdt.dart';
import 'package:notas/core/fractional_index.dart';
import 'package:notas/core/tree.dart';

List<Map<String, Object?>> runs(String s) => [
      {'x': s}
    ];

String textOf(Replica r, String id) => runsToPlain(r[id]?['text']);

/// Relógio manual para tornar a concorrência determinística.
class FakeTime {
  int t = 1000;
  int call() => t;
}

void syncPair(Replica a, Replica b) {
  b.merge(a.missingFor(b.versionVector));
  a.merge(b.missingFor(a.versionVector));
}

String stateDigest(Replica r) {
  final ids = r.entities.keys.toList()..sort();
  return ids.map((id) {
    final e = r.entities[id]!;
    final fs = e.fields.keys.toList()..sort();
    return '$id{${fs.map((f) => '$f=${e.fields[f]!.value}').join(',')}}';
  }).join(';');
}

void main() {
  group('índice fracionário', () {
    test('sempre gera chave entre duas', () {
      final rnd = Random(1);
      final keys = <String>[keyAfter(null)];
      for (var i = 0; i < 2000; i++) {
        keys.sort();
        final idx = rnd.nextInt(keys.length + 1);
        final a = idx == 0 ? null : keys[idx - 1];
        final b = idx == keys.length ? null : keys[idx];
        final k = keyBetween(a, b);
        if (a != null) expect(k.compareTo(a) > 0, isTrue);
        if (b != null) expect(k.compareTo(b) < 0, isTrue);
        keys.add(k);
      }
    });
  });

  group('sincronização CRDT', () {
    late FakeTime time;
    late Replica mac;
    late Replica phone;

    setUp(() {
      time = FakeTime();
      mac = Replica('mac', now: time.call);
      phone = Replica('phone', now: time.call);
    });

    test('edições offline em notas diferentes se juntam', () {
      mac.set('n_1', 'folder', '');
      mac.set('b_1', 'note', 'n_1');
      mac.set('b_1', 'text', runs('do mac'));
      phone.set('n_2', 'folder', '');
      phone.set('b_2', 'note', 'n_2');
      phone.set('b_2', 'text', runs('do celular'));
      syncPair(mac, phone);
      expect(textOf(phone, 'b_1'), 'do mac');
      expect(textOf(mac, 'b_2'), 'do celular');
      expect(stateDigest(mac), stateDigest(phone));
    });

    test('edição simultânea do mesmo bloco não perde nenhum texto', () {
      mac.set('b_1', 'note', 'n_1');
      mac.set('b_1', 'type', 'text');
      mac.set('b_1', 'text', runs('original'));
      syncPair(mac, phone);

      time.t = 2000;
      mac.set('b_1', 'text', runs('versão mac'));
      time.t = 2001;
      phone.set('b_1', 'text', runs('versão celular'));
      time.t = 2002;
      mac.set('b_1', 'text', runs('versão mac 2'));

      syncPair(mac, phone);
      expect(stateDigest(mac), stateDigest(phone));

      final texts = mac.entities.values
          .where((e) => e.id.startsWith('b_') && !e.deleted && e['note'] == 'n_1')
          .map((e) => runsToPlain(e['text']))
          .toSet();
      expect(texts, containsAll(['versão mac 2', 'versão celular']));
      // A versão intermediária do mac não deve gerar cópia extra.
      expect(texts.length, 2);
    });

    test('convergência independe da ordem de chegada (3 réplicas)', () {
      final tablet = Replica('tablet', now: time.call);
      final rnd = Random(7);
      final reps = [mac, phone, tablet];
      for (var i = 0; i < 300; i++) {
        time.t += rnd.nextInt(3);
        final r = reps[rnd.nextInt(3)];
        final b = 'b_${rnd.nextInt(10)}';
        switch (rnd.nextInt(4)) {
          case 0:
            r.set(b, 'text', runs('t$i'));
          case 1:
            r.set(b, 'parent', rnd.nextBool() ? '' : 'b_${rnd.nextInt(10)}');
          case 2:
            r.set(b, 'checked', rnd.nextBool());
          default:
            r.set(b, 'note', 'n_1');
        }
        if (rnd.nextInt(20) == 0) syncPair(reps[rnd.nextInt(3)], reps[rnd.nextInt(3)]);
      }
      syncPair(mac, phone);
      syncPair(phone, tablet);
      syncPair(mac, phone);
      expect(stateDigest(mac), stateDigest(phone));
      expect(stateDigest(phone), stateDigest(tablet));
      // Nunca há ciclos na árvore.
      for (final e in mac.entities.values) {
        var p = e.str('parent');
        final seen = <String>{e.id};
        while (p != null && p.isNotEmpty) {
          expect(seen.add(p), isTrue, reason: 'ciclo em ${e.id}');
          p = mac[p]?.str('parent');
        }
      }
    });

    test('movimentos concorrentes que criariam ciclo são descartados', () {
      for (final id in ['b_a', 'b_b']) {
        mac.set(id, 'note', 'n_1');
        mac.set(id, 'parent', '');
      }
      syncPair(mac, phone);
      time.t = 3000;
      mac.set('b_a', 'parent', 'b_b');
      time.t = 3001;
      phone.set('b_b', 'parent', 'b_a');
      syncPair(mac, phone);
      expect(stateDigest(mac), stateDigest(phone));
      expect(mac['b_a']!['parent'], 'b_b');
      expect(mac['b_b']!['parent'], '');
    });

    test('sincronização incremental envia só o que falta', () {
      mac.set('b_1', 'text', runs('a'));
      syncPair(mac, phone);
      mac.set('b_1', 'text', runs('b'));
      expect(mac.missingFor(phone.versionVector).length, 1);
    });
  });
}
