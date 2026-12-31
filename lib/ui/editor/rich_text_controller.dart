import 'package:flutter/material.dart';

typedef Attrs = Map<String, Object>;

const Attrs _none = {};

/// Famílias disponíveis no seletor de fonte.
const fontChoices = {
  '': 'Padrão',
  'serif': 'Serifada',
  'mono': 'Monoespaçada',
  'rounded': 'Arredondada',
};

TextStyle applyAttrs(TextStyle base, Map<String, Object?> a) {
  var s = base;
  if (a['b'] == true) s = s.copyWith(fontWeight: FontWeight.w700);
  if (a['i'] == true) s = s.copyWith(fontStyle: FontStyle.italic);
  final deco = <TextDecoration>[
    if (a['u'] == true) TextDecoration.underline,
    if (a['s'] == true) TextDecoration.lineThrough,
  ];
  if (deco.isNotEmpty) s = s.copyWith(decoration: TextDecoration.combine(deco));
  switch (a['f']) {
    case 'serif':
      s = s.copyWith(fontFamily: 'Georgia', fontFamilyFallback: const ['Times New Roman', 'serif']);
    case 'mono':
      s = s.copyWith(fontFamily: 'Menlo', fontFamilyFallback: const ['Courier', 'monospace']);
    case 'rounded':
      s = s.copyWith(fontFamily: 'SF Pro Rounded', fontFamilyFallback: const ['Avenir Next', 'sans-serif']);
  }
  final z = a['z'];
  if (z is num) s = s.copyWith(fontSize: z.toDouble());
  final c = a['c'];
  if (c is int) s = s.copyWith(color: Color(c));
  final h = a['h'];
  if (h is int) s = s.copyWith(backgroundColor: Color(h));
  return s;
}

/// Controlador de texto que guarda atributos por caractere e os serializa em
/// trechos ("runs"): [{"x": "texto", "a": {"b": true, ...}}].
class RichTextController extends TextEditingController {
  List<Attrs> _attrs;
  Attrs? pending;

  RichTextController._(String text, this._attrs) : super(text: text);

  factory RichTextController.fromRuns(Object? runs) {
    final sb = StringBuffer();
    final attrs = <Attrs>[];
    if (runs is List) {
      for (final r in runs) {
        final m = r as Map;
        final x = (m['x'] ?? '') as String;
        final a = m['a'] is Map ? Map<String, Object>.from(m['a'] as Map) : _none;
        sb.write(x);
        attrs.addAll(List.filled(x.length, a));
      }
    } else if (runs is String) {
      sb.write(runs);
      attrs.addAll(List.filled(runs.length, _none));
    }
    return RichTextController._(sb.toString(), attrs);
  }

  List<Map<String, Object?>> toRuns() => runsOf(0, text.length);

  List<Map<String, Object?>> runsOf(int start, int end) {
    final out = <Map<String, Object?>>[];
    var i = start;
    while (i < end) {
      final a = _attrs[i];
      var j = i + 1;
      while (j < end && _sameAttrs(_attrs[j], a)) {
        j++;
      }
      out.add({'x': text.substring(i, j), if (a.isNotEmpty) 'a': a});
      i = j;
    }
    return out;
  }

  static bool _sameAttrs(Attrs a, Attrs b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  /// Substitui todo o conteúdo (ex.: alteração vinda da sincronização).
  void setRuns(Object? runs) {
    final other = RichTextController.fromRuns(runs);
    _attrs = other._attrs;
    final sel = selection;
    super.value = TextEditingValue(
      text: other.text,
      selection: sel.isValid && sel.end <= other.text.length
          ? sel
          : TextSelection.collapsed(offset: other.text.length),
    );
    other.dispose();
  }

  @override
  set value(TextEditingValue newValue) {
    final old = text;
    final nt = newValue.text;
    if (old != nt) {
      var prefix = 0;
      final minLen = old.length < nt.length ? old.length : nt.length;
      while (prefix < minLen && old.codeUnitAt(prefix) == nt.codeUnitAt(prefix)) {
        prefix++;
      }
      var suffix = 0;
      while (suffix < minLen - prefix &&
          old.codeUnitAt(old.length - 1 - suffix) == nt.codeUnitAt(nt.length - 1 - suffix)) {
        suffix++;
      }
      final insertedLen = nt.length - prefix - suffix;
      final inherit = pending ??
          (prefix > 0 ? _attrs[prefix - 1] : (_attrs.isNotEmpty ? _attrs[0] : _none));
      _attrs = [
        ..._attrs.sublist(0, prefix),
        ...List.filled(insertedLen, inherit),
        ..._attrs.sublist(old.length - suffix),
      ];
    } else if (newValue.selection != selection) {
      pending = null;
    }
    super.value = newValue;
  }

  Attrs attrsAtSelection() {
    if (pending != null) return pending!;
    final sel = selection;
    if (!sel.isValid || _attrs.isEmpty) return _none;
    if (sel.isCollapsed) {
      final i = (sel.start - 1).clamp(0, _attrs.length - 1);
      return _attrs[i];
    }
    return _attrs[sel.start.clamp(0, _attrs.length - 1)];
  }

  bool isActive(String key) => attrsAtSelection()[key] == true;

  void toggle(String key) {
    final sel = selection;
    if (!sel.isValid) return;
    if (sel.isCollapsed) {
      final cur = Map<String, Object>.from(attrsAtSelection());
      cur[key] == true ? cur.remove(key) : cur[key] = true;
      pending = cur;
      notifyListeners();
      return;
    }
    var all = true;
    for (var i = sel.start; i < sel.end; i++) {
      if (_attrs[i][key] != true) all = false;
    }
    setAttr(key, all ? null : true);
  }

  void setAttr(String key, Object? value) {
    final sel = selection;
    if (!sel.isValid) return;
    Attrs apply(Attrs a) {
      final m = Map<String, Object>.from(a);
      value == null ? m.remove(key) : m[key] = value;
      return m;
    }

    if (sel.isCollapsed) {
      pending = apply(attrsAtSelection());
    } else {
      for (var i = sel.start; i < sel.end; i++) {
        _attrs[i] = apply(_attrs[i]);
      }
    }
    notifyListeners();
  }

  /// Aplica um atributo a todo o texto (usado pela barra quando nada está selecionado).
  void setAttrAll(String key, Object? value) {
    for (var i = 0; i < _attrs.length; i++) {
      final m = Map<String, Object>.from(_attrs[i]);
      value == null ? m.remove(key) : m[key] = value;
      _attrs[i] = m;
    }
    notifyListeners();
  }

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final base = style ?? const TextStyle();
    final children = <TextSpan>[];
    var i = 0;
    while (i < text.length) {
      final a = _attrs[i];
      var j = i + 1;
      while (j < text.length && _sameAttrs(_attrs[j], a)) {
        j++;
      }
      children.add(TextSpan(text: text.substring(i, j), style: applyAttrs(base, a)));
      i = j;
    }
    return TextSpan(style: base, children: children);
  }
}
