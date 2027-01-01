import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cross_file/cross_file.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart';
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

  // Seleção de múltiplos blocos (itens 3/4/5).
  final Set<String> _selectedBlocks = {};
  int? _selAnchor;
  int? _selExtent;

  // Seleção por mouse (arrastar / shift+clique) no desktop.
  final Map<String, GlobalKey> _rowKeys = {};
  int? _mouseAnchor;
  bool _mouseSelecting = false;

  // Atalhos sobre a seleção (copiar/colar) e quebra leve de linha.
  final _selectionFocus = FocusNode(debugLabel: 'selection');
  List<Map<String, Object?>>? _copiedBlocks;
  final Map<String, String> _prevText = {};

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
    _selectionFocus.dispose();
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

  int _lastHistorySeq = 0;

  void _onRepo() {
    if (!mounted) return;
    // Após desfazer/refazer, atualiza até o bloco em foco.
    final force = repo.historySeq != _lastHistorySeq;
    _lastHistorySeq = repo.historySeq;
    for (final f in tree.flatten(respectCollapsed: false)) {
      final c = _ctrls[f.id];
      if (c == null) continue;
      if (!force && ((_focus[f.id]?.hasFocus ?? false) || _saveTimers[f.id]?.isActive == true)) continue;
      final remote = jsonEncode(RichTextController.fromRuns(f.block['text']).toRuns());
      if (remote != jsonEncode(c.toRuns())) {
        _lastSaved[f.id] = remote;
        _saveTimers[f.id]?.cancel();
        c.setRuns(f.block['text']);
        _prevText[f.id] = c.text;
      }
    }
    setState(() {});
  }

  RichTextController controllerFor(Entity b) {
    return _ctrls.putIfAbsent(b.id, () {
      final c = RichTextController.fromRuns(b['text']);
      _lastSaved[b.id] = jsonEncode(c.toRuns());
      _prevText[b.id] = c.text;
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

  /// Converte a linha atual no tipo escolhido ("turn into"), itens 20 e 23.
  Future<void> turnInto(String id, String type) async {
    if (BlockType.media.contains(type)) {
      final media = await pickMedia(type);
      if (media == null) return;
      repo.batch((s) {
        s(id, 'type', type);
        s(id, 'media', media.$1);
        s(id, 'aspect', media.$2);
        s(id, 'width', 360.0);
      });
      return;
    }
    setType(id, type);
  }

  // ---------- Seleção de múltiplos blocos ----------

  void _clearBlockSelection() {
    if (_selectedBlocks.isEmpty && _selAnchor == null) return;
    setState(() {
      _selectedBlocks.clear();
      _selAnchor = null;
      _selExtent = null;
    });
  }

  void _selectAllBlocks() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedBlocks
        ..clear()
        ..addAll(_flat.map((f) => f.id));
      _selAnchor = 0;
      _selExtent = _flat.length - 1;
    });
    _focusSelection();
  }

  void _focusSelection() {
    if (_selectedBlocks.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedBlocks.isNotEmpty) _selectionFocus.requestFocus();
      });
    }
  }

  void _selectRange(int a, int b) {
    final lo = a < b ? a : b;
    final hi = a < b ? b : a;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selAnchor = a;
      _selExtent = b;
      _selectedBlocks
        ..clear()
        ..addAll([for (var j = lo; j <= hi; j++) _flat[j].id]);
    });
    _focusSelection();
  }

  int? _blockIndexAt(Offset global) {
    for (var i = 0; i < _flat.length; i++) {
      final ctx = _rowKeys[_flat[i].id]?.currentContext;
      final box = ctx?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final origin = box.localToGlobal(Offset.zero);
      final rect = origin & box.size;
      if (global.dy >= rect.top && global.dy <= rect.bottom) return i;
    }
    return null;
  }

  void _onListPointerDown(PointerDownEvent e) {
    if (!isDesktop || e.kind != PointerDeviceKind.mouse) return;
    // Clique direito sobre a seleção: menu único de ações (itens 1 e 1.1).
    if (e.buttons == kSecondaryButton && _selectedBlocks.isNotEmpty) {
      final over = _blockIndexAt(e.position);
      if (over != null && _selectedBlocks.contains(_flat[over].id)) {
        showSelectionMenu(e.position);
        return;
      }
    }
    if (e.buttons != kPrimaryButton) return;
    final idx = _blockIndexAt(e.position);
    if (HardwareKeyboard.instance.isShiftPressed && idx != null) {
      // Shift+clique: seleciona tudo entre a âncora e o ponto clicado (item 4).
      final anchor = _selAnchor ?? _indexOf(activeBlock ?? '');
      _selectRange(anchor < 0 ? idx : anchor, idx);
      _mouseAnchor = null;
      return;
    }
    // Pressionar sobre um bloco já selecionado: deixa o arraste mover a seleção
    // (ou o toque limpar/focar); não inicia seleção por arraste.
    if (idx != null && _selectedBlocks.contains(_flat[idx].id)) {
      _mouseAnchor = null;
      return;
    }
    if (_selectedBlocks.isNotEmpty) _clearBlockSelection();
    _mouseAnchor = idx;
    _mouseSelecting = false;
  }

  void _onListPointerMove(PointerMoveEvent e) {
    if (_mouseAnchor == null || e.buttons != kPrimaryButton || dragging != null) return;
    final idx = _blockIndexAt(e.position);
    if (idx == null) return;
    // Só vira seleção de blocos ao cruzar para outra linha (item 2);
    // dentro da mesma linha continua sendo seleção de texto normal.
    if (idx != _mouseAnchor || _mouseSelecting) {
      _mouseSelecting = true;
      _selectRange(_mouseAnchor!, idx);
    }
  }

  void _onListPointerUp(PointerUpEvent e) {
    _mouseAnchor = null;
    _mouseSelecting = false;
  }

  void _extendBlockSelection(String fromId, int dir) {
    final i = _indexOf(fromId);
    if (i < 0) return;
    if (_selectedBlocks.isEmpty) {
      _selAnchor = i;
      _selExtent = i;
    }
    _selExtent = ((_selExtent ?? i) + dir).clamp(0, _flat.length - 1);
    final lo = _selAnchor! < _selExtent! ? _selAnchor! : _selExtent!;
    final hi = _selAnchor! > _selExtent! ? _selAnchor! : _selExtent!;
    setState(() {
      _selectedBlocks
        ..clear()
        ..addAll([for (var j = lo; j <= hi; j++) _flat[j].id]);
    });
    _focusSelection();
  }

  void toggleBlockInSelection(String id) {
    final i = _indexOf(id);
    setState(() {
      if (_selectedBlocks.contains(id)) {
        _selectedBlocks.remove(id);
      } else {
        _selectedBlocks.add(id);
        _selAnchor = i;
        _selExtent = i;
      }
    });
    _focusSelection();
  }

  // ---------- Copiar / colar / recortar a seleção (itens 2 e 12) ----------

  void copySelection() {
    final ids = _selectedInOrder;
    if (ids.isEmpty) return;
    _copiedBlocks = [
      for (final id in ids)
        {
          'type': repo.replica[id]?.str('type') ?? BlockType.text,
          'text': repo.replica[id]?['text'],
          'checked': repo.replica[id]?['checked'],
        }
    ];
    final text = ids.map((id) => NoteTree.blockPlainText(repo.replica[id]!)).join('\n');
    Clipboard.setData(ClipboardData(text: text));
  }

  Future<void> cutSelection() async {
    copySelection();
    deleteSelection();
  }

  Future<void> pasteBlocks() async {
    final ids = _selectedInOrder;
    final anchor = ids.isNotEmpty ? ids.last : activeBlock;
    if (anchor == null) return;
    List<Map<String, Object?>> blocks;
    if (_copiedBlocks != null && _copiedBlocks!.isNotEmpty) {
      blocks = _copiedBlocks!;
    } else {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (text.isEmpty) return;
      blocks = [
        for (final line in text.split('\n'))
          {'type': BlockType.text, 'text': <Object>[<String, Object?>{'x': line}]}
      ];
    }
    if (!mounted) return;
    _clearBlockSelection();
    var after = anchor;
    for (final blk in blocks) {
      after = insertAfter(after, blk['type'] as String? ?? BlockType.text, fields: {
        if (blk['text'] != null) 'text': blk['text'],
        if (blk['checked'] != null) 'checked': blk['checked'],
      });
    }
  }

  /// Menu de ações da seleção (clique direito em qualquer lugar dela).
  Future<void> showSelectionMenu(Offset pos) async {
    if (_selectedBlocks.isEmpty) return;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    PopupMenuItem<String> item(String v, String label, IconData icon) => PopupMenuItem(
          value: v,
          height: 42,
          child: Row(children: [Icon(icon, size: 18), const SizedBox(width: 12), Text(label)]),
        );
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(pos & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        item('copy', 'Copiar', Icons.copy_outlined),
        item('cut', 'Recortar', Icons.content_cut),
        item('paste', 'Colar', Icons.content_paste),
        const PopupMenuDivider(),
        item('turn', 'Transformar tudo em…', Icons.swap_horiz),
        item('up', 'Mover para cima', Icons.arrow_upward),
        item('down', 'Mover para baixo', Icons.arrow_downward),
        item('delete', 'Excluir seleção', Icons.delete_outline),
      ],
    );
    if (v == null || !mounted) return;
    switch (v) {
      case 'copy':
        copySelection();
      case 'cut':
        cutSelection();
      case 'paste':
        pasteBlocks();
      case 'turn':
        final t = await showBlockMenu(context, pos);
        if (t != null) convertSelection(t);
      case 'up':
        moveSelection(-1);
      case 'down':
        moveSelection(1);
      case 'delete':
        deleteSelection();
    }
  }

  KeyEventResult _onSelectionKey(FocusNode node, KeyEvent e) {
    if (_selectedBlocks.isEmpty) return KeyEventResult.ignored;
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final meta = Platform.isMacOS ? keys.isMetaPressed : keys.isControlPressed;
    final k = e.logicalKey;
    if (meta && k == LogicalKeyboardKey.keyC) {
      copySelection();
      return KeyEventResult.handled;
    }
    if (meta && k == LogicalKeyboardKey.keyX) {
      cutSelection();
      return KeyEventResult.handled;
    }
    if (meta && k == LogicalKeyboardKey.keyV) {
      pasteBlocks();
      return KeyEventResult.handled;
    }
    if (meta && k == LogicalKeyboardKey.keyA) {
      _selectAllBlocks();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace) {
      deleteSelection();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape) {
      _clearBlockSelection();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Blocos selecionados na ordem de exibição.
  List<String> get _selectedInOrder =>
      _flat.where((f) => _selectedBlocks.contains(f.id)).map((f) => f.id).toList();

  void convertSelection(String type) {
    final ids = _selectedInOrder.where((id) {
      final t = repo.replica[id]?['type'];
      return !BlockType.media.contains(t) && t != BlockType.table;
    }).toList();
    if (ids.isEmpty) return;
    repo.setTypeMany(ids, type);
  }

  void deleteSelection() {
    final ids = _selectedInOrder;
    if (ids.isEmpty) return;
    final i = _indexOf(ids.first);
    repo.deleteBlocks(ids);
    _clearBlockSelection();
    if (i > 0 && i - 1 < _flat.length) focusBlock(_flat[i - 1].id);
  }

  void moveSelection(int dir) {
    final ids = _selectedInOrder;
    if (ids.isEmpty) return;
    final parent = repo.replica[ids.first]?.str('parent') ?? '';
    if (ids.any((id) => (repo.replica[id]?.str('parent') ?? '') != parent)) return;
    final sibs = tree.displayChildren(parent);
    final first = sibs.indexWhere((e) => e.id == ids.first);
    final last = sibs.indexWhere((e) => e.id == ids.last);
    if (first < 0 || last < 0) return;
    if (dir < 0 && first > 0) {
      repo.moveBlock(noteId, sibs[first - 1].id, ids.last, DropPosition.after);
    } else if (dir > 0 && last < sibs.length - 1) {
      repo.moveBlock(noteId, sibs[last + 1].id, ids.first, DropPosition.before);
    }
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
      if (k == LogicalKeyboardKey.keyZ) {
        flushAll();
        keys.isShiftPressed ? repo.redo() : repo.undo();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.keyY) {
        flushAll();
        repo.redo();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.keyA) {
        // Seleciona tudo (todos os blocos, inclusive imagens) numa só vez.
        _selectAllBlocks();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.keyB) return _fmt(c, 'b');
      if (k == LogicalKeyboardKey.keyI) return _fmt(c, 'i');
      if (k == LogicalKeyboardKey.keyU) return _fmt(c, 'u');
      if (k == LogicalKeyboardKey.keyX && keys.isShiftPressed) return _fmt(c, 's');
      if (k == LogicalKeyboardKey.enter && repo.replica[id]?['type'] == BlockType.todo) {
        repo.toggleTodo(id);
        return KeyEventResult.handled;
      }
    }
    // Enter divide o bloco; Shift+Enter insere uma quebra leve na mesma linha (item 11).
    if (k == LogicalKeyboardKey.enter && !meta) {
      final s = c.selection;
      if (keys.isShiftPressed) {
        final before = c.runsOf(0, s.start);
        final after = c.runsOf(s.end, c.text.length);
        c.setRuns(<Object>[...before, <String, Object?>{'x': '\n'}, ...after]);
        c.selection = TextSelection.collapsed(offset: s.start + 1);
        _prevText[id] = c.text;
        _scheduleSave(id);
        return KeyEventResult.handled;
      }
      _splitAt(id, c, s.start, s.end);
      return KeyEventResult.handled;
    }
    final sel = c.selection;
    final i = _indexOf(id);
    // Seleção de múltiplos blocos com Shift+setas (itens 3/4/5).
    if (keys.isShiftPressed && !meta &&
        (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.arrowUp)) {
      final atEdge = k == LogicalKeyboardKey.arrowDown
          ? !c.text.substring(sel.end.clamp(0, c.text.length)).contains('\n')
          : !c.text.substring(0, sel.start.clamp(0, c.text.length)).contains('\n');
      if (atEdge) {
        _extendBlockSelection(id, k == LogicalKeyboardKey.arrowDown ? 1 : -1);
        return KeyEventResult.handled;
      }
    }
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
    if (sel.isCollapsed && !keys.isShiftPressed) {
      final before = c.text.substring(0, sel.baseOffset);
      final after = c.text.substring(sel.baseOffset);
      // Coluna atual (caracteres desde o início da linha visual).
      final col = sel.baseOffset - (before.lastIndexOf('\n') + 1);
      if (k == LogicalKeyboardKey.arrowUp && !before.contains('\n') && i > 0) {
        if (_selectedBlocks.isNotEmpty) _clearBlockSelection();
        final pid = _flat[i - 1].id;
        final t = NoteTree.blockPlainText(repo.replica[pid]!);
        final lastLineStart = t.lastIndexOf('\n') + 1;
        focusBlock(pid, offset: (lastLineStart + col).clamp(0, t.length));
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowDown && !after.contains('\n') && i >= 0 && i < _flat.length - 1) {
        if (_selectedBlocks.isNotEmpty) _clearBlockSelection();
        final nid = _flat[i + 1].id;
        final t = NoteTree.blockPlainText(repo.replica[nid]!);
        final firstLineEnd = t.contains('\n') ? t.indexOf('\n') : t.length;
        focusBlock(nid, offset: col.clamp(0, firstLineEnd));
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowLeft && sel.baseOffset == 0 && i > 0) {
        focusBlock(_flat[i - 1].id);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowRight && sel.baseOffset == c.text.length && i < _flat.length - 1) {
        focusBlock(_flat[i + 1].id, offset: 0);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _fmt(RichTextController c, String key) {
    c.toggle(key);
    return KeyEventResult.handled;
  }

  /// Chamado a cada alteração de texto (Enter vira divisão de bloco, "/" abre o menu).
  void onTextChanged(String id, String value) {
    if (_selectedBlocks.isNotEmpty) _clearBlockSelection();
    final c = _ctrls[id]!;
    final old = _prevText[id] ?? '';
    _prevText[id] = value;
    // Só divide quando surgem novas quebras (colagem); Enter é tratado em _onKey
    // e Shift+Enter cria quebra leve sem dividir (item 11).
    if (value.contains('\n') &&
        '\n'.allMatches(value).length > '\n'.allMatches(old).length) {
      _split(id, c);
      return;
    }
    if (_applyMarkdownShortcut(id, c, value)) return;
    final caret = c.selection.baseOffset;
    if (caret > 0 && caret <= value.length && value[caret - 1] == '/' &&
        (caret == 1 || value[caret - 2] == ' ')) {
      _openSlashMenu(id, caret);
    }
  }

  /// Atalhos de digitação no início da linha (item 7): "[]", ">", "*", "#"...
  bool _applyMarkdownShortcut(String id, RichTextController c, String value) {
    final b = repo.replica[id];
    if (b == null || b.str('type') != BlockType.text) return false;
    const map = {
      '[]': BlockType.todo,
      '[] ': BlockType.todo,
      '> ': BlockType.toggle,
      '* ': BlockType.bullet,
      '- ': BlockType.bullet,
      '1. ': BlockType.numbered,
      '# ': BlockType.h1,
      '## ': BlockType.h2,
      '### ': BlockType.h3,
    };
    final type = map[value];
    if (type == null) return false;
    c.setRuns(<Object>[]);
    _prevText[id] = '';
    _save(id);
    setType(id, type);
    return true;
  }

  /// Colagem de várias linhas: divide o bloco na primeira quebra, recursivamente.
  void _split(String id, RichTextController c) {
    final idx = c.text.indexOf('\n');
    if (idx < 0) return;
    final newId = _splitAt(id, c, idx, idx + 1);
    if (newId == null) return;
    final nc = RichTextController.fromRuns(repo.replica[newId]?['text']);
    final more = nc.text.contains('\n');
    nc.dispose();
    if (more) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctrl = _ctrls[newId];
        if (ctrl != null) _split(newId, ctrl);
      });
    }
  }

  /// Divide o bloco na posição [start,end): o que vem depois vira um novo bloco.
  String? _splitAt(String id, RichTextController c, int start, int end) {
    final b = repo.replica[id]!;
    final type = b.str('type') ?? BlockType.text;
    final text = c.text;
    if (text.trim().isEmpty && _listTypes.contains(type)) {
      c.setRuns(<Object>[]);
      _prevText[id] = '';
      if ((b.str('parent') ?? '').isNotEmpty) {
        outdent(id);
      } else {
        setType(id, BlockType.text);
      }
      return null;
    }
    final before = c.runsOf(0, start);
    final rest = c.runsOf(end, text.length);
    c.setRuns(before);
    _prevText[id] = c.text;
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
    return newId;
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
    if (_selectedBlocks.contains(id) && _selectedBlocks.length > 1) {
      repo.moveBlocks(noteId, _selectedInOrder, target, pos);
      _clearBlockSelection();
    } else {
      repo.moveBlock(noteId, id, target, pos);
    }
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
              if (_selectedBlocks.isNotEmpty) _clearBlockSelection();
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
        final rowKey = _rowKeys.putIfAbsent(f.id, () => GlobalKey());
        return BlockRow(key: ValueKey(f.id), rowKey: rowKey, editor: this, flat: f);
      },
    );
    return Focus(
      focusNode: _selectionFocus,
      onKeyEvent: _onSelectionKey,
      child: Column(
      children: [
        if (_selectedBlocks.isNotEmpty && !isDesktop)
          SelectionBar(editor: this)
        else if (widget.showToolbar)
          FormatToolbar(editor: this),
        Expanded(
          child: isDesktop
              ? Listener(
                  onPointerDown: _onListPointerDown,
                  onPointerMove: _onListPointerMove,
                  onPointerUp: _onListPointerUp,
                  child: DropTarget(
                    onDragDone: (d) => _importDroppedFiles(d.files),
                    onDragEntered: (_) => setState(() => _fileDragOver = true),
                    onDragExited: (_) => setState(() => _fileDragOver = false),
                    child: Container(
                      foregroundDecoration: _fileDragOver
                          ? BoxDecoration(
                              border: Border.all(color: context.notesColors.accent, width: 2),
                              borderRadius: BorderRadius.circular(8),
                            )
                          : null,
                      child: list,
                    ),
                  ),
                )
              : list,
        ),
      ],
    ),
    );
  }

  bool _fileDragOver = false;

  // Item 18: arrastar imagens/vídeos para dentro da nota.
  Future<void> _importDroppedFiles(List<XFile> files) async {
    setState(() => _fileDragOver = false);
    final services = AppServices.instance;
    for (final file in files) {
      final ext = file.path.split('.').last.toLowerCase();
      final type = switch (ext) {
        'gif' => BlockType.gif,
        'mp4' || 'mov' || 'webm' || 'mkv' || 'm4v' => BlockType.video,
        'png' || 'jpg' || 'jpeg' || 'webp' || 'heic' || 'bmp' => BlockType.image,
        _ => null,
      };
      if (type == null) continue;
      final mime = switch (ext) {
        'gif' => 'image/gif',
        'png' => 'image/png',
        'jpg' || 'jpeg' => 'image/jpeg',
        'webp' => 'image/webp',
        'heic' => 'image/heic',
        'bmp' => 'image/bmp',
        'mov' => 'video/quicktime',
        'webm' => 'video/webm',
        'mkv' => 'video/x-matroska',
        _ => 'video/mp4',
      };
      final mediaId = await services.media.importFile(File(file.path), mime);
      var aspect = 16 / 9;
      if (type != BlockType.video) {
        try {
          final bytes = await services.mediaBytes(mediaId);
          final codec = await ui.instantiateImageCodec(bytes!);
          final frame = await codec.getNextFrame();
          aspect = frame.image.width / frame.image.height;
          frame.image.dispose();
        } catch (_) {}
      }
      final last = _flat.isEmpty ? null : _flat.last;
      final fields = {'media': mediaId, 'aspect': aspect, 'width': 360.0};
      if (last != null && last.block['type'] == BlockType.text && (_ctrls[last.id]?.text.isEmpty ?? true)) {
        repo.batch((s) {
          s(last.id, 'type', type);
          fields.forEach((k, v) => s(last.id, k, v));
        });
        insertAfter(last.id, BlockType.text);
      } else if (last != null) {
        insertAfter(last.id, type, fields: fields);
      } else {
        final id = repo.createBlock(noteId, type);
        repo.batch((s) => fields.forEach((k, v) => s(id, k, v)));
      }
    }
  }
}

/// Barra de ações que aparece quando há blocos selecionados (itens 3/4/5).
class SelectionBar extends StatelessWidget {
  final NoteEditorState editor;
  const SelectionBar({super.key, required this.editor});

  @override
  Widget build(BuildContext context) {
    final n = editor._selectedBlocks.length;
    return Material(
      color: context.notesColors.accent.withValues(alpha: 0.12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(children: [
          IconButton(
            tooltip: 'Limpar seleção',
            icon: const Icon(Icons.close, size: 20),
            onPressed: editor._clearBlockSelection,
          ),
          Text('$n ${n == 1 ? 'linha' : 'linhas'}', style: Theme.of(context).textTheme.labelLarge),
          const Spacer(),
          IconButton(
            tooltip: 'Transformar em…',
            icon: const Icon(Icons.swap_horiz, size: 20),
            onPressed: () async {
              final box = context.findRenderObject() as RenderBox?;
              final pos = box == null ? const Offset(200, 120) : box.localToGlobal(box.size.bottomLeft(Offset.zero));
              final type = await showBlockMenu(context, pos);
              if (type != null) editor.convertSelection(type);
            },
          ),
          IconButton(
            tooltip: 'Mover para cima',
            icon: const Icon(Icons.arrow_upward, size: 20),
            onPressed: () => editor.moveSelection(-1),
          ),
          IconButton(
            tooltip: 'Mover para baixo',
            icon: const Icon(Icons.arrow_downward, size: 20),
            onPressed: () => editor.moveSelection(1),
          ),
          IconButton(
            tooltip: 'Excluir',
            icon: const Icon(Icons.delete_outline, size: 20),
            onPressed: editor.deleteSelection,
          ),
        ]),
      ),
    );
  }
}

/// Uma linha do editor: recuo, alças (+ e arrastar), marcador e conteúdo.
class BlockRow extends StatefulWidget {
  final NoteEditorState editor;
  final FlatBlock flat;
  final GlobalKey? rowKey;
  const BlockRow({super.key, required this.editor, required this.flat, this.rowKey});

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

  Widget _dragFeedback(BuildContext context) {
    final n = ed._selectedBlocks.contains(b.id) ? ed._selectedBlocks.length : 1;
    final accent = context.notesColors.accent;
    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.drag_indicator, size: 18, color: Colors.white),
          if (n > 1)
            Padding(
              padding: const EdgeInsets.only(left: 2, right: 2),
              child: Text('$n', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
            ),
        ]),
      ),
    );
  }

  void _dragStart() => ed.setState(() => ed.dragging = b.id);
  void _dragEnd() => ed.setState(() {
        ed.dragging = null;
        ed.dropTarget = null;
        ed.dropPos = null;
      });

  /// Alça de arrastar (apenas no desktop; no Android o mover é por toque longo).
  Widget _handle(BuildContext context) {
    final color = context.notesColors.text.withValues(alpha: 0.45);
    final icon = Icon(Icons.drag_indicator, size: 18, color: color);
    return Draggable<String>(
      data: b.id,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _dragFeedback(context),
      onDragStarted: _dragStart,
      onDragEnd: (_) => _dragEnd(),
      onDragUpdate: (d) => ed.onDragUpdate(d.globalPosition),
      child: MouseRegion(cursor: SystemMouseCursors.grab, child: Padding(padding: const EdgeInsets.all(3), child: icon)),
    );
  }

  Future<void> _blockMenu(BuildContext context, Offset pos) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final isMedia = BlockType.media.contains(type);
    final multi = ed._selectedBlocks.length > 1 && ed._selectedBlocks.contains(b.id);
    final rect = RelativeRect.fromRect(pos & const Size(1, 1), Offset.zero & overlay.size);

    if (multi) {
      await ed.showSelectionMenu(pos);
      return;
    }

    final v = await showMenu<String>(
      context: context,
      position: rect,
      items: [
        if (!isMedia && type != BlockType.table)
          _blockMenuItem('turn', 'Transformar em…', Icons.swap_horiz),
        if (isMedia && type != BlockType.video)
          _blockMenuItem('crop', 'Cropar imagem', Icons.crop),
        _blockMenuItem('duplicate', 'Duplicar', Icons.copy_all_outlined),
        _blockMenuItem('delete', 'Excluir', Icons.delete_outline),
      ],
    );
    if (v == null || !context.mounted) return;
    switch (v) {
      case 'turn':
        final t = await showBlockMenu(context, pos);
        if (t != null) await ed.turnInto(b.id, t);
      case 'crop':
        await cropMedia(context, ed, b);
      case 'duplicate':
        ed.insertAfter(b.id, type, fields: {
          for (final k in ['text', 'media', 'aspect', 'width', 'checked', 'align', 'table'])
            if (b[k] != null) k: b[k],
        });
      case 'delete':
        ed.deleteBlock(b.id);
    }
  }

  PopupMenuItem<String> _blockMenuItem(String value, String label, IconData icon) => PopupMenuItem(
        value: value,
        height: 42,
        child: Row(children: [Icon(icon, size: 18), const SizedBox(width: 12), Text(label)]),
      );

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
      contextMenuBuilder:
          ed._selectedBlocks.isNotEmpty ? (_, __) => const SizedBox.shrink() : null,
      decoration: InputDecoration.collapsed(
        hintText: hint,
        hintStyle: style.copyWith(color: style.color?.withValues(alpha: 0.3)),
      ),
      onChanged: (v) => ed.onTextChanged(b.id, v),
      onTap: () {
        if (ed._selectedBlocks.isNotEmpty) ed._clearBlockSelection();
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
    final selected = ed._selectedBlocks.contains(b.id);
    final showGutter = isDesktop && hover;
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
          if (isDesktop)
            AnimatedOpacity(
              opacity: showGutter ? 1 : 0,
              duration: const Duration(milliseconds: 120),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTapDown: (d) async {
                    // Item 23: o "+" transforma a linha atual no tipo escolhido.
                    final t = await showBlockMenu(context, d.globalPosition);
                    if (t != null) await ed.turnInto(b.id, t);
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

    // No Android, manter pressionado (quando não está editando) move o bloco.
    if (!isDesktop) {
      final focused = ed._focus[b.id]?.hasFocus ?? false;
      row = LongPressDraggable<String>(
        data: b.id,
        maxSimultaneousDrags: focused ? 0 : 1,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: _dragFeedback(context),
        hapticFeedbackOnStart: true,
        onDragStarted: _dragStart,
        onDragEnd: (_) => _dragEnd(),
        onDragUpdate: (d) => ed.onDragUpdate(d.globalPosition),
        child: row,
      );
    }

    // No desktop, uma linha selecionada pode ser arrastada inteira (move a seleção).
    if (isDesktop && selected) {
      row = Draggable<String>(
        data: b.id,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: _dragFeedback(context),
        onDragStarted: _dragStart,
        onDragEnd: (_) => _dragEnd(),
        onDragUpdate: (d) => ed.onDragUpdate(d.globalPosition),
        child: row,
      );
    }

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
                color: selected
                    ? accent.withValues(alpha: 0.18)
                    : (isTarget && ed.dropPos == DropPosition.inside ? accent.withValues(alpha: 0.12) : null),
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

    row = GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: isDesktop ? (d) => _blockMenu(context, d.globalPosition) : null,
      child: row,
    );

    return KeyedSubtree(
      key: widget.rowKey,
      child: MouseRegion(
        onEnter: (_) => setState(() => hover = true),
        onExit: (_) => setState(() => hover = false),
        child: row,
      ),
    );
  }
}
