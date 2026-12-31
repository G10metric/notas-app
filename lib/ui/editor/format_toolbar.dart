import 'package:flutter/material.dart';

import '../../core/tree.dart';
import '../color_picker.dart';
import '../theme.dart';
import 'block_menu.dart';
import 'note_editor.dart';
import 'rich_text_controller.dart';

const sizeChoices = [12.0, 14.0, 16.0, 18.0, 20.0, 24.0, 28.0, 32.0, 40.0];

/// Barra de formatação: age sobre o campo de texto em foco (bloco ou célula).
class FormatToolbar extends StatelessWidget {
  final NoteEditorState editor;
  const FormatToolbar({super.key, required this.editor});

  @override
  Widget build(BuildContext context) {
    final colors = context.notesColors;
    return TextFieldTapRegion(
      child: Container(
        height: 44,
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: Theme.of(context).dividerColor)),
        ),
        child: ValueListenableBuilder<RichTextController?>(
          valueListenable: editor.active,
          builder: (context, ctrl, _) {
            return ListenableBuilder(
              listenable: ctrl ?? editor.active,
              builder: (context, _) {
                final a = ctrl?.attrsAtSelection() ?? const {};
                Widget toggle(String key, IconData icon, String tip) => IconButton(
                      tooltip: tip,
                      isSelected: a[key] == true,
                      selectedIcon: Icon(icon, color: colors.accent),
                      icon: Icon(icon, size: 20),
                      onPressed: ctrl == null ? null : () => ctrl.toggle(key),
                    );
                final blockId = editor.activeBlock;
                return ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  children: [
                    Builder(builder: (ctx) => IconButton(
                          tooltip: 'Inserir bloco',
                          icon: const Icon(Icons.add_box_outlined, size: 20),
                          onPressed: blockId == null
                              ? null
                              : () async {
                                  final box = ctx.findRenderObject() as RenderBox;
                                  final t = await showBlockMenu(ctx, box.localToGlobal(Offset(0, box.size.height)));
                                  if (t != null) await editor.applyBlockChoice(blockId, t);
                                },
                        )),
                    Builder(builder: (ctx) => TextButton.icon(
                          icon: const Icon(Icons.text_format, size: 18),
                          label: Text(blockLabels[editor.repo.replica[blockId ?? '']?['type'] ?? 'text']?.$1 ?? 'Texto'),
                          onPressed: blockId == null
                              ? null
                              : () async {
                                  final box = ctx.findRenderObject() as RenderBox;
                                  final t = await showBlockMenu(ctx, box.localToGlobal(Offset(0, box.size.height)));
                                  if (t == null) return;
                                  if (BlockType.textual.contains(t)) {
                                    editor.setType(blockId, t);
                                  } else {
                                    await editor.applyBlockChoice(blockId, t);
                                  }
                                },
                        )),
                    _sep(context),
                    toggle('b', Icons.format_bold, 'Negrito (⌘B)'),
                    toggle('i', Icons.format_italic, 'Itálico (⌘I)'),
                    toggle('u', Icons.format_underline, 'Sublinhado (⌘U)'),
                    toggle('s', Icons.format_strikethrough, 'Tachado (⌘⇧X)'),
                    _sep(context),
                    PopupMenuButton<String>(
                      tooltip: 'Fonte',
                      enabled: ctrl != null,
                      icon: const Icon(Icons.font_download_outlined, size: 20),
                      onSelected: (f) => ctrl?.setAttr('f', f.isEmpty ? null : f),
                      itemBuilder: (_) => [
                        for (final e in fontChoices.entries)
                          PopupMenuItem(
                            value: e.key,
                            child: Text(e.value, style: applyAttrs(const TextStyle(), {'f': e.key})),
                          ),
                      ],
                    ),
                    PopupMenuButton<double>(
                      tooltip: 'Tamanho',
                      enabled: ctrl != null,
                      icon: const Icon(Icons.format_size, size: 20),
                      onSelected: (z) => ctrl?.setAttr('z', z == 0 ? null : z),
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 0, child: Text('Padrão')),
                        for (final s in sizeChoices) PopupMenuItem(value: s, child: Text('${s.toInt()} pt')),
                      ],
                    ),
                    IconButton(
                      tooltip: 'Cor do texto',
                      icon: Icon(Icons.format_color_text, size: 20,
                          color: a['c'] is int ? Color(a['c'] as int) : null),
                      onPressed: ctrl == null
                          ? null
                          : () async {
                              final c = await pickColor(context, title: 'Cor do texto');
                              if (c != null) ctrl.setAttr('c', c.color?.value);
                            },
                    ),
                    IconButton(
                      tooltip: 'Destaque',
                      icon: Icon(Icons.format_color_fill, size: 20,
                          color: a['h'] is int ? Color(a['h'] as int) : null),
                      onPressed: ctrl == null
                          ? null
                          : () async {
                              final c = await pickColor(context, title: 'Cor de destaque');
                              if (c != null) ctrl.setAttr('h', c.color?.withValues(alpha: 0.55).value);
                            },
                    ),
                    _sep(context),
                    for (final (al, icon) in [
                      ('left', Icons.format_align_left),
                      ('center', Icons.format_align_center),
                      ('right', Icons.format_align_right),
                      ('justify', Icons.format_align_justify),
                    ])
                      IconButton(
                        tooltip: 'Alinhamento',
                        isSelected: (editor.repo.replica[blockId ?? '']?['align'] ?? 'left') == al,
                        selectedIcon: Icon(icon, color: colors.accent, size: 20),
                        icon: Icon(icon, size: 20),
                        onPressed: blockId == null ? null : () => editor.repo.set(blockId, 'align', al),
                      ),
                    _sep(context),
                    IconButton(
                      tooltip: 'Recuar (Shift+Tab)',
                      icon: const Icon(Icons.format_indent_decrease, size: 20),
                      onPressed: blockId == null ? null : () => editor.outdent(blockId),
                    ),
                    IconButton(
                      tooltip: 'Avançar (Tab)',
                      icon: const Icon(Icons.format_indent_increase, size: 20),
                      onPressed: blockId == null ? null : () => editor.indent(blockId),
                    ),
                    IconButton(
                      tooltip: 'Excluir bloco',
                      icon: const Icon(Icons.delete_outline, size: 20),
                      onPressed: blockId == null ? null : () => editor.deleteBlock(blockId),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _sep(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: VerticalDivider(width: 1, color: Theme.of(context).dividerColor),
      );
}
