import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/crdt.dart';
import '../core/fractional_index.dart';
import '../core/op.dart';
import '../core/tree.dart';
import 'op_store.dart';
import 'secrets.dart';

class NoteSummary {
  final String id;
  final String title;
  final String snippet;
  final String folder;
  final bool pinned;
  final String pinOrder;
  final int updated;
  final String plain;
  NoteSummary(this.id, this.title, this.snippet, this.folder, this.pinned,
      this.pinOrder, this.updated, this.plain);
}

class FolderInfo {
  final String id;
  final String name;
  final String order;
  final bool pinned;
  FolderInfo(this.id, this.name, this.order, {this.pinned = false});
}

String newId(String prefix) => '${prefix}_${Secrets.randomB64(9)}';

/// Um campo alterado e o valor que ele tinha antes (para desfazer).
class _FieldUndo {
  final String entity;
  final String field;
  final Object? value;
  _FieldUndo(this.entity, this.field, this.value);
}

/// Fachada sobre a réplica CRDT + persistência. Toda alteração vira operação.
class NotesRepository extends ChangeNotifier {
  final OpStore store;
  final Replica replica;
  int _lastRow = 0;
  Future<void> _writeChain = Future.value();
  final _localOps = StreamController<List<Op>>.broadcast();

  // Histórico de desfazer/refazer (ações locais do usuário).
  final List<List<_FieldUndo>> _undoStack = [];
  final List<List<_FieldUndo>> _redoStack = [];
  bool _applyingHistory = false;
  String? _coalesceKey;
  int _coalesceAt = 0;
  int historySeq = 0;

  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  NotesRepository._(this.store, this.replica);

  static Future<NotesRepository> open(OpStore store, String nodeId) async {
    final repo = NotesRepository._(store, Replica(nodeId));
    final (row, ops) = await store.loadSince(0);
    repo._lastRow = row;
    repo.replica.load(ops);
    return repo;
  }

  /// Emite lotes de operações geradas localmente (usado pela sincronização).
  Stream<List<Op>> get localOps => _localOps.stream;

  void _commit(List<Op> ops) {
    if (ops.isEmpty) return;
    _writeChain = _writeChain.then((_) => store.append(ops));
    _localOps.add(ops);
    _invalidate();
    notifyListeners();
  }

  Future<void> flush() => _writeChain;

  void _invalidate() {
    _summaries = null;
    _trees.clear();
  }

  /// Aplica várias alterações como um lote.
  void batch(void Function(void Function(String, String, Object?) set) fn) {
    final ops = <Op>[];
    final undo = <_FieldUndo>[];
    fn((e, f, v) {
      if (!_applyingHistory) undo.add(_FieldUndo(e, f, replica[e]?[f]));
      ops.add(replica.set(e, f, v));
    });
    _commit(ops);
    if (!_applyingHistory && undo.isNotEmpty) _recordUndo(undo);
  }

  void _recordUndo(List<_FieldUndo> undo) {
    _redoStack.clear();
    // Agrupa digitação contínua no mesmo campo de texto num único passo.
    final now = DateTime.now().millisecondsSinceEpoch;
    if (undo.length == 1 && undo.first.field == 'text') {
      final key = '${undo.first.entity}:text';
      if (_undoStack.isNotEmpty && _coalesceKey == key && now - _coalesceAt < 1500) {
        _coalesceAt = now;
        return; // mantém o valor anterior (pré-digitação) já registrado
      }
      _coalesceKey = key;
      _coalesceAt = now;
    } else {
      _coalesceKey = null;
    }
    _undoStack.add(undo);
    if (_undoStack.length > 200) _undoStack.removeAt(0);
  }

  List<_FieldUndo> _applyUndoGroup(List<_FieldUndo> group) {
    final inverse = <_FieldUndo>[];
    _applyingHistory = true;
    batch((s) {
      for (final u in group.reversed) {
        inverse.add(_FieldUndo(u.entity, u.field, replica[u.entity]?[u.field]));
        s(u.entity, u.field, u.value);
      }
    });
    _applyingHistory = false;
    return inverse;
  }

  void undo() {
    if (_undoStack.isEmpty) return;
    _coalesceKey = null;
    final group = _undoStack.removeLast();
    _redoStack.add(_applyUndoGroup(group));
    historySeq++;
    notifyListeners();
  }

  void redo() {
    if (_redoStack.isEmpty) return;
    _coalesceKey = null;
    final group = _redoStack.removeLast();
    _undoStack.add(_applyUndoGroup(group));
    historySeq++;
    notifyListeners();
  }

  void set(String entity, String field, Object? value) =>
      batch((s) => s(entity, field, value));

  Future<List<Op>> mergeRemote(List<Op> ops) async {
    final fresh = replica.merge(ops);
    if (fresh.isNotEmpty) {
      _writeChain = _writeChain.then((_) => store.append(fresh));
      await _writeChain;
      _invalidate();
      notifyListeners();
    }
    return fresh;
  }

  /// Recarrega operações gravadas por outro processo/engine (ex.: widget).
  Future<void> refreshFromStore() async {
    await _writeChain;
    final (row, ops) = await store.loadSince(_lastRow);
    _lastRow = row;
    final fresh = replica.merge(ops);
    if (fresh.isNotEmpty) {
      _invalidate();
      notifyListeners();
    }
  }

  // ---------- Pastas ----------

  List<FolderInfo> folders() {
    final res = replica.entities.values
        .where((e) => e.id.startsWith('f_') && !e.deleted && e['name'] != null)
        .map((e) => FolderInfo(e.id, e.str('name')!, e.str('order') ?? '',
            pinned: e['pinned'] == true))
        .toList()
      ..sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return a.order.compareTo(b.order);
      });
    return res;
  }

  String createFolder(String name) {
    final id = newId('f');
    final fs = folders();
    batch((s) {
      s(id, 'name', name);
      s(id, 'order', keyAfter(fs.isEmpty ? null : fs.last.order));
    });
    return id;
  }

  void setFolderPinned(String folder, bool pinned) => set(folder, 'pinned', pinned);

  void reorderFolders(List<String> orderedIds) {
    batch((s) {
      String? prev;
      for (final id in orderedIds) {
        prev = keyAfter(prev);
        s(id, 'order', prev);
      }
    });
  }

  // ---------- Notas ----------

  List<NoteSummary>? _summaries;

  Map<String, int> _updatedMap() {
    final updated = <String, int>{};
    for (final e in replica.entities.values) {
      final note = e.id.startsWith('n_') ? e.id : (e.id.startsWith('b_') ? e.str('note') : null);
      if (note == null) continue;
      for (final f in e.fields.values) {
        if (f.hlc.millis > (updated[note] ?? 0)) updated[note] = f.hlc.millis;
      }
    }
    return updated;
  }

  NoteSummary _summaryOf(Entity e, Map<String, int> updated) {
    final tree = this.tree(e.id);
    final plain = tree.plainText();
    final lines = plain.split('\n').where((l) => l.trim().isNotEmpty).toList();
    return NoteSummary(
      e.id,
      lines.isEmpty ? 'Nova nota' : lines.first.trim(),
      lines.length > 1 ? lines[1].trim() : '',
      e.str('folder') ?? '',
      e['pinned'] == true,
      e.str('pinOrder') ?? '',
      updated[e.id] ?? 0,
      plain,
    );
  }

  List<NoteSummary> allNotes() {
    if (_summaries != null) return _summaries!;
    final updated = _updatedMap();
    final res = <NoteSummary>[];
    for (final e in replica.entities.values) {
      if (!e.id.startsWith('n_') || e.deleted || e['created'] == null) continue;
      res.add(_summaryOf(e, updated));
    }
    res.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      if (a.pinned) return a.pinOrder.compareTo(b.pinOrder);
      return b.updated.compareTo(a.updated);
    });
    return _summaries = res;
  }

  /// Notas na lixeira: marcadas como excluídas mas ainda não apagadas em definitivo.
  List<NoteSummary> trashedNotes() {
    final updated = _updatedMap();
    final res = <NoteSummary>[];
    for (final e in replica.entities.values) {
      if (!e.id.startsWith('n_') || e['created'] == null) continue;
      if (e['deleted'] != true || e['purged'] == true) continue;
      res.add(_summaryOf(e, updated));
    }
    res.sort((a, b) => b.updated.compareTo(a.updated));
    return res;
  }

  /// Move a nota para a lixeira (exclusão reversível).
  void trashNote(String note) => set(note, 'deleted', true);

  /// Restaura uma nota da lixeira.
  void restoreNote(String note) => set(note, 'deleted', false);

  /// Apaga em definitivo (não aparece mais em lugar nenhum).
  void purgeNote(String note) => batch((s) {
        s(note, 'deleted', true);
        s(note, 'purged', true);
      });

  /// Esvazia a lixeira apagando tudo em definitivo.
  void emptyTrash() {
    final ids = trashedNotes().map((n) => n.id).toList();
    batch((s) {
      for (final id in ids) {
        s(id, 'deleted', true);
        s(id, 'purged', true);
      }
    });
  }

  /// [folder]: null = todas. Busca percorre todo o conteúdo (toggles e tabelas).
  List<NoteSummary> notes({String? folder, String query = ''}) {
    final q = query.trim().toLowerCase();
    final validFolders = folders().map((f) => f.id).toSet();
    return allNotes().where((n) {
      if (folder != null) {
        final nf = validFolders.contains(n.folder) ? n.folder : '';
        if (nf != folder) return false;
      }
      return q.isEmpty || n.plain.toLowerCase().contains(q);
    }).toList();
  }

  String createNote({String folder = ''}) {
    final id = newId('n');
    final b = newId('b');
    batch((s) {
      s(id, 'created', DateTime.now().millisecondsSinceEpoch);
      s(id, 'folder', folder);
      s(b, 'note', id);
      s(b, 'parent', '');
      s(b, 'order', keyAfter(null));
      s(b, 'type', BlockType.h1);
      s(b, 'text', <Object>[]);
    });
    return id;
  }

  void setPinned(String note, bool pinned) {
    final pinnedNotes = allNotes().where((n) => n.pinned).toList();
    batch((s) {
      s(note, 'pinned', pinned);
      if (pinned) {
        s(note, 'pinOrder', keyAfter(pinnedNotes.isEmpty ? null : pinnedNotes.last.pinOrder));
      }
    });
  }

  void reorderPinned(List<String> orderedIds) {
    batch((s) {
      String? prev;
      for (final id in orderedIds) {
        prev = keyAfter(prev);
        s(id, 'pinOrder', prev);
      }
    });
  }

  // ---------- Blocos ----------

  final Map<String, NoteTree> _trees = {};
  NoteTree tree(String noteId) => _trees.putIfAbsent(noteId, () => NoteTree(replica, noteId));

  String createBlock(String note, String type,
      {String parent = '', String? afterId, String? beforeId, Map<String, Object?> fields = const {}}) {
    final t = tree(note);
    final order = beforeId != null
        ? t.orderBefore(parent, beforeId)
        : (afterId != null ? t.orderAfter(parent, afterId) : t.orderAtEnd(parent));
    final id = newId('b');
    batch((s) {
      s(id, 'note', note);
      s(id, 'parent', parent);
      s(id, 'order', order);
      s(id, 'type', type);
      if (type == BlockType.toggle) s(id, 'collapsed', false);
      fields.forEach((k, v) => s(id, k, v));
    });
    return id;
  }

  void deleteBlock(String id) => set(id, 'deleted', true);

  void deleteBlocks(Iterable<String> ids) => batch((s) {
        for (final id in ids) {
          s(id, 'deleted', true);
        }
      });

  void setTypeMany(Iterable<String> ids, String type) => batch((s) {
        for (final id in ids) {
          s(id, 'type', type);
          if (type == BlockType.toggle) s(id, 'collapsed', false);
        }
      });

  bool moveBlock(String note, String id, String target, DropPosition pos) {
    final plan = tree(note).planMove(id, target, pos);
    if (plan == null) return false;
    batch((s) => plan.forEach((k, v) => s(id, k, v)));
    return true;
  }

  /// Move vários blocos de uma vez, mantendo a ordem relativa.
  bool moveBlocks(String note, List<String> ids, String target, DropPosition pos) {
    if (ids.contains(target)) return false;
    var curTarget = target;
    var curPos = pos;
    var moved = false;
    for (final id in ids) {
      if (moveBlock(note, id, curTarget, curPos)) {
        curTarget = id;
        curPos = DropPosition.after;
        moved = true;
      }
    }
    return moved;
  }

  bool indent(String note, String id) {
    final plan = tree(note).planIndent(id);
    if (plan == null) return false;
    batch((s) => plan.forEach((k, v) => s(id, k, v)));
    return true;
  }

  bool outdent(String note, String id) {
    final plan = tree(note).planOutdent(id);
    if (plan == null) return false;
    batch((s) => plan.forEach((block, fields) => fields.forEach((k, v) => s(block, k, v))));
    return true;
  }

  void toggleTodo(String id) => set(id, 'checked', replica[id]?['checked'] != true);

  // ---------- Histórico de versões ----------

  static const _snapshotFields = [
    'parent', 'order', 'type', 'text', 'checked', 'collapsed', 'align',
    'table', 'media', 'width', 'aspect'
  ];

  String snapshot(String note) {
    final blocks = <Map<String, Object?>>[];
    final t = tree(note);
    for (final f in t.flatten(respectCollapsed: false)) {
      blocks.add({
        'id': f.id,
        for (final k in _snapshotFields)
          if (f.block[k] != null) k: f.block[k],
      });
    }
    return jsonEncode(blocks);
  }

  final Map<String, String> _lastSaved = {};

  Future<void> saveVersionIfChanged(String note) async {
    if (replica[note] == null) return;
    final snap = snapshot(note);
    if (_lastSaved[note] == snap) return;
    final existing = await store.versions(note);
    if (existing.isNotEmpty && existing.first.snapshot == snap) {
      _lastSaved[note] = snap;
      return;
    }
    _lastSaved[note] = snap;
    await store.saveVersion(note, DateTime.now().millisecondsSinceEpoch, snap);
  }

  Future<List<VersionEntry>> versions(String note) => store.versions(note);

  /// Restaura gerando novas operações (assim a restauração também sincroniza).
  Future<void> restoreVersion(String note, VersionEntry v) async {
    await saveVersionIfChanged(note);
    final blocks = (jsonDecode(v.snapshot) as List).cast<Map<String, Object?>>();
    final keep = blocks.map((b) => b['id'] as String).toSet();
    final current = tree(note).flatten(respectCollapsed: false).map((f) => f.id);
    batch((s) {
      for (final id in current) {
        if (!keep.contains(id)) s(id, 'deleted', true);
      }
      for (final b in blocks) {
        final id = b['id'] as String;
        final e = replica[id];
        s(id, 'note', note);
        if (e?.deleted == true) s(id, 'deleted', false);
        for (final k in _snapshotFields) {
          if (b.containsKey(k) && jsonEncode(e?[k]) != jsonEncode(b[k])) s(id, k, b[k]);
        }
      }
    });
  }

  @override
  void dispose() {
    _localOps.close();
    super.dispose();
  }
}
