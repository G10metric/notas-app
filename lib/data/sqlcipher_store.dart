import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import '../core/op.dart';
import 'op_store.dart';

/// Banco SQLCipher (AES-256). A senha vem do Keychain/Keystore.
class SqlCipherOpStore implements OpStore {
  final Database _db;
  SqlCipherOpStore._(this._db);

  static Future<SqlCipherOpStore> open(String password) async {
    final dir = await getApplicationSupportDirectory();
    final db = await openDatabase(
      p.join(dir.path, 'notas.db'),
      password: password,
      version: 1,
      onConfigure: (db) async {
        // Arquivos temporários do SQLite ficam em memória, nunca em disco.
        await db.rawQuery('PRAGMA temp_store = MEMORY');
      },
      onCreate: (db, _) async {
        await db.execute(
            'CREATE TABLE ops (row INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT UNIQUE, data TEXT NOT NULL)');
        await db.execute(
            'CREATE TABLE versions (id INTEGER PRIMARY KEY AUTOINCREMENT, note TEXT, ts INTEGER, snapshot TEXT)');
        await db.execute('CREATE INDEX versions_note ON versions(note)');
      },
    );
    return SqlCipherOpStore._(db);
  }

  @override
  Future<(int, List<Op>)> loadSince(int afterRow) async {
    final rows = await _db.query('ops',
        where: 'row > ?', whereArgs: [afterRow], orderBy: 'row');
    var max = afterRow;
    final ops = <Op>[];
    for (final r in rows) {
      max = r['row'] as int;
      ops.add(Op.fromJson(jsonDecode(r['data'] as String) as Map<String, Object?>));
    }
    return (max, ops);
  }

  @override
  Future<void> append(List<Op> ops) async {
    if (ops.isEmpty) return;
    final batch = _db.batch();
    for (final o in ops) {
      batch.insert('ops', {'id': o.id, 'data': jsonEncode(o.toJson())},
          conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await batch.commit(noResult: true);
  }

  @override
  Future<void> saveVersion(String noteId, int timestamp, String snapshot) async {
    await _db.insert('versions', {'note': noteId, 'ts': timestamp, 'snapshot': snapshot});
  }

  @override
  Future<List<VersionEntry>> versions(String noteId) async {
    final rows = await _db.query('versions',
        where: 'note = ?', whereArgs: [noteId], orderBy: 'ts DESC', limit: 200);
    return rows
        .map((r) => VersionEntry(r['id'] as int, r['note'] as String,
            r['ts'] as int, r['snapshot'] as String))
        .toList();
  }

  @override
  Future<void> close() => _db.close();
}
