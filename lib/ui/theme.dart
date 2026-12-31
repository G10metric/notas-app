import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ThemePreset {
  final String id;
  final String name;
  final Color accent;
  final Color lightBg;
  final Color lightText;
  final Color darkBg;
  final Color darkText;
  const ThemePreset(this.id, this.name, this.accent, this.lightBg, this.lightText, this.darkBg, this.darkText);
}

const presets = [
  ThemePreset('classico', 'Clássico', Color(0xFFE0A800), Color(0xFFFFFFFF), Color(0xFF1C1C1E), Color(0xFF1C1C1E), Color(0xFFF2F2F7)),
  ThemePreset('oceano', 'Oceano', Color(0xFF0A84FF), Color(0xFFF7FAFF), Color(0xFF14213D), Color(0xFF0D1B2A), Color(0xFFE0ECFF)),
  ThemePreset('floresta', 'Floresta', Color(0xFF30A46C), Color(0xFFF6FBF7), Color(0xFF1B2E22), Color(0xFF111C15), Color(0xFFDDF0E3)),
  ThemePreset('lavanda', 'Lavanda', Color(0xFF8E6CEF), Color(0xFFFAF8FF), Color(0xFF2A2140), Color(0xFF17131F), Color(0xFFECE6FF)),
  ThemePreset('sepia', 'Sépia', Color(0xFFB5651D), Color(0xFFFBF3E4), Color(0xFF3B2F2F), Color(0xFF2B241C), Color(0xFFF1E4CC)),
  ThemePreset('grafite', 'Grafite', Color(0xFF8E8E93), Color(0xFFF2F2F2), Color(0xFF111111), Color(0xFF000000), Color(0xFFE5E5E5)),
];

/// Preferências de aparência (não contêm dados de notas).
class ThemeController extends ChangeNotifier {
  ThemeMode mode = ThemeMode.system;
  String presetId = 'classico';
  Color? customAccent;
  Color? customLightBg, customLightText, customDarkBg, customDarkText;
  SharedPreferences? _prefs;

  ThemePreset get preset => presets.firstWhere((p) => p.id == presetId, orElse: () => presets.first);

  Future<void> load() async {
    final p = _prefs = await SharedPreferences.getInstance();
    mode = ThemeMode.values[p.getInt('theme_mode') ?? 0];
    presetId = p.getString('theme_preset') ?? 'classico';
    Color? c(String k) => p.getInt(k) == null ? null : Color(p.getInt(k)!);
    customAccent = c('c_accent');
    customLightBg = c('c_lbg');
    customLightText = c('c_ltext');
    customDarkBg = c('c_dbg');
    customDarkText = c('c_dtext');
    notifyListeners();
  }

  Future<void> _save() async {
    final p = _prefs ??= await SharedPreferences.getInstance();
    await p.setInt('theme_mode', mode.index);
    await p.setString('theme_preset', presetId);
    Future<void> s(String k, Color? v) => v == null ? p.remove(k) : p.setInt(k, v.value);
    await s('c_accent', customAccent);
    await s('c_lbg', customLightBg);
    await s('c_ltext', customLightText);
    await s('c_dbg', customDarkBg);
    await s('c_dtext', customDarkText);
  }

  void update(void Function(ThemeController t) fn) {
    fn(this);
    notifyListeners();
    _save();
  }

  void resetCustom() => update((t) {
        t.customAccent = t.customLightBg = t.customLightText = t.customDarkBg = t.customDarkText = null;
      });

  ThemeData build(Brightness b) {
    final dark = b == Brightness.dark;
    final accent = customAccent ?? preset.accent;
    final bg = (dark ? customDarkBg : customLightBg) ?? (dark ? preset.darkBg : preset.lightBg);
    final text = (dark ? customDarkText : customLightText) ?? (dark ? preset.darkText : preset.lightText);
    final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: b).copyWith(
      primary: accent,
      surface: bg,
      onSurface: text,
    );
    final side = Color.alphaBlend(text.withValues(alpha: dark ? 0.05 : 0.035), bg);
    return ThemeData(
      useMaterial3: true,
      brightness: b,
      colorScheme: scheme,
      scaffoldBackgroundColor: bg,
      canvasColor: bg,
      dividerColor: text.withValues(alpha: 0.12),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: accent,
        selectionColor: accent.withValues(alpha: 0.3),
        selectionHandleColor: accent,
      ),
      appBarTheme: AppBarTheme(backgroundColor: bg, foregroundColor: text, elevation: 0, scrolledUnderElevation: 0),
      listTileTheme: ListTileThemeData(selectedColor: text, selectedTileColor: accent.withValues(alpha: 0.18)),
      extensions: [NotesColors(sidebar: side, accent: accent, text: text)],
    );
  }
}

class NotesColors extends ThemeExtension<NotesColors> {
  final Color sidebar;
  final Color accent;
  final Color text;
  const NotesColors({required this.sidebar, required this.accent, required this.text});

  @override
  NotesColors copyWith({Color? sidebar, Color? accent, Color? text}) =>
      NotesColors(sidebar: sidebar ?? this.sidebar, accent: accent ?? this.accent, text: text ?? this.text);

  @override
  NotesColors lerp(NotesColors? other, double t) => other == null
      ? this
      : NotesColors(
          sidebar: Color.lerp(sidebar, other.sidebar, t)!,
          accent: Color.lerp(accent, other.accent, t)!,
          text: Color.lerp(text, other.text, t)!);
}

extension NotesColorsX on BuildContext {
  NotesColors get notesColors => Theme.of(this).extension<NotesColors>()!;
}
