import 'crdt.dart';
import 'fractional_index.dart';

class BlockType {
  static const text = 'text';
  static const h1 = 'h1';
  static const h2 = 'h2';
  static const h3 = 'h3';
  static const bullet = 'bullet';
  static const numbered = 'numbered';
  static const todo = 'todo';
  static const toggle = 'toggle';
  static const image = 'image';
  static const gif = 'gif';
  static const video = 'video';
  static const table = 'table';

  static const all = [text, h1, h2, h3, bullet, numbered, todo, toggle, image, gif, video, table];
  static const textual = {text, h1, h2, h3, bullet, numbered, todo, toggle};
  static const media = {image, gif, video};
}

enum DropPosition { before, after, inside }

class FlatBlock {
  final Entity block;
  final int depth;
  final int number;
  FlatBlock(this.block, this.depth, this.number);
  String get id => block.id;
  String get type => block.str('type') ?? BlockType.text;
}

/// Consultas e planos de edição sobre a árvore de blocos de uma nota.
class NoteTree {
  final Replica replica;
  final String noteId;
  late final Map<String, List<Entity>> _children = _index();

  NoteTree(this.replica, this.noteId);

  Map<String, List<Entity>> _index() {
    final map = <String, List<Entity>>{};
    for (final e in replica.entities.values) {
      if (!e.id.startsWith('b_') || e.deleted || e['note'] != noteId) continue;
      map.putIfAbsent(e.str('parent') ?? '', () => []).add(e);
    }
    for (final list in map.values) {
      list.sort(compareOrder);
    }
    return map;
  }

  static int compareOrder(Entity a, Entity b) {
    final c = (a.str('order') ?? '').compareTo(b.str('order') ?? '');
    return c != 0 ? c : a.id.compareTo(b.id);
  }

  /// Filhos na ordem bruta (chaves de ordenação).
  List<Entity> children(String parent) => _children[parent] ?? const [];

  /// Filhos na ordem de exibição: dentro de cada nível, to-dos marcados vão
  /// para o fim (ocupando as posições de to-do), os abertos ficam antes.
  List<Entity> displayChildren(String parent) => sortTodos(children(parent));

  /// Em cada sequência contígua de to-dos irmãos, os marcados vão para o fim.
  static List<Entity> sortTodos(List<Entity> siblings) {
    if (!siblings.any((b) => b['checked'] == true)) return siblings;
    final result = <Entity>[];
    var run = <Entity>[];
    void flush() {
      result.addAll(run.where((b) => b['checked'] != true));
      result.addAll(run.where((b) => b['checked'] == true));
      run = [];
    }

    for (final b in siblings) {
      if (b['type'] == BlockType.todo) {
        run.add(b);
      } else {
        flush();
        result.add(b);
      }
    }
    flush();
    return result;
  }

  Entity? parentOf(String id) {
    final p = replica[id]?.str('parent') ?? '';
    return p.isEmpty ? null : replica[p];
  }

  bool isAncestor(String ancestor, String id) {
    var p = replica[id]?.str('parent') ?? '';
    while (p.isNotEmpty) {
      if (p == ancestor) return true;
      p = replica[p]?.str('parent') ?? '';
    }
    return false;
  }

  List<FlatBlock> flatten({bool respectCollapsed = true}) {
    final out = <FlatBlock>[];
    void walk(String parent, int depth) {
      var number = 0;
      for (final b in displayChildren(parent)) {
        final type = b.str('type');
        number = type == BlockType.numbered ? number + 1 : 0;
        out.add(FlatBlock(b, depth, number));
        final collapsed = type == BlockType.toggle && b['collapsed'] != false;
        if (!(respectCollapsed && collapsed)) walk(b.id, depth + 1);
      }
    }

    walk('', 0);
    return out;
  }

  /// Ids do bloco e de todos os descendentes.
  List<String> subtree(String id) {
    final res = <String>[id];
    for (final c in children(id)) {
      res.addAll(subtree(c.id));
    }
    return res;
  }

  String orderAfter(String parent, String? afterId) {
    final sibs = children(parent);
    if (afterId == null) {
      return sibs.isEmpty ? keyAfter(null) : keyBefore(sibs.first.str('order'));
    }
    final idx = sibs.indexWhere((e) => e.id == afterId);
    final a = idx >= 0 ? sibs[idx].str('order') : null;
    String? b;
    if (idx >= 0) {
      // Pula irmãos com a mesma chave (inserções concorrentes).
      for (var j = idx + 1; j < sibs.length; j++) {
        final o = sibs[j].str('order');
        if (o != a) {
          b = o;
          break;
        }
      }
    }
    return keyBetween(a, b);
  }

  String orderBefore(String parent, String beforeId) {
    final sibs = children(parent);
    final idx = sibs.indexWhere((e) => e.id == beforeId);
    final b = sibs[idx].str('order');
    String? a;
    for (var j = idx - 1; j >= 0; j--) {
      final o = sibs[j].str('order');
      if (o != b) {
        a = o;
        break;
      }
    }
    return keyBetween(a, b);
  }

  String orderAtEnd(String parent) {
    final sibs = children(parent);
    return keyAfter(sibs.isEmpty ? null : sibs.last.str('order'));
  }

  /// Plano de movimentação (campos parent/order). Os filhos acompanham o
  /// bloco porque continuam apontando para ele. Retorna null se inválido.
  Map<String, String>? planMove(String id, String targetId, DropPosition pos) {
    if (id == targetId || isAncestor(id, targetId)) return null;
    final target = replica[targetId];
    if (target == null) return null;
    final tParent = target.str('parent') ?? '';
    switch (pos) {
      case DropPosition.inside:
        return {'parent': targetId, 'order': orderAtEnd(targetId)};
      case DropPosition.before:
        return {'parent': tParent, 'order': orderBefore(tParent, targetId)};
      case DropPosition.after:
        return {'parent': tParent, 'order': orderAfter(tParent, targetId)};
    }
  }

  /// Tab: vira o último filho do irmão anterior (na ordem de exibição).
  Map<String, String>? planIndent(String id) {
    final parent = replica[id]?.str('parent') ?? '';
    final sibs = displayChildren(parent);
    final idx = sibs.indexWhere((e) => e.id == id);
    if (idx <= 0) return null;
    final newParent = sibs[idx - 1].id;
    return {'parent': newParent, 'order': orderAtEnd(newParent)};
  }

  /// Shift+Tab: vira o irmão seguinte ao pai atual; os irmãos que vinham
  /// depois dele passam a ser seus filhos (como no Notion).
  Map<String, Map<String, String>>? planOutdent(String id) {
    final parent = parentOf(id);
    if (parent == null) return null;
    final gp = parent.str('parent') ?? '';
    final plan = <String, Map<String, String>>{
      id: {'parent': gp, 'order': orderAfter(gp, parent.id)},
    };
    final sibs = displayChildren(parent.id);
    final idx = sibs.indexWhere((e) => e.id == id);
    var last = children(id).isEmpty ? null : children(id).last.str('order');
    for (final s in sibs.skip(idx + 1)) {
      last = keyAfter(last);
      plan[s.id] = {'parent': id, 'order': last};
    }
    return plan;
  }

  /// Texto puro de toda a nota (inclui toggles fechados e células de tabelas).
  String plainText() {
    final sb = StringBuffer();
    for (final f in flatten(respectCollapsed: false)) {
      final t = blockPlainText(f.block);
      if (t.isNotEmpty) sb.writeln(t);
    }
    return sb.toString();
  }

  static String blockPlainText(Entity b) {
    if (b['type'] == BlockType.table) {
      final t = b['table'];
      if (t is Map && t['cells'] is List) {
        return (t['cells'] as List)
            .map((row) => (row as List).map((c) => runsToPlain(c)).join(' | '))
            .join('\n');
      }
      return '';
    }
    return runsToPlain(b['text']);
  }
}

/// Texto rico armazenado como lista de trechos: [{"x": "texto", "a": {...}}].
String runsToPlain(Object? runs) {
  if (runs is String) return runs;
  if (runs is! List) return '';
  return runs.map((r) => (r as Map)['x'] ?? '').join();
}
