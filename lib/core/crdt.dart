import 'hlc.dart';
import 'op.dart';

/// Campos de conteúdo: em edições concorrentes o valor perdedor é preservado
/// num bloco de conflito em vez de ser descartado.
const conflictFields = {'text', 'table'};

class FieldVal {
  final Object? value;
  final Hlc hlc;
  final bool derived;
  const FieldVal(this.value, this.hlc, {this.derived = false});
}

class Entity {
  final String id;
  final Map<String, FieldVal> fields = {};
  Entity(this.id);

  Object? operator [](String f) => fields[f]?.value;
  bool get deleted => this['deleted'] == true;
  String? str(String f) => this[f] as String?;
}

/// Réplica do CRDT baseada num log de operações LWW por campo, com
/// movimentação de árvore segura contra ciclos e preservação de conflitos.
/// O estado é uma função pura do conjunto de operações (replay ordenado por
/// HLC), então todas as réplicas que viram as mesmas operações convergem.
class Replica {
  final String node;
  final HlcClock clock;
  int _seq = 0;
  final Map<String, Op> _ops = {};
  final Map<String, int> _vv = {};
  final Map<String, Entity> _state = {};
  Hlc _maxHlc = Hlc.zero;
  int version = 0;

  Replica(this.node, {int Function()? now}) : clock = HlcClock(node, now: now);

  Map<String, Entity> get entities => _state;
  Map<String, int> get versionVector => Map.unmodifiable(_vv);
  Iterable<Op> get ops => _ops.values;
  int get opCount => _ops.length;

  Entity? operator [](String id) => _state[id];

  /// Carrega operações persistidas (sem gerar novas).
  void load(Iterable<Op> ops) {
    for (final op in ops) {
      _ops[op.id] = op;
      if (op.node == node && op.seq > _seq) _seq = op.seq;
      clock.observe(op.hlc);
    }
    _recomputeVv(_ops.values.map((o) => o.node).toSet());
    _rebuild();
  }

  Op set(String entity, String field, Object? value) {
    final cur = _state[entity]?.fields[field];
    final op = Op(
      node: node,
      seq: ++_seq,
      hlc: clock.tick(),
      entity: entity,
      field: field,
      value: value,
      prev: conflictFields.contains(field) ? cur?.hlc.toString() : null,
    );
    _ops[op.id] = op;
    _vv[node] = _seq;
    _apply(op);
    version++;
    return op;
  }

  /// Junta operações remotas. Retorna as que eram novas.
  List<Op> merge(Iterable<Op> incoming) {
    final fresh = <Op>[];
    for (final op in incoming) {
      if (_ops.containsKey(op.id)) continue;
      _ops[op.id] = op;
      fresh.add(op);
      clock.observe(op.hlc);
    }
    if (fresh.isEmpty) return fresh;
    _recomputeVv(fresh.map((o) => o.node).toSet());
    fresh.sort((a, b) => a.hlc.compareTo(b.hlc));
    if (fresh.first.hlc.compareTo(_maxHlc) > 0) {
      for (final op in fresh) {
        _apply(op);
      }
    } else {
      _rebuild();
    }
    version++;
    return fresh;
  }

  /// Operações que um par com o vetor [peerVv] ainda não tem.
  List<Op> missingFor(Map<String, int> peerVv) {
    final res = _ops.values
        .where((o) => o.seq > (peerVv[o.node] ?? 0))
        .toList()
      ..sort((a, b) {
        final c = a.node.compareTo(b.node);
        return c != 0 ? c : a.seq.compareTo(b.seq);
      });
    return res;
  }

  void _recomputeVv(Set<String> nodes) {
    for (final n in nodes) {
      var v = _vv[n] ?? 0;
      while (_ops.containsKey('$n:${v + 1}')) {
        v++;
      }
      _vv[n] = v;
    }
  }

  void _rebuild() {
    _state.clear();
    _maxHlc = Hlc.zero;
    final sorted = _ops.values.toList()..sort((a, b) => a.hlc.compareTo(b.hlc));
    for (final op in sorted) {
      _apply(op);
    }
  }

  Entity _entity(String id) => _state.putIfAbsent(id, () => Entity(id));

  bool _wouldCycle(String entity, String? newParent) {
    var p = newParent;
    var guard = 0;
    while (p != null && p.isNotEmpty && guard++ < 100000) {
      if (p == entity) return true;
      p = _state[p]?.str('parent');
    }
    return false;
  }

  void _apply(Op op) {
    if (op.hlc.compareTo(_maxHlc) > 0) _maxHlc = op.hlc;
    final e = _entity(op.entity);
    final cur = e.fields[op.field];
    if (cur != null && cur.hlc.compareTo(op.hlc) >= 0) return;
    if (op.field == 'parent' && _wouldCycle(op.entity, op.value as String?)) {
      return;
    }
    if (cur != null &&
        conflictFields.contains(op.field) &&
        op.prev != cur.hlc.toString() &&
        cur.hlc.node != op.node &&
        !_sameValue(cur.value, op.value)) {
      _preserveConflict(e, op.field, cur, op);
    }
    e.fields[op.field] = FieldVal(op.value, op.hlc);
  }

  static bool _sameValue(Object? a, Object? b) => a.toString() == b.toString();

  void _preserveConflict(Entity e, String field, FieldVal loser, Op winner) {
    final loserBranch = 'b_cf_${e.id}_${loser.hlc.node}';
    final c = _entity(loserBranch);
    void put(String f, Object? v) {
      final existing = c.fields[f];
      if (existing == null || existing.hlc.compareTo(winner.hlc) < 0) {
        c.fields[f] = FieldVal(v, winner.hlc, derived: true);
      }
    }

    put('type', e['type'] ?? 'text');
    put('note', e['note']);
    put('parent', e['parent'] ?? '');
    put('order', '${e.str('order') ?? 'V'}V');
    put(field, loser.value);
    put('conflict', true);
    put('deleted', false);

    // O autor do vencedor continua sua linha de edição no bloco principal:
    // a cópia derivada anterior dele (se não foi editada) fica obsoleta.
    final ownBranch = _state['b_cf_${e.id}_${winner.node}'];
    if (ownBranch != null &&
        ownBranch.fields[field]?.derived == true &&
        (ownBranch.fields['deleted']?.hlc.compareTo(winner.hlc) ?? -1) < 0) {
      ownBranch.fields['deleted'] = FieldVal(true, winner.hlc, derived: true);
    }
  }
}
