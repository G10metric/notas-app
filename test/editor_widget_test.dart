import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notas/core/tree.dart';
import 'package:notas/data/op_store.dart';
import 'package:notas/data/repository.dart';
import 'package:notas/media/media_server.dart';
import 'package:notas/media/media_store.dart';
import 'package:notas/services.dart';
import 'package:notas/ui/editor/note_editor.dart';
import 'package:notas/ui/theme.dart';

late NotesRepository repo;
late String note;

List<String> visibleTexts(WidgetTester tester) => tester
    .widgetList<TextField>(find.byType(TextField))
    .map((t) => t.controller!.text)
    .toList();

Future<void> pumpEditor(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  final theme = ThemeController();
  await tester.pumpWidget(MaterialApp(
    theme: theme.build(Brightness.light),
    home: Scaffold(body: NoteEditor(noteId: note)),
  ));
  await tester.pump();
}

Future<void> finish(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUp(() async {
    repo = await NotesRepository.open(MemoryOpStore(), 'ui');
    final media = MediaStore(Directory.systemTemp, List.filled(32, 1));
    AppServices.instance = AppServices(repo, media, MediaServer(media), ThemeController(), null);
    note = repo.createNote();
    final title = repo.tree(note).children('').first.id;
    repo.set(title, 'text', [{'x': 'Lista'}]);
    var prev = title;
    for (final t in ['A', 'B', 'C']) {
      prev = repo.createBlock(note, BlockType.todo, afterId: prev, fields: {'text': [{'x': t}]});
    }
  });

  testWidgets('marcar to-do move o item para o fim e desmarcar traz de volta', (tester) async {
    await pumpEditor(tester);
    expect(visibleTexts(tester), ['Lista', 'A', 'B', 'C']);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    expect(visibleTexts(tester), ['Lista', 'B', 'C', 'A']);
    final opacity = tester.widget<Opacity>(find.ancestor(of: find.text('A'), matching: find.byType(Opacity)).first);
    expect(opacity.opacity, lessThan(1));
    await tester.tap(find.byType(Checkbox).last);
    await tester.pump();
    expect(visibleTexts(tester), ['Lista', 'A', 'B', 'C']);
    await finish(tester);
  });

  testWidgets('arrastar pela alça move o bloco para cima e para dentro', (tester) async {
    await pumpEditor(tester);
    // Arrasta "C" para a parte de cima da linha "A".
    final handleC = find.byIcon(Icons.drag_indicator).at(3);
    final rowA = tester.getRect(find.ancestor(of: find.text('A'), matching: find.byType(BlockRow)));
    final g = await tester.startGesture(tester.getCenter(handleC));
    await tester.pump(const Duration(milliseconds: 50));
    await g.moveBy(const Offset(0, -10));
    await tester.pump();
    await g.moveTo(Offset(rowA.center.dx, rowA.top + 3));
    await tester.pump();
    await g.up();
    await tester.pump();
    expect(visibleTexts(tester), ['Lista', 'C', 'A', 'B']);

    // Agora "B" para o meio de "A" (vira filho de A).
    final handleB = find.byIcon(Icons.drag_indicator).at(3);
    final rowA2 = tester.getRect(find.ancestor(of: find.text('A'), matching: find.byType(BlockRow)));
    final g2 = await tester.startGesture(tester.getCenter(handleB));
    await tester.pump(const Duration(milliseconds: 50));
    await g2.moveBy(const Offset(0, -10));
    await tester.pump();
    await g2.moveTo(rowA2.center);
    await tester.pump();
    await g2.up();
    await tester.pump();
    final flat = repo.tree(note).flatten();
    expect(flat.map((f) => '${f.depth}:${runsToPlain(f.block['text'])}'), ['0:Lista', '0:C', '0:A', '1:B']);
    await finish(tester);
  });

  testWidgets('Tab recua, Shift+Tab desfaz, Enter cria novo item', (tester) async {
    await pumpEditor(tester);
    await tester.tap(find.text('B'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(repo.tree(note).flatten().map((f) => f.depth), [0, 0, 1, 0]);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(repo.tree(note).flatten().map((f) => f.depth), [0, 0, 0, 0]);

    await tester.enterText(find.byType(TextField).at(2), 'B\n');
    await tester.pump();
    await tester.pump();
    final flat = repo.tree(note).flatten();
    expect(flat.length, 5);
    expect(flat[3].type, BlockType.todo);
    await finish(tester);
  });
}
