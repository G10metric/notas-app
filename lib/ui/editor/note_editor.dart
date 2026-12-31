import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/crdt.dart';
import '../../core/tree.dart';
import '../../data/repository.dart';
import '../../services.dart';
import '../theme.dart';
import 'block_menu.dart';
import 'format_toolbar.dart';
import 'media_block.dart';
import 'rich_text_controller.dart';
import 'table_block.dart';

bool get isDesktop => !kIsWeb && (Platform.isMacOS || Platform.isLinux || Platform.isWindows);

const _listTypes = {BlockType.bullet, BlockType.numbered, BlockType.todo, BlockType.toggle};

TextStyle blockTextStyle(BuildContext context, String type) {
  final base = Theme.of(context).textTheme.bodyLarge!.copyWith(
        fontSize: 16,
        height: 1.4,
        color: context.notesColors.text,
      );
  switch (type) {
    case BlockType.h1:
      return base.copyWith(fontSize: 28, fontWeight: FontWeight.w700, height: 1.25);
    case BlockType.h2:
      return base.copyWith(fontSize: 22, fontWeight: FontWeight.w700, height: 1.3);
    case BlockType.h3:
      return base.copyWith(fontSize: 18, fontWeight: FontWeight.w600);
    default:
      return base;
  }
}

TextAlign alignOf(Entity b) => switch (b['align']) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      'justify' => TextAlign.justify,
      _ => TextAlign.left,
    };

/// Editor de uma nota: lista achatada de blocos aninháveis e arrastáveis.
class NoteEditor extends StatefulWidget {
  final String noteId;
  final bool showToolbar;
  const NoteEditor({super.key, required this.noteId, this.showToolbar = true});

  @override
  State<NoteEditor> createState() => NoteEditorState();
}

class NoteEditorState extends State<NoteEditor> {
  NotesRepository get repo => AppServices.instance.repo;
  final Map<String, RichTextController> _ctrls = {};
  final Map<String, FocusNode> _focus = {};
  final Map<String, Timer> _saveTimers = {};
  final Map<String, String> _lastSaved = {};
  final scroll = ScrollController();
  final active = ValueNotifier<RichTextController?>(null);
  String? activeBlock;
  String? dropTarget;
  DropPosition? dropPos;
  String? dragging;
  (String, int)? _pendingFocus;
  Timer? _versionTimer;
  List<FlatBlock> _flat = [];

  String get noteId => widget.noteId;
  NoteTree get tree => repo.tree(noteId);

  @override
  void initState() {
    super.initState();
    repo.addListener(_onRepo);
    _versionTimer = Timer.periodic(const Duration(minutes: 5), (_) => repo.saveVersionIfChanged(noteId));
    repo.saveVersionIfChanged(noteId);
  }

  @override
  void didUpdateWidget(NoteEditor old) {
    super.didUpdateWidget(old);
    if (old.noteId != widget.noteId) {
      flushAll();
      repo.saveVersionIfChanged(old.noteId);
      _disposeControllers();
      repo.saveVersionIfChanged(widget.noteId);
    }
  }

  @override
  void dispose() {
    flushAll();
    repo.saveVersionIfChanged(noteId);
    repo.removeListener(_onRepo);
    _versionTimer?.cancel();
    _disposeControllers();
    scroll.dispose();
    active.dispose();
    super.dispose();
  }

  void _disposeControllers() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    for (final f in _focus.values) {
      f.dispose();
    }
    _ctrls.clear();
    _focus.clear();
    _lastSaved.clear();
    active.value = null;
    activeBlock = null;
  }

  void _onRepo() {
    if (!mounted) return;
    for (final f in tree.flatten(respectCollapsed: false)) {
      final c = _ctrls[f.id];
      if (c == null || (_focus[f.id]?.hasFocus ?? false) || _saveTimers[f.id]?.isActive == true) continue;
      final remote = jsonEncode(RichTextController.fromRuns(f.block['text']).toRuns());
      if (remote != jsonEncode(c.toRuns())) {
        _lastSaved[f.id] = remote;
        c.setRuns(f.block['text']);
      }
    }
    setState(() {});
  }

  RichTextController controllerFor(Entity b) {
    return _ctrls.putIfAbsent(b.id, () {
      final c = RichTextController.fromRuns(b['text']);
      _lastSaved[b.id] = jsonEncode(c.toRuns());
      c.addListener(() => _scheduleSave(b.id));
      return c;
    });
  }

  FocusNode focusFor(String id) => _focus.putIfAbsent(id, () {
        final f = FocusNode(onKeyEvent: (node, e) => _onKey(id, e));
        f.addListener(() {
          if (f.hasFocus) {
            activeBlock = id;
            active.value = _ctrls[id];
          }
        });
        return f;
      });

  void _scheduleSave(String id) {
    _saveTimers[id]?.cancel();
    _saveTimers[id] = Timer(const Duration(milliseconds: 350), () => _save(id));
  }

  void _save(String id) {
    final c = _ctrls[id];
    if (c == null) return;
    final runs = c.toRuns();
    final enc = jsonEncode(runs);
    if (_lastSaved[id] == enc) return;
    _lastSaved[id] = enc;
    repo.set(id, 'text', runs);
  }

  void flushAll() {
    for (final e in _saveTimers.entries) {
      if (e.value.isActive) {
        e.value.cancel();
        _save(e.key);
      }
    }
  }

  void focusBlock(String id, {int? offset}) {
    _pendingFocus = (id, offset ?? -1);
    setState(() {});
  }

  void _applyPendingFocus() {
    final p = _pendingFocus;
    if (p == null) return;
    final f = _focus[p.$1];
    final c = _ctrls[p.$1];
    if (f == null) return;
    _pendingFocus = null;
    f.requestFocus();
    if (c != null) {
      final off = p.$2 < 0 ? c.text.length : p.$2.clamp(0, c.text.length);
      c.selection = TextSelection.collapsed(offset: off);
    }
  }

  // ---------- Operações de edição ----------

  int _indexOf(String id) => _flat.indexWhere((f) => f.id == id);

  void indent(String id) {
    flushAll();
    if (repo.indent(noteId, id)) {
      final parent = repo.replica[id]?.str('parent');
      if (parent != null && repo.replica[parent]?['type'] == BlockType.toggle) {
        repo.set(parent, 'collapsed', false);
      }
      focusBlock(id, offset: _ctrls[id]?.selection.baseOffset);
    }
  }

  void outdent(String id) {
    flushAll();
    if (repo.outdent(noteId, id)) focusBlock(id, offset: _ctrls[id]?.selection.baseOffset);
  }

  void setType(String id, String type) {
    repo.batch((s) {
      s(id, 'type', type);
      if (type == BlockType.toggle) s(id, 'collapsed', false);
      if (type == BlockType.table && repo.replica[id]?['table'] == null) s(id, 'table', TableData.empty().toJson());
    });
    focusBlock(id);
  }

  String insertAfter(String afterId, String type, {Map<String, Object?> fields = const {}}) {
    final b = repo.replica[afterId];
    final parent = b?.str('parent') ?? '';
    final id = repo.createBlock(noteId, type, parent: parent, afterId: afterId, fields: {
      if (type == BlockType.table) 'table': TableData.empty().toJson(),
      ...fields,
    });
    focusBlock(id, offset: 0);
    return id;
  }

  void deleteBlock(String id) {
    final i = _indexOf(id);
    repo.deleteBlock(id);
    if (i > 0) focusBlock(_flat[i - 1].id);
  }

  KeyEventResult _onKey(String id, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final meta = Platform.isMacOS ? keys.isMetaPressed : keys.isControlPressed;
    final c = _ctrls[id];
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.tab) {
      keys.isShiftPressed ? outdent(id) : indent(id);
      return KeyEventResult.handled;
    }
    if (c == null) return KeyEventResult.ignored;
    if (meta) {
      if (k == LogicalKeyboardKey.keyB) return _fmt(c, 'b');
      if (k == LogicalKeyboardKey.keyI) return _fmt(c, 'i');
      if (k == LogicalKeyboardKey.keyU) return _fmt(c, 'u');
      if (k == LogicalKeyboardKey.keyX && keys.isShiftPressed) return _fmt(c, 's');
      if (k == LogicalKeyboardKey.enter && repo.replica[id]?['type'] == BlockType.todo) {
        repo.toggleTodo(id);
        return KeyEventResult.handled;
      }
    }
    final sel = c.selection;
    final i = _indexOf(id);
    if (k == LogicalKeyboardKey.backspace && sel.isCollapsed && sel.baseOffset == 0) {
      final b = repo.replica[id]!;
      final type = b.str('type') ?? BlockType.text;
      if (type != BlockType.text && !BlockType.media.contains(type) && type != BlockType.table) {
        setType(id, BlockType.text);
        return KeyEventResult.handled;
      }
      if ((b.str('parent') ?? '').isNotEmpty) {
        outdent(id);
        return KeyEventResult.handled;
      }
      if (c.text.isEmpty && i > 0 && tree.children(id).isEmpty) {
        deleteBlock(id);
        return KeyEventResult.handled;
      }
      if (i > 0) {
        focusBlock(_flat[i - 1].id);
        return KeyEventResult.handled;
      }
    }
    if (k == LogicalKeyboardKey.arrowUp && sel.isCollapsed && !c.text.substring(0, sel.baseOffset).contains('\n')) {
      if (_isFirstLine(c) && i > 0) {
        focusBlock(_flat[i - 1].id);
        return KeyEventResult.handled;
      }
    }
    if (k == LogicalKeyboardKey.arrowDown && sel.isCollapsed && sel.baseOffset == c.text.length) {
      if (i >= 0 && i < _flat.length - 1) {
        focusBlock(_flat[i + 1].id, offset: 0);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  bool _isFirstLine(RichTextController c) => c.selection.baseOffset == 0 || c.text.length < 60;

  KeyEventResult _fmt(RichTextController c, String key) {
    c.toggle(key);
    return KeyEventResult.handled;
  }

  /// Chamado a cada alteração de texto (Enter vira divisão de bloco, "/" abre o menu).
  void onTextChanged(String id, String value) {
    final c = _ctrls[id]!;
    if (value.contains('\n')) {
      _split(id, c);
      return;
    }
    final caret = c.selection.baseOffset;
    if (caret > 0 && caret <= value.length && value[caret - 1] == '/' &&
        (caret == 1 || value[caret - 2] == ' ')) {
      _openSlashMenu(id, caret);
    }
  }

  void _split(String id, RichTextController c) {
    final b = repo.replica[id]!;
    final type = b.str('type') ?? BlockType.text;
    final text = c.text;
    if (text.trim().isEmpty && _listTypes.contains(type)) {
      c.setRuns(<Object>[]);
      if ((b.str('parent') ?? '').isNotEmpty) {
        outdent(id);
      } else {
        setType(id, BlockType.text);
      }
      return;
    }
    final idx = text.indexOf('\n');
    final before = c.runsOf(0, idx);
    final rest = c.runsOf(idx + 1, text.length);
    c.setRuns(before);
    _save(id);
    final newType = {BlockType.bullet, BlockType.numbered, BlockType.todo}.contains(type) ? type : BlockType.text;
    String newId;
    if (type == BlockType.toggle && b['collapsed'] == false) {
      final first = tree.children(id);
      newId = repo.createBlock(noteId, BlockType.text,
          parent: id, beforeId: first.isEmpty ? null : first.first.id, fields: {'text': rest});
    } else {
      newId = repo.createBlock(noteId, newType,
          parent: b.str('parent') ?? '', afterId: id, fields: {'text': rest});
    }
    focusBlock(newId, offset: 0);
    final nc = RichTextController.fromRuns(rest);
    if (nc.text.contains('\n')) {
      // Colagem de várias linhas: a próxima construção divide de novo.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctrl = _ctrls[newId];
        if (ctrl != null) _split(newId, ctrl);
      });
    }
    nc.dispose();
  }

  Future<void> _openSlashMenu(String id, int caret) async {
    final box = _focus[id]?.context?.findRenderObject() as RenderBox?;
    final pos = box == null ? const Offset(200, 200) : box.localToGlobal(Offset(0, box.size.height));
    final type = await showBlockMenu(context, pos);
    final c = _ctrls[id];
    if (c == null) return;
    if (caret <= c.text.length && caret > 0 && c.text[caret - 1] == '/') {
      c.value = TextEditingValue(
        text: c.text.replaceRange(caret - 1, caret, ''),
        selection: TextSelection.collapsed(offset: caret - 1),
      );
    }
    if (type == null) {
      focusBlock(id, offset: caret - 1);
      return;
    }
    await applyBlockChoice(id, type);
  }

  /// Converte o bloco (se vazio) ou insere um novo bloco do tipo escolhido.
  Future<void> applyBlockChoice(String id, String type) async {
    final c = _ctrls[id];
    final empty = (c?.text.trim().isEmpty ?? true) && repo.replica[id]?['type'] != BlockType.table &&
        !BlockType.media.contains(repo.replica[id]?['type']);
    if (BlockType.media.contains(type)) {
      final media = await pickMedia(type);
      if (media == null) return;
      final fields = {'media': media.$1, 'aspect': media.$2, 'width': 360.0};
      if (empty) {
        repo.batch((s) {
          s(id, 'type', type);
          fields.forEach((k, v) => s(id, k, v));
        });
        final nid = insertAfter(id, BlockType.text);
        focusBlock(nid, offset: 0);
      } else {
        insertAfter(id, type, fields: fields);
      }
      return;
    }
    if (empty) {
      setType(id, type);
    } else {
      insertAfter(id, type);
    }
  }

  Future<(String, double)?> pickMedia(String type) async {
    final res = await FilePicker.platform.pickFiles(
      type: type == BlockType.video ? FileType.video : (type == BlockType.gif ? FileType.custom : FileType.image),
      allowedExtensions: type == BlockType.gif ? ['gif'] : null,
    );
    final path = res?.files.single.path;
    if (path == null) return null;
    final ext = path.split('.').last.toLowerCase();
    final mime = switch (ext) {
      'gif' => 'image/gif',
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      'heic' => 'image/heic',
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      'mkv' => 'video/x-matroska',
      _ => type == BlockType.video ? 'video/mp4' : 'image/jpeg',
    };
    final services = AppServices.instance;
    final id = await services.media.importFile(File(path), mime);
    var aspect = 16 / 9;
    if (type != BlockType.video) {
      try {
        final bytes = await services.mediaBytes(id);
        final codec = await ui.instantiateImageCodec(bytes!);
        final frame = await codec.getNextFrame();
        aspect = frame.image.width / frame.image.height;
        frame.image.dispose();
      } catch (_) {}
    }
    return (id, aspect);
  }

  // ---------- Arrastar e soltar ----------

  void onDragUpdate(Offset global) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !scroll.hasClients) return;
    final local = box.globalToLocal(global);
    const edge = 60.0;
    if (local.dy < edge + 50) {
      scroll.jumpTo((scroll.offset - 12).clamp(0, scroll.position.maxScrollExtent));
    } else if (local.dy > box.size.height - edge) {
      scroll.jumpTo((scroll.offset + 12).clamp(0, scroll.position.maxScrollExtent));
    }
  }

  void setDropHover(String? target, DropPosition? pos) {
    if (target == dropTarget && pos == dropPos) return;
    setState(() {
      dropTarget = target;
      dropPos = pos;
    });
  }

  void acceptDrop(String id, String target, DropPosition pos) {
    flushAll();
    if (pos == DropPosition.inside && repo.replica[target]?['type'] == BlockType.toggle) {
      repo.set(target, 'collapsed', false);
    }
    repo.moveBlock(noteId, id, target, pos);
    setState(() {
      dropTarget = null;
      dropPos = null;
      dragging = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    _flat = tree.flatten();
    if (_flat.isEmpty) {
      // Nota sem blocos: garante uma linha editável.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && tree.flatten().isEmpty) {
          final id = repo.createBlock(noteId, BlockType.text);
          focusBlock(id);
        }
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyPendingFocus());
    final list = ListView.builder(
      controller: scroll,
      padding: EdgeInsets.fromLTRB(isDesktop ? 28 : 8, 16, 24, 200),
      itemCount: _flat.length + 1,
      findChildIndexCallback: (key) {
        final v = (key as ValueKey<String>).value;
        final i = _indexOf(v);
        return i < 0 ? null : i;
      },
      itemBuilder: (ctx, i) {
        if (i == _flat.length) {
          return GestureDetector(
            key: const ValueKey('__end'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              final last = _flat.isEmpty ? null : _flat.last;
              if (last != null && last.block['type'] == BlockType.text &&
                  (_ctrls[last.id]?.text.isEmpty ?? false)) {
                focusBlock(last.id);
              } else {
                final id = repo.createBlock(noteId, BlockType.text);
                focusBlock(id);
              }
            },
            child: const SizedBox(height: 160),
          );
        }
        final f = _flat[i];
        return BlockRow(key: ValueKey(f.id), editor: this, flat: f);
      },
    );
    return Column(
      children: [
        if (widget.showToolbar) FormatToolbar(editor: this),
        Expanded(child: list),
      ],
    );
  }
}

/// Uma linha do editor: recuo, alças (+ e arrastar), marcador e conteúdo.
class BlockRow extends StatefulWidget {
  final NoteEditorState editor;
  final FlatBlock flat;
  const BlockRow({super.key, required this.editor, required this.flat});

  @override
  State<BlockRow> createState() => _BlockRowState();
}

class _BlockRowState extends State<BlockRow> {
  bool hover = false;

  NoteEditorState get ed => widget.editor;
  Entity get b => widget.flat.block;
  String get type => widget.flat.type;

  DropPosition _zone(Offset global) {
    final box = context.findRenderObject() as RenderBox;
    final local = box.globalToLocal(global);
    final h = box.size.height;
    if (local.dy < h * 0.3) return DropPosition.before;
    if (local.dy > h * 0.7) return DropPosition.after;
    return DropPosition.inside;
  }

  Widget _handle(BuildContext context) {
    final color = context.notesColors.text.withValues(alpha: 0.45);
    final icon = Icon(Icons.drag_indicator, size: 18, color: color);
    final feedback = Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        width: 280,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Text(
          NoteTree.blockPlainText(b).isEmpty ? (blockLabels[type]?.$1 ?? 'Bloco') : NoteTree.blockPlainText(b),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
    void start() => ed.setState(() => ed.dragging = b.id);
    void end() => ed.setState(() {
          ed.dragging = null;
          ed.dropTarget = null;
          ed.dropPos = null;
        });
    final cursor = MouseRegion(cursor: SystemMouseCursors.grab, child: Padding(padding: const EdgeInsets.all(3), child: icon));
    if (isDesktop) {
      return Draggable<String>(
        data: b.id,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: feedback,
        onDragStarted: start,
        onDragEnd: (_) => end(),
        onDragUpdate: (d) => ed.onDragUpdate(d.globalPosition),
        child: cursor,
      );
    }
    return LongPressDraggable<String>(
      data: b.id,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: feedback,
      hapticFeedbackOnStart: true,
      onDragStarted: start,
      onDragEnd: (_) => end(),
      onDragUpdate: (d) => ed.onDragUpdate(d.globalPosition),
      child: cursor,
    );
  }

  Widget _marker(BuildContext context, TextStyle style) {
    final color = context.notesColors.text;
    final h = (style.fontSize ?? 16) * (style.height ?? 1.4);
    switch (type) {
      case BlockType.bullet:
        final glyph = ['•', '◦', '▪'][widget.flat.depth % 3];
        return SizedBox(width: 24, height: h, child: Center(child: Text(glyph, style: style.copyWith(fontSize: 18))));
      case BlockType.numbered:
        return SizedBox(
            width: 28,
            height: h,
            child: Align(alignment: Alignment.centerRight, child: Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text('${widget.flat.number}.', style: style),
            )));
      case BlockType.todo:
        return SizedBox(
          width: 28,
          height: h,
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: Checkbox(
                value: b['checked'] == true,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
                onChanged: (_) => ed.repo.toggleTodo(b.id),
              ),
            ),
          ),
        );
      case BlockType.toggle:
        final open = b['collapsed'] == false;
        return SizedBox(
          width: 26,
          height: h,
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: () => ed.repo.set(b.id, 'collapsed', open),
            child: AnimatedRotation(
              turns: open ? 0.25 : 0,
              duration: const Duration(milliseconds: 150),
              child: Icon(Icons.arrow_right, size: 22, color: color),
            ),
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _content(BuildContext context, TextStyle style) {
    if (BlockType.media.contains(type)) return MediaBlock(editor: ed, block: b);
    if (type == BlockType.table) return TableBlock(editor: ed, block: b);
    final c = ed.controllerFor(b);
    final focus = ed.focusFor(b.id);
    final checked = type == BlockType.todo && b['checked'] == true;
    final isTitle = ed._flat.isNotEmpty && ed._flat.first.id == b.id;
    final hint = focus.hasFocus
        ? (type == BlockType.toggle ? 'Toggle' : "Digite '/' para comandos")
        : (isTitle ? 'Título' : null);
    return TextField(
      controller: c,
      focusNode: focus,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      textInputAction: TextInputAction.newline,
      textAlign: alignOf(b),
      style: checked ? style.copyWith(decoration: TextDecoration.lineThrough) : style,
      decoration: InputDecoration.collapsed(
        hintText: hint,
        hintStyle: style.copyWith(color: style.color?.withValues(alpha: 0.3)),
      ),
      onChanged: (v) => ed.onTextChanged(b.id, v),
      onTap: () {
        ed.activeBlock = b.id;
        ed.active.value = c;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = blockTextStyle(context, type);
    final depth = widget.flat.depth;
    final checked = type == BlockType.todo && b['checked'] == true;
    final accent = context.notesColors.accent;
    final isTarget = ed.dropTarget == b.id && ed.dragging != b.id;
    final showGutter = !isDesktop || hover;
    final topPad = switch (type) {
      BlockType.h1 => 14.0,
      BlockType.h2 => 10.0,
      BlockType.h3 => 6.0,
      _ => 2.0,
    };

    Widget row = Padding(
      padding: EdgeInsets.only(left: depth * 24.0, top: topPad, bottom: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AnimatedOpacity(
            opacity: showGutter ? 1 : 0,
            duration: const Duration(milliseconds: 120),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (isDesktop)
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTapDown: (d) async {
                    final t = await showBlockMenu(context, d.globalPosition);
                    if (t != null) {
                      final id = ed.insertAfter(b.id, BlockType.text);
                      await ed.applyBlockChoice(id, t);
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(Icons.add, size: 18, color: context.notesColors.text.withValues(alpha: 0.45)),
                  ),
                ),
              _handle(context),
            ]),
          ),
          _marker(context, style),
          Expanded(child: _content(context, style)),
        ],
      ),
    );

    row = Opacity(opacity: checked ? 0.45 : 1, child: row);
    if (ed.dragging == b.id) row = Opacity(opacity: 0.35, child: row);

    final content = row;
    row = DragTarget<String>(
      onWillAcceptWithDetails: (d) => d.data != b.id && !ed.tree.isAncestor(d.data, b.id),
      onMove: (d) => ed.setDropHover(b.id, _zone(d.offset)),
      onLeave: (_) {
        if (ed.dropTarget == b.id) ed.setDropHover(null, null);
      },
      onAcceptWithDetails: (d) => ed.acceptDrop(d.data, b.id, _zone(d.offset)),
      builder: (ctx, cand, rej) {
        final indicatorLeft = depth * 24.0 + (isDesktop ? 48 : 22);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              decoration: BoxDecoration(
                color: isTarget && ed.dropPos == DropPosition.inside ? accent.withValues(alpha: 0.12) : null,
                borderRadius: BorderRadius.circular(6),
              ),
              child: content,
            ),
            if (isTarget && ed.dropPos != DropPosition.inside)
              Positioned(
                left: indicatorLeft,
                right: 0,
                top: ed.dropPos == DropPosition.before ? 0 : null,
                bottom: ed.dropPos == DropPosition.after ? 0 : null,
                child: Container(height: 3, decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(2))),
              ),
          ],
        );
      },
    );

    return MouseRegion(
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
      child: row,
    );
  }
}
