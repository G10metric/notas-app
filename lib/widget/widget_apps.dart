import 'package:flutter/material.dart';

import '../services.dart';
import '../ui/color_picker.dart';
import '../ui/editor/note_editor.dart';
import 'widget_bridge.dart';

Widget _themed(Widget home) {
  final theme = AppServices.instance.theme;
  return ListenableBuilder(
    listenable: theme,
    builder: (_, __) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme.build(Brightness.light),
      darkTheme: theme.build(Brightness.dark),
      themeMode: theme.mode,
      color: Colors.transparent,
      home: home,
    ),
  );
}

/// Janela de edição rápida aberta pelo widget, sobreposta à tela inicial.
class QuickEditApp extends StatelessWidget {
  final String noteId;
  const QuickEditApp({super.key, required this.noteId});

  @override
  Widget build(BuildContext context) => _themed(_QuickEdit(noteId: noteId));
}

class _QuickEdit extends StatefulWidget {
  final String noteId;
  const _QuickEdit({required this.noteId});
  @override
  State<_QuickEdit> createState() => _QuickEditState();
}

class _QuickEditState extends State<_QuickEdit> {
  final editorKey = GlobalKey<NoteEditorState>();
  bool saving = false;

  Future<void> _close() async {
    if (saving) return;
    saving = true;
    editorKey.currentState?.flushAll();
    final services = AppServices.instance;
    await services.repo.flush();
    await services.repo.saveVersionIfChanged(widget.noteId);
    await WidgetSync(services.repo).update();
    await WidgetBridge.finish();
  }

  @override
  Widget build(BuildContext context) {
    final exists = AppServices.instance.repo.replica[widget.noteId] != null;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) => _close(),
      child: Scaffold(
        backgroundColor: Colors.black38,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Material(
                elevation: 12,
                borderRadius: BorderRadius.circular(18),
                clipBehavior: Clip.antiAlias,
                color: Theme.of(context).scaffoldBackgroundColor,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Row(children: [
                      const SizedBox(width: 16),
                      Text('Edição rápida', style: Theme.of(context).textTheme.titleMedium),
                      const Spacer(),
                      TextButton(onPressed: _close, child: const Text('Salvar')),
                    ]),
                    const Divider(height: 1),
                    Flexible(
                      child: exists
                          ? SizedBox(height: 520, child: NoteEditor(key: editorKey, noteId: widget.noteId))
                          : const Padding(padding: EdgeInsets.all(24), child: Text('Nota não encontrada.')),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Configuração do widget: nota exibida, cores e transparência.
class WidgetConfigApp extends StatelessWidget {
  final int widgetId;
  const WidgetConfigApp({super.key, required this.widgetId});

  @override
  Widget build(BuildContext context) => _themed(_WidgetConfigPage(widgetId: widgetId));
}

class _WidgetConfigPage extends StatefulWidget {
  final int widgetId;
  const _WidgetConfigPage({required this.widgetId});
  @override
  State<_WidgetConfigPage> createState() => _WidgetConfigPageState();
}

class _WidgetConfigPageState extends State<_WidgetConfigPage> {
  String? note;
  Color text = const Color(0xFF1C1C1E);
  Color bg = const Color(0xFFFFFFFF);
  double alpha = 0.9;

  @override
  void initState() {
    super.initState();
    WidgetBridge.configs().then((list) {
      for (final c in list) {
        if (c.widgetId == widget.widgetId) {
          setState(() {
            note = c.note;
            text = Color(c.textColor);
            bg = Color(c.bgColor);
            alpha = c.alpha;
          });
        }
      }
    });
  }

  Future<void> _save() async {
    if (note == null) return;
    await WidgetBridge.saveConfig(WidgetConfig(widget.widgetId, note!, text.value, bg.value, alpha));
    await WidgetSync(AppServices.instance.repo).update();
    await WidgetBridge.finish(ok: true);
  }

  @override
  Widget build(BuildContext context) {
    final notes = AppServices.instance.repo.notes();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Configurar widget'),
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => WidgetBridge.finish(ok: false)),
        actions: [TextButton(onPressed: note == null ? null : _save, child: const Text('Salvar'))],
      ),
      body: ListView(children: [
        Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: bg.withValues(alpha: alpha),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.black12),
          ),
          child: Text(
            note == null ? 'Escolha uma nota abaixo' : notes.where((n) => n.id == note).map((n) => n.title).firstOrNull ?? '',
            style: TextStyle(color: text, fontWeight: FontWeight.w600),
          ),
        ),
        ListTile(
          title: const Text('Cor do texto'),
          trailing: CircleAvatar(backgroundColor: text, radius: 12),
          onTap: () async {
            final c = await pickColor(context, title: 'Cor do texto', allowDefault: false);
            if (c?.color != null) setState(() => text = c!.color!);
          },
        ),
        ListTile(
          title: const Text('Cor do fundo'),
          trailing: CircleAvatar(backgroundColor: bg, radius: 12),
          onTap: () async {
            final c = await pickColor(context, title: 'Cor do fundo', allowDefault: false);
            if (c?.color != null) setState(() => bg = c!.color!);
          },
        ),
        ListTile(
          title: Text('Opacidade do fundo: ${(alpha * 100).round()}%'),
          subtitle: Slider(value: alpha, divisions: 20, onChanged: (v) => setState(() => alpha = v)),
        ),
        const Divider(),
        const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 4), child: Text('Nota exibida')),
        for (final n in notes)
          ListTile(
            leading: Icon(note == n.id ? Icons.radio_button_checked : Icons.radio_button_unchecked),
            title: Text(n.title),
            subtitle: Text(n.snippet, maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () => setState(() => note = n.id),
          ),
      ]),
    );
  }
}
