import 'package:flutter/material.dart';

import '../../core/tree.dart';

const blockLabels = {
  BlockType.text: ('Texto', Icons.notes),
  BlockType.h1: ('Título 1', Icons.title),
  BlockType.h2: ('Título 2', Icons.text_fields),
  BlockType.h3: ('Título 3', Icons.short_text),
  BlockType.bullet: ('Lista com marcadores', Icons.format_list_bulleted),
  BlockType.numbered: ('Lista numerada', Icons.format_list_numbered),
  BlockType.todo: ('To-do', Icons.check_box_outlined),
  BlockType.toggle: ('Toggle', Icons.arrow_right),
  BlockType.image: ('Imagem', Icons.image_outlined),
  BlockType.gif: ('GIF', Icons.gif_box_outlined),
  BlockType.video: ('Vídeo', Icons.movie_outlined),
  BlockType.table: ('Tabela', Icons.table_chart_outlined),
};

Future<String?> showBlockMenu(BuildContext context, Offset globalPos, {String filter = ''}) {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final local = overlay.globalToLocal(globalPos);
  final f = filter.toLowerCase();
  final entries = blockLabels.entries
      .where((e) => f.isEmpty || e.value.$1.toLowerCase().contains(f))
      .toList();
  return showMenu<String>(
    context: context,
    position: RelativeRect.fromLTRB(local.dx, local.dy, overlay.size.width - local.dx, 0),
    items: [
      for (final e in entries)
        PopupMenuItem(
          value: e.key,
          height: 38,
          child: Row(children: [
            Icon(e.value.$2, size: 18),
            const SizedBox(width: 10),
            Text(e.value.$1),
          ]),
        ),
    ],
  );
}
