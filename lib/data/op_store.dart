import 'dart:convert';

import '../core/op.dart';

class VersionEntry {
  final int id;
  final String noteId;
  final int timestamp;
  final String snapshot;
  VersionEntry(this.id, this.noteId, this.timestamp, this.snapshot);
}

/// Persistência do log de operações e do histórico de versões.
abstract class OpStore {
  /// Retorna (rowid máximo, operações com rowid > [afterRow]).
  Future<(int, List<Op>)> loadSince(int afterRow);
  Future<void> append(List<Op> ops);
  Future<void> saveVersion(String noteId, int timestamp, String snapshot);
  Future<List<VersionEntry>> versions(String noteId);
  Future<void> close();
}

class MemoryOpStore implements OpStore {
  final List<String> _rows = [];
  final List<VersionEntry> _versions = [];

  @override
  Future<(int, List<Op>)> loadSince(int afterRow) async {
    final ops = _rows
        .skip(afterRow)
        .map((r) => Op.fromJson(jsonDecode(r) as Map<String, Object?>))
        .toList();
    return (_rows.length, ops);
  }

  @override
  Future<void> append(List<Op> ops) async {
    _rows.addAll(ops.map((o) => jsonEncode(o.toJson())));
  }

  @override
  Future<void> saveVersion(String noteId, int timestamp, String snapshot) async {
    _versions.add(VersionEntry(_versions.length + 1, noteId, timestamp, snapshot));
  }

  @override
  Future<List<VersionEntry>> versions(String noteId) async =>
      _versions.where((v) => v.noteId == noteId).toList().reversed.toList();

  @override
  Future<void> close() async {}
}
