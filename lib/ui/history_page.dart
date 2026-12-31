import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/tree.dart';
import '../data/op_store.dart';
import '../services.dart';
import 'sync_indicator.dart';

class HistoryPage extends StatefulWidget {
  final String noteId;
  const HistoryPage({super.key, required this.noteId});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  List<VersionEntry> versions = [];
  VersionEntry? selected;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = AppServices.instance.repo;
    await repo.saveVersionIfChanged(widget.noteId);
    final v = await repo.versions(widget.noteId);
    if (mounted) setState(() => versions = v);
  }

  /// Pré-visualização em texto com recuos e marcadores.
  static List<Widget> preview(BuildContext context, String snapshot) {
    final blocks = (jsonDecode(snapshot) as List).cast<Map<String, Object?>>();
    final depth = <String, int>{};
    final out = <Widget>[];
    for (final b in blocks) {
      final parent = b['parent'] as String? ?? '';
      final d = parent.isEmpty ? 0 : (depth[parent] ?? 0) + 1;
      depth[b['id'] as String] = d;
      final type = b['type'] as String? ?? 'text';
      final text = type == BlockType.table
          ? '[Tabela]'
          : BlockType.media.contains(type)
              ? '[${type == 'video' ? 'Vídeo' : 'Imagem'}]'
              : runsToPlain(b['text']);
      final prefix = switch (type) {
        BlockType.todo => b['checked'] == true ? '☑ ' : '☐ ',
        BlockType.bullet => '• ',
        BlockType.numbered => '# ',
        BlockType.toggle => '▸ ',
        _ => '',
      };
      final style = switch (type) {
        BlockType.h1 => Theme.of(context).textTheme.titleLarge,
        BlockType.h2 || BlockType.h3 => Theme.of(context).textTheme.titleMedium,
        _ => Theme.of(context).textTheme.bodyMedium,
      };
      out.add(Padding(
        padding: EdgeInsets.only(left: d * 20.0, bottom: 4),
        child: Text('$prefix$text', style: style),
      ));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 700;
    final list = ListView(
      children: [
        for (final v in versions)
          ListTile(
            selected: selected?.id == v.id,
            title: Text(formatTime(DateTime.fromMillisecondsSinceEpoch(v.timestamp))),
            onTap: () {
              setState(() => selected = v);
              if (!wide) _showPreview(v);
            },
          ),
        if (versions.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Nenhuma versão salva ainda.')),
      ],
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Histórico de versões')),
      body: wide
          ? Row(children: [
              SizedBox(width: 260, child: list),
              const VerticalDivider(width: 1),
              Expanded(child: selected == null ? const Center(child: Text('Escolha uma versão')) : _previewPane(selected!)),
            ])
          : list,
    );
  }

  Widget _previewPane(VersionEntry v) => Column(children: [
        Expanded(child: ListView(padding: const EdgeInsets.all(24), children: preview(context, v.snapshot))),
        Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            onPressed: () => _restore(v),
            icon: const Icon(Icons.restore),
            label: const Text('Restaurar esta versão'),
          ),
        ),
      ]);

  void _showPreview(VersionEntry v) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(title: const Text('Versão')), body: _previewPane(v))),
    );
  }

  Future<void> _restore(VersionEntry v) async {
    await AppServices.instance.repo.restoreVersion(widget.noteId, v);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final self = ModalRoute.of(context);
    Navigator.of(context)
      ..popUntil((r) => r == self)
      ..pop();
    messenger.showSnackBar(const SnackBar(content: Text('Versão restaurada')));
  }
}
