import 'package:flutter/material.dart';

const palette = <Color>[
  Color(0xFF000000), Color(0xFF5F6368), Color(0xFF9AA0A6), Color(0xFFFFFFFF),
  Color(0xFFE53935), Color(0xFFFB8C00), Color(0xFFFDD835), Color(0xFF43A047),
  Color(0xFF00ACC1), Color(0xFF1E88E5), Color(0xFF8E24AA), Color(0xFFD81B60),
  Color(0xFFFFCDD2), Color(0xFFFFE0B2), Color(0xFFFFF9C4), Color(0xFFC8E6C9),
  Color(0xFFB2EBF2), Color(0xFFBBDEFB), Color(0xFFE1BEE7), Color(0xFFF8BBD0),
  Color(0xFF8D6E63), Color(0xFF3E2723), Color(0xFF263238), Color(0xFF1B5E20),
];

class ColorChoice {
  final Color? color;
  const ColorChoice(this.color);
}

/// Seletor de cor simples. Retorna null se cancelado; ColorChoice(null) = padrão.
Future<ColorChoice?> pickColor(BuildContext context, {String title = 'Cor', bool allowDefault = true}) {
  return showDialog<ColorChoice>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 280,
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final c in palette)
              InkWell(
                onTap: () => Navigator.pop(ctx, ColorChoice(c)),
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: c,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.black26),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (allowDefault)
          TextButton(onPressed: () => Navigator.pop(ctx, const ColorChoice(null)), child: const Text('Padrão')),
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
      ],
    ),
  );
}
