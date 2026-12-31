import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/crdt.dart';
import '../color_picker.dart';
import '../theme.dart';
import 'note_editor.dart';
import 'rich_text_controller.dart';

class TableData {
  List<List<Object?>> cells;
  List<double> colW;
  List<double> rowH;
  bool header;
  int? headerColor;
  int? borderColor;
  Map<String, int> rowColors;
  Map<String, int> colColors;
  Map<String, int> cellColors;

  TableData(this.cells, this.colW, this.rowH, this.header, this.headerColor, this.borderColor,
      this.rowColors, this.colColors, this.cellColors);

  factory TableData.empty({int rows = 3, int cols = 3}) => TableData(
        List.generate(rows, (_) => List.generate(cols, (_) => <Object>[])),
        List.filled(cols, 140.0),
        List.filled(rows, 0.0),
        true, null, null, {}, {}, {},
      );

  factory TableData.fromJson(Object? raw) {
    if (raw is! Map) return TableData.empty();
    final cells = (raw['cells'] as List? ?? []).map((r) => List<Object?>.from(r as List)).toList();
    if (cells.isEmpty) return TableData.empty();
    final cols = cells.map((r) => r.length).reduce((a, b) => a > b ? a : b);
    for (final r in cells) {
      while (r.length < cols) {
        r.add(<Object>[]);
      }
    }
    List<double> nums(Object? l, int n, double d) {
      final out = (l as List? ?? []).map((e) => (e as num).toDouble()).toList();
      while (out.length < n) {
        out.add(d);
      }
      return out.sublist(0, n);
    }

    Map<String, int> m(Object? x) => x is Map ? x.map((k, v) => MapEntry(k as String, v as int)) : {};
    return TableData(cells, nums(raw['colW'], cols, 140), nums(raw['rowH'], cells.length, 0),
        raw['header'] != false, raw['headerColor'] as int?, raw['borderColor'] as int?,
        m(raw['rowColors']), m(raw['colColors']), m(raw['cellColors']));
  }

  int get rows => cells.length;
  int get cols => colW.length;

  Map<String, Object?> toJson() => {
        'cells': cells,
        'colW': colW,
        'rowH': rowH,
        'header': header,
        if (headerColor != null) 'headerColor': headerColor,
        if (borderColor != null) 'borderColor': borderColor,
        'rowColors': rowColors,
        'colColors': colColors,
        'cellColors': cellColors,
      };

  void addRow(int at) {
    cells.insert(at, List.generate(cols, (_) => <Object>[]));
    rowH.insert(at, 0);
    rowColors = _shift(rowColors, at, 1);
    cellColors = _shiftCells(cellColors, at, 1, row: true);
  }

  void removeRow(int at) {
    if (rows <= 1) return;
    cells.removeAt(at);
    rowH.removeAt(at);
    rowColors.remove('$at');
    rowColors = _shift(rowColors, at + 1, -1);
    cellColors.removeWhere((k, _) => k.split(',')[0] == '$at');
    cellColors = _shiftCells(cellColors, at + 1, -1, row: true);
  }

  void addCol(int at) {
    for (final r in cells) {
      r.insert(at, <Object>[]);
    }
    colW.insert(at, 140);
    colColors = _shift(colColors, at, 1);
    cellColors = _shiftCells(cellColors, at, 1, row: false);
  }

  void removeCol(int at) {
    if (cols <= 1) return;
    for (final r in cells) {
      r.removeAt(at);
    }
    colW.removeAt(at);
    colColors.remove('$at');
    colColors = _shift(colColors, at + 1, -1);
    cellColors.removeWhere((k, _) => k.split(',')[1] == '$at');
    cellColors = _shiftCells(cellColors, at + 1, -1, row: false);
  }

  static Map<String, int> _shift(Map<String, int> m, int from, int d) =>
      m.map((k, v) {
        final i = int.parse(k);
        return MapEntry(i >= from ? '${i + d}' : k, v);
      });

  static Map<String, int> _shiftCells(Map<String, int> m, int from, int d, {required bool row}) =>
      m.map((k, v) {
        final p = k.split(',').map(int.parse).toList();
        final idx = row ? 0 : 1;
        if (p[idx] >= from) p[idx] += d;
        return MapEntry('${p[0]},${p[1]}', v);
      });
}

/// Tabela com células de texto rico, redimensionamento e cores.
class TableBlock extends StatefulWidget {
  final NoteEditorState editor;
  final Entity block;
  const TableBlock({super.key, required this.editor, required this.block});

  @override
  State<TableBlock> createState() => _TableBlockState();
}

class _TableBlockState extends State<TableBlock> {
  late TableData data;
  final Map<String, RichTextController> _ctrls = {};
  final Map<String, FocusNode> _focus = {};
  Timer? _saveTimer;
  String _lastJson = '';
  int selRow = 0, selCol = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    data = TableData.fromJson(widget.block['table']);
    _lastJson = jsonEncode(data.toJson());
    for (final c in _ctrls.values) {
      c.dispose();
    }
    _ctrls.clear();
  }

  bool get _editing => _focus.values.any((f) => f.hasFocus) || (_saveTimer?.isActive ?? false);

  @override
  void didUpdateWidget(TableBlock old) {
    super.didUpdateWidget(old);
    final remote = jsonEncode(TableData.fromJson(widget.block['table']).toJson());
    if (remote != _lastJson && !_editing) _load();
  }

  @override
  void dispose() {
    if (_saveTimer?.isActive ?? false) {
      _saveTimer!.cancel();
      _save();
    }
    for (final c in _ctrls.values) {
      c.dispose();
    }
    for (final f in _focus.values) {
      f.dispose();
    }
    super.dispose();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), _save);
  }

  void _save() {
    for (final e in _ctrls.entries) {
      final p = e.key.split(',').map(int.parse).toList();
      if (p[0] < data.rows && p[1] < data.cols) data.cells[p[0]][p[1]] = e.value.toRuns();
    }
    final j = jsonEncode(data.toJson());
    if (j == _lastJson) return;
    _lastJson = j;
    widget.editor.repo.set(widget.block.id, 'table', data.toJson());
  }

  void _mutate(void Function() fn) {
    _save();
    setState(() {
      fn();
      for (final c in _ctrls.values) {
        c.dispose();
      }
      _ctrls.clear();
    });
    final j = jsonEncode(data.toJson());
    _lastJson = j;
    widget.editor.repo.set(widget.block.id, 'table', data.toJson());
  }

  RichTextController _ctrl(int r, int c) => _ctrls.putIfAbsent('$r,$c', () {
        final ctrl = RichTextController.fromRuns(data.cells[r][c]);
        ctrl.addListener(_scheduleSave);
        return ctrl;
      });

  FocusNode _fn(int r, int c) => _focus.putIfAbsent('$r,$c', () {
        final f = FocusNode();
        f.addListener(() {
          if (f.hasFocus) {
            final p = _focusKey(f);
            if (p != null) {
              selRow = p.$1;
              selCol = p.$2;
            }
            widget.editor.activeBlock = widget.block.id;
            widget.editor.active.value = _ctrls[p == null ? '' : '${p.$1},${p.$2}'];
          }
        });
        return f;
      });

  (int, int)? _focusKey(FocusNode f) {
    for (final e in _focus.entries) {
      if (e.value == f) {
        final p = e.key.split(',').map(int.parse).toList();
        return (p[0], p[1]);
      }
    }
    return null;
  }

  Color? _bg(int r, int c) {
    final cell = data.cellColors['$r,$c'];
    if (cell != null) return Color(cell);
    final row = data.rowColors['$r'];
    if (row != null) return Color(row);
    final col = data.colColors['$c'];
    if (col != null) return Color(col);
    if (r == 0 && data.header) {
      return data.headerColor != null
          ? Color(data.headerColor!)
          : context.notesColors.text.withValues(alpha: 0.06);
    }
    return null;
  }

  Future<void> _color(String what) async {
    final c = await pickColor(context, title: 'Cor: $what');
    if (c == null) return;
    final v = c.color?.value;
    _mutate(() {
      void put(Map<String, int> m, String k) => v == null ? m.remove(k) : m[k] = v;
      switch (what) {
        case 'célula':
          put(data.cellColors, '$selRow,$selCol');
        case 'linha':
          put(data.rowColors, '$selRow');
        case 'coluna':
          put(data.colColors, '$selCol');
        case 'cabeçalho':
          data.headerColor = v;
        case 'bordas':
          data.borderColor = v;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final border = data.borderColor != null
        ? Color(data.borderColor!)
        : context.notesColors.text.withValues(alpha: 0.2);
    final style = blockTextStyle(context, 'text').copyWith(fontSize: 15);
    final rows = <Widget>[];
    for (var r = 0; r < data.rows; r++) {
      final cells = <Widget>[];
      for (var c = 0; c < data.cols; c++) {
        final headerCell = r == 0 && data.header;
        cells.add(Stack(
          fit: StackFit.passthrough,
          children: [
            Container(
              width: data.colW[c],
              constraints: BoxConstraints(minHeight: data.rowH[r] > 0 ? data.rowH[r] : 36),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: _bg(r, c),
                border: Border(
                  right: BorderSide(color: border),
                  bottom: BorderSide(color: border),
                ),
              ),
              child: TextField(
                controller: _ctrl(r, c),
                focusNode: _fn(r, c),
                maxLines: null,
                style: headerCell ? style.copyWith(fontWeight: FontWeight.w600) : style,
                decoration: const InputDecoration.collapsed(hintText: ''),
              ),
            ),
            // Alça da borda direita: largura da coluna.
            Positioned(
              right: -3,
              top: 0,
              bottom: 0,
              width: 8,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragUpdate: (d) => setState(() {
                    data.colW[c] = (data.colW[c] + d.delta.dx).clamp(48.0, 800.0);
                  }),
                  onHorizontalDragEnd: (_) => _mutate(() {}),
                ),
              ),
            ),
            // Alça da borda inferior: altura da linha.
            Positioned(
              left: 0,
              right: 0,
              bottom: -3,
              height: 8,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeRow,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragUpdate: (d) => setState(() {
                    final cur = data.rowH[r] > 0 ? data.rowH[r] : 36.0;
                    data.rowH[r] = (cur + d.delta.dy).clamp(28.0, 600.0);
                  }),
                  onVerticalDragEnd: (_) => _mutate(() {}),
                ),
              ),
            ),
          ],
        ));
      }
      rows.add(IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: cells)));
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Container(
                decoration: BoxDecoration(border: Border(top: BorderSide(color: border), left: BorderSide(color: border))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows),
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Opções da tabela',
            icon: const Icon(Icons.more_vert, size: 18),
            onSelected: (v) {
              switch (v) {
                case 'row+':
                  _mutate(() => data.addRow(selRow + 1));
                case 'row-':
                  _mutate(() => data.removeRow(selRow.clamp(0, data.rows - 1)));
                case 'col+':
                  _mutate(() => data.addCol(selCol + 1));
                case 'col-':
                  _mutate(() => data.removeCol(selCol.clamp(0, data.cols - 1)));
                case 'header':
                  _mutate(() => data.header = !data.header);
                default:
                  _color(v);
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'row+', child: Text('Adicionar linha abaixo')),
              const PopupMenuItem(value: 'col+', child: Text('Adicionar coluna à direita')),
              const PopupMenuItem(value: 'row-', child: Text('Remover linha')),
              const PopupMenuItem(value: 'col-', child: Text('Remover coluna')),
              const PopupMenuDivider(),
              PopupMenuItem(value: 'header', child: Text(data.header ? 'Sem linha de cabeçalho' : 'Com linha de cabeçalho')),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'célula', child: Text('Cor da célula')),
              const PopupMenuItem(value: 'linha', child: Text('Cor da linha')),
              const PopupMenuItem(value: 'coluna', child: Text('Cor da coluna')),
              const PopupMenuItem(value: 'cabeçalho', child: Text('Cor do cabeçalho')),
              const PopupMenuItem(value: 'bordas', child: Text('Cor das bordas')),
            ],
          ),
        ],
      ),
    );
  }
}
