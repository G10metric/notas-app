import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../core/tree.dart';
import '../data/repository.dart';

class WidgetConfig {
  final int widgetId;
  final String note;
  final int textColor;
  final int bgColor;
  final double alpha;
  WidgetConfig(this.widgetId, this.note, this.textColor, this.bgColor, this.alpha);

  Map<String, Object?> toJson() =>
      {'widgetId': widgetId, 'note': note, 'text': textColor, 'bg': bgColor, 'alpha': alpha};

  factory WidgetConfig.fromJson(Map j) => WidgetConfig(j['widgetId'] as int, j['note'] as String? ?? '',
      j['text'] as int? ?? 0xFF000000, j['bg'] as int? ?? 0xFFFFFFFF, (j['alpha'] as num?)?.toDouble() ?? 1);
}

/// Conteúdo exibido pelo widget: linhas achatadas com formatação básica.
/// O lado nativo cifra este JSON com uma chave AES do Android Keystore antes
/// de gravá-lo; nada fica em texto aberto no disco.
Map<String, Object?> buildWidgetSnapshot(NoteTree tree, String title) {
  final rows = <Map<String, Object?>>[];
  for (final f in tree.flatten()) {
    final b = f.block;
    final type = f.type;
    List<Map<String, Object?>> runs;
    if (type == BlockType.table) {
      runs = [{'x': NoteTree.blockPlainText(b).replaceAll('\n', '  ·  ')}];
    } else if (BlockType.media.contains(type)) {
      runs = [{'x': type == BlockType.video ? '▶ Vídeo' : '🖼 Imagem', 'a': {'i': true}}];
    } else {
      runs = [
        for (final r in (b['text'] as List? ?? const []))
          {
            'x': (r as Map)['x'],
            if (r['a'] is Map)
              'a': {
                for (final k in const ['b', 'i', 'u', 's', 'c'])
                  if ((r['a'] as Map)[k] != null) k: (r['a'] as Map)[k],
              },
          }
      ];
    }
    rows.add({
      'id': b.id,
      'k': type,
      'd': f.depth,
      'n': f.number,
      'p': b.str('parent') ?? '',
      'c': b['checked'] == true,
      'o': b['collapsed'] == false,
      'r': runs,
    });
  }
  return {'title': title, 'rows': rows};
}

class WidgetBridge {
  static const _ch = MethodChannel('notas/widget');
  static bool get supported => Platform.isAndroid;

  static Future<List<WidgetConfig>> configs() async {
    if (!supported) return [];
    final raw = await _ch.invokeMethod<String>('configs') ?? '[]';
    return (jsonDecode(raw) as List).map((e) => WidgetConfig.fromJson(e as Map)).toList();
  }

  static Future<void> saveConfig(WidgetConfig c) =>
      _ch.invokeMethod('saveConfig', jsonEncode(c.toJson()));

  static Future<void> writeSnapshot(String note, Map<String, Object?> snap) =>
      _ch.invokeMethod('writeSnapshot', {'note': note, 'json': jsonEncode(snap)});

  static Future<void> refresh() => _ch.invokeMethod('refresh');

  static Future<List<Map>> takeQueue() async {
    if (!supported) return [];
    final raw = await _ch.invokeMethod<String>('takeQueue') ?? '[]';
    return (jsonDecode(raw) as List).cast<Map>();
  }

  static Future<Map> launchArgs() async =>
      jsonDecode(await _ch.invokeMethod<String>('launchArgs') ?? '{}') as Map;

  static Future<void> finish({bool ok = true}) => _ch.invokeMethod('finish', ok);
}

/// Mantém os widgets atualizados quando a nota muda (no app ou por sincronização).
class WidgetSync {
  final NotesRepository repo;
  Timer? _debounce;
  WidgetSync(this.repo);

  void attach() {
    if (!WidgetBridge.supported) return;
    repo.addListener(() {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 800), update);
    });
  }

  Future<void> update() async {
    if (!WidgetBridge.supported) return;
    try {
      final configs = await WidgetBridge.configs();
      final titles = {for (final n in repo.allNotes()) n.id: n.title};
      for (final note in configs.map((c) => c.note).toSet()) {
        if (repo.replica[note] == null) continue;
        await WidgetBridge.writeSnapshot(note, buildWidgetSnapshot(repo.tree(note), titles[note] ?? 'Nota'));
      }
      await WidgetBridge.refresh();
    } catch (_) {}
  }

  /// Aplica as marcações de to-do feitas diretamente no widget.
  Future<void> ingestQueue() async {
    try {
      final q = await WidgetBridge.takeQueue();
      if (q.isEmpty) return;
      repo.batch((s) {
        for (final e in q) {
          final id = e['block'] as String;
          if (repo.replica[id] != null) s(id, 'checked', e['checked'] == true);
        }
      });
      await update();
    } catch (_) {}
  }
}
