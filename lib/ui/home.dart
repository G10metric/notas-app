import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/repository.dart';
import '../services.dart';
import 'editor/note_editor.dart';
import 'history_page.dart';
import 'settings_page.dart';
import 'sync_indicator.dart';
import 'theme.dart';

/// Seleção de pasta: null = todas as notas; '' = notas sem pasta.
/// Modo de exibição no desktop (item 10), inspirado no Simplenote.
enum PaneMode { full, notesAndEditor, editorOnly }

class HomeState extends ChangeNotifier {
  String? folder;
  String? note;
  String query = '';
  PaneMode paneMode = PaneMode.full;

  void setPaneMode(PaneMode m) {
    paneMode = m;
    notifyListeners();
  }

  void selectFolder(String? f) {
    folder = f;
    notifyListeners();
  }

  void selectNote(String? n) {
    note = n;
    notifyListeners();
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final state = HomeState();
  final searchFocus = FocusNode();

  NotesRepository get repo => AppServices.instance.repo;

  void newNote() {
    final f = state.folder;
    final id = repo.createNote(folder: f ?? '');
    state.query = '';
    state.selectNote(id);
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 860;
    if (!wide) return FoldersPage(state: state);
    final meta = isDesktop && Theme.of(context).platform == TargetPlatform.macOS;
    SingleActivator act(LogicalKeyboardKey k, {bool shift = false}) =>
        SingleActivator(k, meta: meta, control: !meta, shift: shift);
    return CallbackShortcuts(
      bindings: {
        act(LogicalKeyboardKey.keyN): newNote,
        act(LogicalKeyboardKey.keyF): () => searchFocus.requestFocus(),
        act(LogicalKeyboardKey.keyN, shift: true): () => createFolderDialog(context),
        act(LogicalKeyboardKey.comma): () =>
            Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage())),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([state, repo]),
            builder: (context, _) {
              final showFolders = state.paneMode == PaneMode.full;
              final showNotes = state.paneMode != PaneMode.editorOnly;
              return Row(
              children: [
                if (showFolders) ...[
                  SizedBox(width: 220, child: FolderSidebar(state: state)),
                  VerticalDivider(width: 1, color: Theme.of(context).dividerColor),
                ],
                if (showNotes) ...[
                  SizedBox(
                    width: 310,
                    child: NoteListPane(state: state, onNew: newNote, searchFocus: searchFocus, wide: true),
                  ),
                  VerticalDivider(width: 1, color: Theme.of(context).dividerColor),
                ],
                Expanded(
                  child: state.note == null || repo.replica[state.note!] == null
                      ? Column(children: [
                          _EditorHeader(noteId: '', state: state),
                          Expanded(
                            child: Center(
                              child: Text('Selecione ou crie uma nota (⌘N)',
                                  style: TextStyle(color: context.notesColors.text.withValues(alpha: 0.5))),
                            ),
                          ),
                        ])
                      : Column(children: [
                          _EditorHeader(noteId: state.note!, state: state),
                          Expanded(child: NoteEditor(key: ValueKey(state.note), noteId: state.note!)),
                        ]),
                ),
              ],
            );
            },
          ),
        ),
      ),
    );
  }
}

class _EditorHeader extends StatelessWidget {
  final String noteId;
  final HomeState state;
  const _EditorHeader({required this.noteId, required this.state});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: Row(children: [
        const Spacer(),
        PopupMenuButton<PaneMode>(
          tooltip: 'Exibição',
          icon: const Icon(Icons.view_sidebar_outlined, size: 20),
          initialValue: state.paneMode,
          onSelected: state.setPaneMode,
          itemBuilder: (_) => [
            _menuItem2(PaneMode.full, 'Menu completo', Icons.view_column_outlined, state.paneMode),
            _menuItem2(PaneMode.notesAndEditor, 'Notas da pasta + nota', Icons.view_stream_outlined, state.paneMode),
            _menuItem2(PaneMode.editorOnly, 'Somente a nota', Icons.crop_portrait, state.paneMode),
          ],
        ),
        if (noteId.isNotEmpty) ...[
          IconButton(
            tooltip: 'Histórico de versões',
            icon: const Icon(Icons.history, size: 20),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => HistoryPage(noteId: noteId))),
          ),
          NoteActionsButton(noteId: noteId),
        ],
        const SizedBox(width: 8),
      ]),
    );
  }
}

Future<void> createFolderDialog(BuildContext context) async {
  final ctrl = TextEditingController();
  final name = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Nova pasta'),
      content: TextField(controller: ctrl, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Criar')),
      ],
    ),
  );
  if (name != null && name.trim().isNotEmpty) AppServices.instance.repo.createFolder(name.trim());
}

Future<void> renameFolderDialog(BuildContext context, FolderInfo f) async {
  final ctrl = TextEditingController(text: f.name);
  final name = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Renomear pasta'),
      content: TextField(controller: ctrl, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Salvar')),
      ],
    ),
  );
  if (name != null && name.trim().isNotEmpty) AppServices.instance.repo.set(f.id, 'name', name.trim());
}

class FolderSidebar extends StatelessWidget {
  final HomeState state;
  final void Function(String?)? onOpen;
  const FolderSidebar({super.key, required this.state, this.onOpen});

  @override
  Widget build(BuildContext context) {
    final repo = AppServices.instance.repo;
    final folders = repo.folders();
    final counts = <String?, int>{};
    for (final n in repo.notes()) {
      counts[n.folder] = (counts[n.folder] ?? 0) + 1;
    }
    final trashCount = repo.trashedNotes().length;
    Widget tile(String? id, String name, IconData icon, int? count,
        {FolderInfo? info, bool pinned = false, VoidCallback? onTap, double iconSize = 20}) {
      final selected = onOpen == null && onTap == null && state.folder == id;
      return GestureDetector(
        onSecondaryTapDown: info == null ? null : (d) => _folderMenu(context, info, d.globalPosition),
        onLongPressStart: info == null ? null : (d) => _folderMenu(context, info, d.globalPosition),
        child: ListTile(
          dense: onOpen == null,
          selected: selected,
          selectedTileColor: context.notesColors.accent.withValues(alpha: 0.16),
          selectedColor: context.notesColors.accent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          leading: Icon(icon, size: iconSize, color: context.notesColors.accent),
          title: Text(name),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (pinned) Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Icon(Icons.push_pin, size: 13, color: context.notesColors.accent),
            ),
            if (count != null) Text('$count', style: Theme.of(context).textTheme.bodySmall),
          ]),
          onTap: onTap ?? () => onOpen != null ? onOpen!(id) : state.selectFolder(id),
        ),
      );
    }

    return Container(
      color: onOpen == null ? context.notesColors.sidebar : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(8),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 4, 2),
                  child: Row(children: [
                    Text('Pastas', style: Theme.of(context).textTheme.labelLarge),
                    const Spacer(),
                    if (folders.length > 1)
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => _editFolderOrder(context, folders),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(Icons.swap_vert, size: 18, color: context.notesColors.text.withValues(alpha: 0.6)),
                        ),
                      ),
                  ]),
                ),
                tile('', 'Notas', Icons.folder_outlined, counts[''] ?? 0),
                for (final f in folders)
                  tile(f.id, f.name, f.pinned ? Icons.folder_special : Icons.folder_outlined,
                      counts[f.id] ?? 0, info: f, pinned: f.pinned),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
            child: Column(children: [
              tile(null, 'Todas as notas', Icons.notes, repo.notes().length, iconSize: 16),
              tile('__trash', 'Lixeira', Icons.delete_outline, trashCount == 0 ? null : trashCount,
                  iconSize: 16,
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => TrashPage(state: state)))),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Row(children: [
              TextButton.icon(
                onPressed: () => createFolderDialog(context),
                icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                label: const Text('Nova pasta'),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Ajustes',
                icon: const Icon(Icons.settings_outlined, size: 20),
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage())),
              ),
            ]),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(8, 0, 8, 10),
            child: Row(children: [
              Expanded(child: SyncIndicator()),
              SyncNowButton(),
            ]),
          ),
        ],
      ),
    );
  }

  Future<void> _folderMenu(BuildContext context, FolderInfo f, Offset pos) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final repo = AppServices.instance.repo;
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(pos & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        _menuItem('pin', f.pinned ? 'Desafixar' : 'Fixar no topo', f.pinned ? Icons.push_pin_outlined : Icons.push_pin),
        _menuItem('rename', 'Renomear', Icons.drive_file_rename_outline),
        _menuItem('delete', 'Excluir pasta', Icons.delete_outline),
      ],
    );
    if (!context.mounted) return;
    if (v == 'pin') repo.setFolderPinned(f.id, !f.pinned);
    if (v == 'rename') await renameFolderDialog(context, f);
    if (v == 'delete') {
      repo.set(f.id, 'deleted', true);
      if (state.folder == f.id) state.selectFolder(null);
    }
  }

  Future<void> _editFolderOrder(BuildContext context, List<FolderInfo> folders) async {
    final items = List<FolderInfo>.of(folders);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Ordem das pastas'),
          content: SizedBox(
            width: 360,
            height: 360,
            child: ReorderableListView(
              buildDefaultDragHandles: false,
              onReorder: (a, b) => setS(() {
                if (b > a) b--;
                items.insert(b, items.removeAt(a));
              }),
              children: [
                for (var i = 0; i < items.length; i++)
                  ListTile(
                    key: ValueKey(items[i].id),
                    leading: Icon(items[i].pinned ? Icons.push_pin : Icons.folder_outlined, size: 18),
                    title: Text(items[i].name),
                    trailing: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Concluído')),
          ],
        ),
      ),
    );
    if (ok == true) AppServices.instance.repo.reorderFolders(items.map((e) => e.id).toList());
  }
}

/// Botão para forçar uma sincronização imediata.
class SyncNowButton extends StatelessWidget {
  const SyncNowButton({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = AppServices.instance.sync;
    if (sync == null) return const SizedBox.shrink();
    return IconButton(
      tooltip: 'Sincronizar agora',
      icon: const Icon(Icons.sync, size: 20),
      onPressed: () {
        sync.syncAll();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sincronizando…'), duration: Duration(seconds: 1)),
        );
      },
    );
  }
}

/// Botão flutuante de nova nota: redondo, com lápis e um "+" (item 8).
class NewNoteFab extends StatelessWidget {
  final VoidCallback onPressed;
  const NewNoteFab({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final accent = context.notesColors.accent;
    // Contraste do texto/ícone sobre o accent, para ficar igual ao tema (item 7.1).
    final onAccent = ThemeData.estimateBrightnessForColor(accent) == Brightness.dark
        ? Colors.white
        : Colors.black87;
    return FloatingActionButton(
      onPressed: onPressed,
      tooltip: 'Nova nota',
      shape: const CircleBorder(),
      backgroundColor: accent,
      foregroundColor: onAccent,
      child: SizedBox(
        width: 30,
        height: 30,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Align(alignment: Alignment.topLeft, child: Icon(Icons.edit, size: 24, color: onAccent)),
            Positioned(
              right: -4,
              bottom: -4,
              child: Container(
                decoration: BoxDecoration(color: onAccent, shape: BoxShape.circle),
                padding: const EdgeInsets.all(1),
                child: Icon(Icons.add, size: 13, color: accent),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

PopupMenuItem<PaneMode> _menuItem2(PaneMode value, String label, IconData icon, PaneMode current) =>
    PopupMenuItem(
      value: value,
      height: 42,
      child: Row(children: [
        Icon(icon, size: 18),
        const SizedBox(width: 12),
        Text(label),
        if (value == current) ...[const Spacer(), const Icon(Icons.check, size: 16)],
      ]),
    );

PopupMenuItem<String> _menuItem(String value, String label, IconData icon) => PopupMenuItem(
      value: value,
      height: 42,
      child: Row(children: [
        Icon(icon, size: 18),
        const SizedBox(width: 12),
        Text(label),
      ]),
    );

class NoteActionsButton extends StatelessWidget {
  final String noteId;
  final VoidCallback? onDeleted;
  const NoteActionsButton({super.key, required this.noteId, this.onDeleted});

  @override
  Widget build(BuildContext context) {
    final repo = AppServices.instance.repo;
    final pinned = repo.replica[noteId]?['pinned'] == true;
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_horiz, size: 20),
      onSelected: (v) => noteAction(context, noteId, v, onDeleted: onDeleted),
      itemBuilder: (_) => [
        _menuItem('pin', pinned ? 'Desafixar' : 'Fixar no topo', pinned ? Icons.push_pin_outlined : Icons.push_pin),
        _menuItem('move', 'Mover para pasta…', Icons.drive_file_move_outlined),
        _menuItem('history', 'Histórico de versões', Icons.history),
        _menuItem('delete', 'Excluir nota', Icons.delete_outline),
      ],
    );
  }
}

Future<void> noteAction(BuildContext context, String noteId, String action, {VoidCallback? onDeleted}) async {
  final repo = AppServices.instance.repo;
  switch (action) {
    case 'pin':
      repo.setPinned(noteId, repo.replica[noteId]?['pinned'] != true);
    case 'history':
      await Navigator.push(context, MaterialPageRoute(builder: (_) => HistoryPage(noteId: noteId)));
    case 'delete':
      repo.trashNote(noteId);
      onDeleted?.call();
    case 'move':
      final folders = repo.folders();
      final dest = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('Mover para'),
          children: [
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, ''), child: const Text('Notas (sem pasta)')),
            for (final f in folders)
              SimpleDialogOption(onPressed: () => Navigator.pop(ctx, f.id), child: Text(f.name)),
          ],
        ),
      );
      if (dest != null) repo.set(noteId, 'folder', dest);
  }
}

class NoteListPane extends StatefulWidget {
  final HomeState state;
  final VoidCallback onNew;
  final FocusNode? searchFocus;
  final bool wide;
  final void Function(String id)? onOpen;
  const NoteListPane({super.key, required this.state, required this.onNew, this.searchFocus, this.wide = false, this.onOpen});

  @override
  State<NoteListPane> createState() => _NoteListPaneState();
}

class _NoteListPaneState extends State<NoteListPane> {
  late final search = TextEditingController(text: widget.state.query);
  FocusNode? _ownSearchFocus;
  FocusNode get _searchFocus => widget.searchFocus ?? (_ownSearchFocus ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _searchFocus.addListener(_onSearchFocus);
  }

  void _onSearchFocus() => setState(() {});

  @override
  void dispose() {
    _searchFocus.removeListener(_onSearchFocus);
    _ownSearchFocus?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final repo = AppServices.instance.repo;
    final notes = repo.notes(folder: widget.state.folder, query: widget.state.query);
    final pinned = notes.where((n) => n.pinned).toList();
    final others = notes.where((n) => !n.pinned).toList();
    final colors = context.notesColors;

    Widget tile(NoteSummary n) {
      final selected = widget.wide && widget.state.note == n.id;
      final d = DateTime.fromMillisecondsSinceEpoch(n.updated);
      return GestureDetector(
        onSecondaryTapDown: (det) => _menu(context, n, det.globalPosition),
        onLongPressStart: (det) => _menu(context, n, det.globalPosition),
        child: ListTile(
          selected: selected,
          selectedTileColor: colors.accent.withValues(alpha: 0.14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          title: Row(children: [
            Expanded(child: Text(n.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
            if (n.pinned) Padding(padding: const EdgeInsets.only(left: 4), child: Icon(Icons.push_pin, size: 14, color: colors.accent)),
          ]),
          subtitle: Text(formatTime(d), maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: () => widget.onOpen != null ? widget.onOpen!(n.id) : widget.state.selectNote(n.id),
        ),
      );
    }

    final column = Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
        child: Row(children: [
          Expanded(
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 150),
              opacity: _searchFocus.hasFocus ? 1 : 0.55,
              child: TextField(
                controller: search,
                focusNode: _searchFocus,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search, size: 18),
                  // Some a dica ao focar, deixando só o cursor (item 8.1).
                  hintText: _searchFocus.hasFocus ? null : 'Buscar nota...',
                  hintStyle: TextStyle(color: colors.text.withValues(alpha: 0.35)),
                  filled: true,
                  fillColor: colors.text.withValues(alpha: 0.06),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                ),
                onChanged: (v) => setState(() => widget.state.query = v),
              ),
            ),
          ),
          if (pinned.length > 1)
            IconButton(
              tooltip: 'Editar ordem das fixadas',
              onPressed: () => _editPinnedOrder(context, pinned),
              icon: Icon(Icons.swap_vert, size: 20, color: colors.text.withValues(alpha: 0.6)),
            ),
        ]),
      ),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          children: [
            ...pinned.map(tile),
            ...others.map(tile),
            if (notes.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Center(child: Text(widget.state.query.isEmpty ? 'Nenhuma nota' : 'Nada encontrado')),
              ),
          ],
        ),
      ),
    ]);
    if (!widget.wide) return column;
    return Stack(children: [
      Positioned.fill(child: column),
      Positioned(right: 16, bottom: 16, child: NewNoteFab(onPressed: widget.onNew)),
    ]);
  }

  Future<void> _menu(BuildContext context, NoteSummary n, Offset pos) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(pos & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        _menuItem('pin', n.pinned ? 'Desafixar' : 'Fixar no topo', n.pinned ? Icons.push_pin_outlined : Icons.push_pin),
        _menuItem('move', 'Mover para pasta…', Icons.drive_file_move_outlined),
        _menuItem('history', 'Histórico de versões', Icons.history),
        _menuItem('delete', 'Excluir nota', Icons.delete_outline),
      ],
    );
    if (v != null && context.mounted) {
      await noteAction(context, n.id, v, onDeleted: () {
        if (widget.state.note == n.id) widget.state.selectNote(null);
      });
    }
  }

  Future<void> _editPinnedOrder(BuildContext context, List<NoteSummary> pinned) async {
    final items = List<NoteSummary>.of(pinned);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Ordem das notas fixadas'),
          content: SizedBox(
            width: 360,
            height: 360,
            child: ReorderableListView(
              buildDefaultDragHandles: false,
              onReorder: (a, b) => setS(() {
                if (b > a) b--;
                items.insert(b, items.removeAt(a));
              }),
              children: [
                for (var i = 0; i < items.length; i++)
                  ListTile(
                    key: ValueKey(items[i].id),
                    title: Text(items[i].title),
                    trailing: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Concluído')),
          ],
        ),
      ),
    );
    if (ok == true) AppServices.instance.repo.reorderPinned(items.map((e) => e.id).toList());
  }
}

// ---------- Navegação no celular ----------

class FoldersPage extends StatelessWidget {
  final HomeState state;
  const FoldersPage({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final repo = AppServices.instance.repo;
    return Scaffold(
      appBar: AppBar(title: const Text('Pastas'), actions: const [SyncNowButton(), SyncIndicator(compact: true)]),
      body: ListenableBuilder(
        listenable: repo,
        builder: (context, _) => FolderSidebar(
          state: state,
          onOpen: (f) {
            state.folder = f;
            Navigator.push(context, MaterialPageRoute(builder: (_) => NotesPage(state: state)));
          },
        ),
      ),
    );
  }
}

class NotesPage extends StatelessWidget {
  final HomeState state;
  const NotesPage({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final repo = AppServices.instance.repo;
    final title = state.folder == null
        ? 'Todas as notas'
        : state.folder!.isEmpty
            ? 'Notas'
            : repo.replica[state.folder!]?.str('name') ?? 'Pasta';
    void open(String id) =>
        Navigator.push(context, MaterialPageRoute(builder: (_) => EditorPage(noteId: id)));
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: const [SyncNowButton(), SyncIndicator(compact: true)]),
      floatingActionButton: NewNoteFab(
        onPressed: () => open(repo.createNote(folder: state.folder ?? '')),
      ),
      body: ListenableBuilder(
        listenable: repo,
        builder: (context, _) => NoteListPane(state: state, onNew: () {}, onOpen: open),
      ),
    );
  }
}

class TrashPage extends StatelessWidget {
  final HomeState state;
  const TrashPage({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final repo = AppServices.instance.repo;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Lixeira'),
        actions: [
          ListenableBuilder(
            listenable: repo,
            builder: (context, _) => repo.trashedNotes().isEmpty
                ? const SizedBox.shrink()
                : TextButton(
                    onPressed: () => _confirmEmpty(context),
                    child: const Text('Esvaziar'),
                  ),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: repo,
        builder: (context, _) {
          final trashed = repo.trashedNotes();
          if (trashed.isEmpty) {
            return Center(
              child: Text('A lixeira está vazia',
                  style: TextStyle(color: context.notesColors.text.withValues(alpha: 0.5))),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(8),
            children: [
              for (final n in trashed)
                ListTile(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  title: Text(n.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(formatTime(DateTime.fromMillisecondsSinceEpoch(n.updated))),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: 'Restaurar',
                      icon: const Icon(Icons.restore_from_trash),
                      onPressed: () => repo.restoreNote(n.id),
                    ),
                    IconButton(
                      tooltip: 'Excluir em definitivo',
                      icon: const Icon(Icons.delete_forever),
                      onPressed: () => _confirmPurge(context, n),
                    ),
                  ]),
                ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _confirmPurge(BuildContext context, NoteSummary n) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Excluir em definitivo?'),
        content: Text('A nota "${n.title}" será apagada e não poderá ser recuperada.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Excluir')),
        ],
      ),
    );
    if (ok == true) AppServices.instance.repo.purgeNote(n.id);
  }

  Future<void> _confirmEmpty(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Esvaziar a lixeira?'),
        content: const Text('Todas as notas na lixeira serão apagadas em definitivo.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Esvaziar')),
        ],
      ),
    );
    if (ok == true) AppServices.instance.repo.emptyTrash();
  }
}

class EditorPage extends StatelessWidget {
  final String noteId;
  const EditorPage({super.key, required this.noteId});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(actions: [
        IconButton(
          icon: const Icon(Icons.history),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => HistoryPage(noteId: noteId))),
        ),
        NoteActionsButton(noteId: noteId, onDeleted: () => Navigator.pop(context)),
      ]),
      body: SafeArea(child: NoteEditor(noteId: noteId)),
    );
  }
}
