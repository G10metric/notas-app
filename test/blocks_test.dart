import 'package:flutter_test/flutter_test.dart';
import 'package:notas/core/tree.dart';
import 'package:notas/data/op_store.dart';
import 'package:notas/data/repository.dart';
import 'package:notas/widget/widget_bridge.dart';

late NotesRepository repo;
late String note;

String add(String type, String text, {String parent = '', String? after}) => repo.createBlock(note, type,
    parent: parent, afterId: after, fields: {'text': [{'x': text}]});

/// Representação textual da árvore exibida: "  " por nível.
List<String> shape({bool all = true}) => repo
    .tree(note)
    .flatten(respectCollapsed: !all)
    .map((f) => '${'  ' * f.depth}${runsToPlain(f.block['text'])}')
    .toList();

void main() {
  setUp(() async {
    repo = await NotesRepository.open(MemoryOpStore(), 'test');
    note = repo.createNote();
    repo.deleteBlock(repo.tree(note).children('').first.id);
  });

  group('aninhamento sem restrições', () {
    test('qualquer bloco dentro de qualquer bloco, em qualquer profundidade', () {
      final t1 = add(BlockType.toggle, 'toggle 1');
      final t2 = add(BlockType.toggle, 'toggle 2', parent: t1);
      final todo = add(BlockType.todo, 'tarefa', parent: t2);
      final table = repo.createBlock(note, BlockType.table, parent: t2, afterId: todo, fields: {
        'table': {
          'cells': [
            [[{'x': 'célula secreta'}]]
          ]
        }
      });
      add(BlockType.image, 'img', parent: table);
      add(BlockType.text, 'dentro do to-do', parent: todo);
      expect(shape(), [
        'toggle 1',
        '  toggle 2',
        '    tarefa',
        '      dentro do to-do',
        '    ',
        '      img',
      ]);
      // Busca encontra conteúdo de tabelas dentro de toggles fechados.
      repo.set(t1, 'collapsed', true);
      expect(shape(all: false), ['toggle 1']);
      expect(repo.notes(query: 'célula secreta').map((n) => n.id), [note]);
      expect(repo.notes(query: 'dentro do to-do').map((n) => n.id), [note]);
    });

    test('estado aberto/fechado do toggle fica salvo na nota', () {
      final t = add(BlockType.toggle, 't');
      add(BlockType.text, 'filho', parent: t);
      expect(shape(all: false), ['t', '  filho']);
      repo.set(t, 'collapsed', true);
      expect(shape(all: false), ['t']);
    });
  });

  group('arrastar blocos', () {
    test('mover para cima/baixo, para dentro e para fora leva os filhos junto', () {
      final a = add(BlockType.text, 'A');
      final b = add(BlockType.toggle, 'B', after: a);
      final b1 = add(BlockType.todo, 'B1', parent: b);
      add(BlockType.todo, 'B1a', parent: b1);
      final c = add(BlockType.text, 'C', after: b);

      expect(repo.moveBlock(note, b, a, DropPosition.before), isTrue);
      expect(shape(), ['B', '  B1', '    B1a', 'A', 'C']);

      expect(repo.moveBlock(note, b, c, DropPosition.after), isTrue);
      expect(shape(), ['A', 'C', 'B', '  B1', '    B1a']);

      expect(repo.moveBlock(note, b, a, DropPosition.inside), isTrue);
      expect(shape(), ['A', '  B', '    B1', '      B1a', 'C']);

      expect(repo.moveBlock(note, b1, c, DropPosition.before), isTrue);
      expect(shape(), ['A', '  B', 'B1', '  B1a', 'C']);
    });

    test('não permite soltar um bloco dentro de si mesmo ou de um descendente', () {
      final a = add(BlockType.toggle, 'A');
      final a1 = add(BlockType.text, 'A1', parent: a);
      expect(repo.moveBlock(note, a, a1, DropPosition.inside), isFalse);
      expect(repo.moveBlock(note, a, a, DropPosition.after), isFalse);
      expect(shape(), ['A', '  A1']);
    });

    test('Tab cria sublista e Shift+Tab desfaz', () {
      final x = add(BlockType.todo, 'x');
      final y = add(BlockType.todo, 'y', after: x);
      final z = add(BlockType.todo, 'z', after: y);
      expect(repo.indent(note, y), isTrue);
      expect(repo.indent(note, z), isTrue);
      expect(shape(), ['x', '  y', '  z']);
      expect(repo.indent(note, z), isTrue);
      expect(shape(), ['x', '  y', '    z']);
      expect(repo.outdent(note, z), isTrue);
      expect(repo.outdent(note, y), isTrue);
      expect(shape(), ['x', 'y', '  z']);
      expect(repo.indent(note, x), isFalse);
    });
  });

  group('reordenação de listas de tarefas', () {
    test('item marcado vai para o fim do seu nível e volta ao desmarcar', () {
      final a = add(BlockType.todo, 'a');
      final b = add(BlockType.todo, 'b', after: a);
      final c = add(BlockType.todo, 'c', after: b);
      add(BlockType.todo, 'b-sub1', parent: b);
      final bs2 = add(BlockType.todo, 'b-sub2', parent: b);
      add(BlockType.todo, 'b-sub3', parent: b);

      repo.toggleTodo(a);
      expect(shape(), ['b', '  b-sub1', '  b-sub2', '  b-sub3', 'c', 'a']);

      // Nível interno é independente.
      repo.toggleTodo(bs2);
      expect(shape(), ['b', '  b-sub1', '  b-sub3', '  b-sub2', 'c', 'a']);

      repo.toggleTodo(c);
      expect(shape(), ['b', '  b-sub1', '  b-sub3', '  b-sub2', 'a', 'c']);

      repo.toggleTodo(a);
      expect(shape(), ['a', 'b', '  b-sub1', '  b-sub3', '  b-sub2', 'c']);
    });

    test('blocos que não são to-do mantêm sua posição', () {
      final h = add(BlockType.h2, 'Título');
      final t1 = add(BlockType.todo, 't1', after: h);
      add(BlockType.todo, 't2', after: t1);
      repo.toggleTodo(t1);
      final txt = add(BlockType.text, 'texto');
      add(BlockType.todo, 't3', after: txt);
      expect(shape(), ['Título', 't2', 't1', 'texto', 't3']);
    });

    test('snapshot do widget segue a mesma regra', () {
      final a = add(BlockType.todo, 'a');
      add(BlockType.todo, 'b', after: a);
      repo.toggleTodo(a);
      final snap = buildWidgetSnapshot(repo.tree(note), 'n');
      final rows = (snap['rows'] as List).cast<Map>();
      expect(rows.map((r) => runsToPlain(r['r'])), ['b', 'a']);
      expect(rows.last['c'], isTrue);
    });
  });

  group('pastas, fixadas e histórico', () {
    test('fixar e reordenar notas fixadas', () {
      final n2 = repo.createNote();
      final n3 = repo.createNote();
      repo.setPinned(n2, true);
      repo.setPinned(n3, true);
      expect(repo.notes().take(2).map((n) => n.id), [n2, n3]);
      repo.reorderPinned([n3, n2]);
      expect(repo.notes().take(2).map((n) => n.id), [n3, n2]);
    });

    test('pastas filtram notas', () {
      final f = repo.createFolder('Trabalho');
      final n2 = repo.createNote(folder: f);
      expect(repo.notes(folder: f).map((n) => n.id), [n2]);
      expect(repo.notes(folder: '').map((n) => n.id), [note]);
    });

    test('restaurar versão antiga', () async {
      final a = add(BlockType.text, 'v1');
      await repo.saveVersionIfChanged(note);
      repo.set(a, 'text', [{'x': 'v2'}]);
      add(BlockType.text, 'extra', after: a);
      final versions = await repo.versions(note);
      expect(versions.length, 1);
      await repo.restoreVersion(note, versions.single);
      expect(shape(), ['v1']);
      expect((await repo.versions(note)).length, 2);
    });
  });
}
