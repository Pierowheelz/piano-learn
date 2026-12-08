import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_services.dart';
import '../library/song_library.dart';
import '../library/song_query.dart';
import 'connection_panel.dart';
import 'free_play_page.dart';
import 'play_page.dart';

const _sortPref = 'library.sort';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.services});
  final AppServices services;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  var _filter = const SongFilter();
  var _sort = SongSort.difficulty;
  bool _importing = false;

  SongLibrary get library => widget.services.library;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      final saved = SongSort.values.asNameMap()[prefs.getString(_sortPref)];
      if (saved != null && mounted) setState(() => _sort = saved);
    });
    // First run: open the keyboard panel straight away.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.services.midi.saved == null) _scaffoldKey.currentState?.openEndDrawer();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _setFilter(SongFilter f) => setState(() => _filter = f);

  void _setSort(SongSort s) {
    setState(() => _sort = s);
    SharedPreferences.getInstance().then((p) => p.setString(_sortPref, s.name));
  }

  void _clearAll() {
    _search.clear();
    _setFilter(const SongFilter());
  }

  void _toast(String message, {SnackBarAction? action}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  Future<void> _import() async {
    setState(() => _importing = true);
    try {
      final files = await FilePicker.pickFiles(
        dialogTitle: 'Import MusicXML',
        type: Platform.isAndroid ? FileType.any : FileType.custom,
        allowedExtensions: Platform.isAndroid ? null : ['musicxml', 'xml', 'mxl'],
      );
      if (files.isEmpty) return;
      final f = files.first;
      final entry = await library.import(await f.xFile.readAsBytes(), f.name);
      if (mounted) _toast('Added "${entry.title}"');
    } catch (e) {
      if (mounted) _toast('Import failed: $e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _open(SongEntry song) {
    library.markPlayed(song);
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayPage(services: widget.services, song: song)));
  }

  Future<void> _edit(SongEntry song) async {
    final result = await showDialog<({String title, String? composer})>(
      context: context,
      builder: (_) => _EditSongDialog(song: song),
    );
    if (result != null) await library.updateDetails(song, title: result.title, composer: result.composer);
  }

  Future<void> _remove(SongEntry song) async {
    final ok = await _confirm(
      title: 'Remove song?',
      message: '"${song.title}" and its best score will be removed from your library.',
      action: 'Remove',
    );
    if (ok) await library.remove(song);
  }

  void _toggleHidden(SongEntry song) {
    library.toggleHidden(song);
    _toast(
      song.hidden ? 'Hid "${song.title}"' : 'Unhid "${song.title}"',
      action: SnackBarAction(label: 'Undo', onPressed: () => library.toggleHidden(song)),
    );
  }

  Future<void> _editCategories(SongEntry song) =>
      showDialog<void>(context: context, builder: (_) => _CategoriesDialog(library: library, song: song));

  Future<void> _newCategory() async {
    final name = await _askName(title: 'New category', action: 'Create');
    if (name == null) return;
    if (mounted) _setFilter(_filter.withCategory(library.addCategory(name)));
  }

  Future<void> _renameCategory(String category) async {
    final name = await _askName(title: 'Rename category', initial: category, action: 'Rename');
    if (name == null || name == category) return;
    if (!await library.renameCategory(category, name)) {
      if (mounted) _toast('There is already a category called "$name"');
      return;
    }
    if (mounted) _setFilter(_filter.withCategory(name));
  }

  Future<void> _deleteCategory(String category) async {
    final ok = await _confirm(
      title: 'Delete "$category"?',
      message: 'The category is removed. Its songs stay in your library.',
      action: 'Delete',
    );
    if (!ok) return;
    await library.deleteCategory(category);
    if (mounted) _setFilter(_filter.withCategory(null));
  }

  Future<bool> _confirm({required String title, required String message, required String action}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
        ],
      ),
    );
    return ok == true;
  }

  Future<String?> _askName({required String title, required String action, String initial = ''}) =>
      showDialog<String>(
        context: context,
        builder: (_) => _NameDialog(title: title, action: action, initial: initial),
      );

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          _searchFocus.requestFocus();
          final field = _searchFocus.context;
          if (field != null) Scrollable.ensureVisible(field); // already focused: still bring it back on screen
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: _scaffoldKey,
          appBar: AppBar(
            title: const Text('Piano Learn'),
            actions: [
              TextButton.icon(
                icon: const Icon(Icons.piano),
                label: const Text('Free play'),
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => FreePlayPage(services: widget.services))),
              ),
              const SizedBox(width: 8),
              ConnectionChip(midi: widget.services.midi),
              const SizedBox(width: 16),
            ],
          ),
          endDrawer: ConnectionPanel(midi: widget.services.midi),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: _importing ? null : _import,
            icon: _importing
                ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.file_open),
            label: const Text('Import MusicXML'),
          ),
          body: ListenableBuilder(
            listenable: library,
            builder: (context, _) {
              if (!library.loaded) return const Center(child: CircularProgressIndicator());
              final songs = browseSongs(library.songs, _filter, _sort);
              return CustomScrollView(slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                  sliver: SliverToBoxAdapter(child: _searchAndFilters()),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 12, 4),
                  sliver: SliverToBoxAdapter(child: _resultBar(songs.length)),
                ),
                if (songs.isEmpty)
                  SliverFillRemaining(hasScrollBody: false, child: _emptyState())
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 96),
                    sliver: SliverGrid.builder(
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 380,
                        mainAxisExtent: 184,
                        mainAxisSpacing: 12,
                        crossAxisSpacing: 12,
                      ),
                      itemCount: songs.length,
                      itemBuilder: (context, i) {
                        final s = songs[i];
                        return _SongCard(
                          song: s,
                          onOpen: () => _open(s),
                          onFavourite: () => library.toggleFavourite(s),
                          onCategories: () => _editCategories(s),
                          onToggleHidden: () => _toggleHidden(s),
                          onEdit: s.bundled ? null : () => _edit(s),
                          onRemove: s.bundled ? null : () => _remove(s),
                        );
                      },
                    ),
                  ),
              ]);
            },
          ),
        ),
      ),
    );
  }

  Widget _searchAndFilters() {
    final f = _filter;
    final hiddenCount = library.songs.where((s) => s.hidden).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextField(
        controller: _search,
        focusNode: _searchFocus,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search),
          hintText: 'Search by title, composer or key',
          border: const OutlineInputBorder(),
          suffixIcon: f.query.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear search',
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    _search.clear();
                    _setFilter(f.copyWith(query: ''));
                  },
                ),
        ),
        onChanged: (v) => _setFilter(f.copyWith(query: v)),
      ),
      const SizedBox(height: 12),
      // Categories, like folders.
      Wrap(spacing: 8, runSpacing: 8, children: [
        ChoiceChip(
          avatar: const Icon(Icons.library_music_outlined, size: 18),
          label: const Text('All songs'),
          showCheckmark: false,
          selected: f.category == null,
          onSelected: (_) => _setFilter(f.withCategory(null)),
        ),
        for (final c in library.categories)
          ChoiceChip(
            avatar: Icon(f.category == c ? Icons.folder_open : Icons.folder_outlined, size: 18),
            label: Text(c),
            showCheckmark: false,
            selected: f.category == c,
            onSelected: (_) => _setFilter(f.withCategory(c)),
          ),
        ActionChip(
          avatar: const Icon(Icons.create_new_folder_outlined, size: 18),
          label: const Text('New category'),
          onPressed: _newCategory,
        ),
      ]),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        FilterChip(
          avatar: Icon(f.favouritesOnly ? Icons.favorite : Icons.favorite_border, size: 18),
          label: const Text('Favourites'),
          showCheckmark: false,
          selected: f.favouritesOnly,
          onSelected: (v) => _setFilter(f.copyWith(favouritesOnly: v)),
        ),
        for (var d = 1; d <= 5; d++)
          FilterChip(
            tooltip: 'Difficulty $d',
            label: Text('$d ★'),
            showCheckmark: false,
            selected: f.difficulties.contains(d),
            onSelected: (_) => _setFilter(f.toggleDifficulty(d)),
          ),
        _MenuChip<SongProgress>(
          icon: Icons.trending_up,
          value: f.progress,
          options: SongProgress.values,
          labelOf: (p) => p.label,
          active: f.progress != SongProgress.any,
          onChanged: (p) => _setFilter(f.copyWith(progress: p)),
        ),
        _MenuChip<SongSource>(
          icon: Icons.source_outlined,
          value: f.source,
          options: SongSource.values,
          labelOf: (s) => s.label,
          active: f.source != SongSource.all,
          onChanged: (s) => _setFilter(f.copyWith(source: s)),
        ),
        if (hiddenCount > 0 || f.hiddenOnly)
          FilterChip(
            avatar: const Icon(Icons.visibility_off_outlined, size: 18),
            label: Text('Hidden ($hiddenCount)'),
            showCheckmark: false,
            selected: f.hiddenOnly,
            onSelected: (v) => _setFilter(f.copyWith(hiddenOnly: v)),
          ),
        if (f.hasFilters)
          ActionChip(
            avatar: const Icon(Icons.filter_alt_off, size: 18),
            label: const Text('Clear filters'),
            onPressed: () => _setFilter(f.cleared()),
          ),
      ]),
    ]);
  }

  Widget _resultBar(int count) {
    final theme = Theme.of(context);
    final category = _filter.category;
    return Row(children: [
      Flexible(
        child: Text(
          '$count ${count == 1 ? 'song' : 'songs'}${category == null ? '' : ' in $category'}',
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ),
      if (category != null)
        PopupMenuButton<void>(
          tooltip: 'Category options',
          iconSize: 20,
          itemBuilder: (_) => [
            PopupMenuItem(onTap: () => _renameCategory(category), child: const Text('Rename category')),
            PopupMenuItem(onTap: () => _deleteCategory(category), child: const Text('Delete category')),
          ],
        ),
      const Spacer(),
      MenuAnchor(
        menuChildren: [
          for (final s in SongSort.values)
            MenuItemButton(
              leadingIcon: Icon(s == _sort ? Icons.check : null),
              onPressed: () => _setSort(s),
              child: Text(s.label),
            ),
        ],
        builder: (context, controller, _) => TextButton.icon(
          icon: const Icon(Icons.sort),
          label: Text(_sort.label),
          onPressed: () => controller.isOpen ? controller.close() : controller.open(),
        ),
      ),
    ]);
  }

  Widget _emptyState() {
    final theme = Theme.of(context);
    final f = _filter;
    final visible = library.songs.where((s) => s.hidden == f.hiddenOnly); // the hidden view, or everything else
    final (icon, message) = switch (f) {
      SongFilter(hiddenOnly: true) when !library.songs.any((s) => s.hidden) => (
          Icons.visibility_outlined,
          'No hidden songs.',
        ),
      SongFilter(favouritesOnly: true) when !visible.any((s) => s.favourite) => (
          Icons.favorite_border,
          'No favourites yet. Tap the heart on a song to add it.',
        ),
      SongFilter(:final category?) when !visible.any((s) => s.categories.contains(category)) => (
          Icons.folder_open,
          'Nothing in "$category" yet. Use a song\'s ⋮ menu › Categories to add it.',
        ),
      SongFilter(query: '') => (Icons.filter_alt_off, 'No songs match these filters'),
      _ => (Icons.search_off, 'No songs match your search'),
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 48, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text(message, style: theme.textTheme.bodyLarge, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: _clearAll, child: const Text('Show all songs')),
        ]),
      ),
    );
  }
}

/// A filter chip that opens a menu of choices.
class _MenuChip<T> extends StatelessWidget {
  const _MenuChip({
    required this.icon,
    required this.value,
    required this.options,
    required this.labelOf,
    required this.active,
    required this.onChanged,
  });

  final IconData icon;
  final T value;
  final List<T> options;
  final String Function(T) labelOf;
  final bool active;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      menuChildren: [
        for (final o in options)
          MenuItemButton(
            leadingIcon: Icon(o == value ? Icons.check : null),
            onPressed: () => onChanged(o),
            child: Text(labelOf(o)),
          ),
      ],
      builder: (context, controller, _) => FilterChip(
        avatar: Icon(icon, size: 18),
        label: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(labelOf(value)),
          const Icon(Icons.arrow_drop_down, size: 18),
        ]),
        showCheckmark: false,
        selected: active,
        onSelected: (_) => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}

class _SongCard extends StatelessWidget {
  const _SongCard({
    required this.song,
    required this.onOpen,
    required this.onFavourite,
    required this.onCategories,
    required this.onToggleHidden,
    this.onEdit,
    this.onRemove,
  });
  final SongEntry song;
  final VoidCallback onOpen;
  final VoidCallback onFavourite;
  final VoidCallback onCategories;
  final VoidCallback onToggleHidden;
  final VoidCallback? onEdit;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final best = song.best;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(song.title, style: theme.textTheme.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (song.composer != null)
                      Text(song.composer!, style: muted, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ]),
                ),
              ),
              IconButton(
                tooltip: song.favourite ? 'Remove from favourites' : 'Add to favourites',
                icon: Icon(song.favourite ? Icons.favorite : Icons.favorite_border),
                color: song.favourite ? Colors.pink : theme.colorScheme.onSurfaceVariant,
                onPressed: onFavourite,
              ),
              PopupMenuButton<void>(
                tooltip: 'More',
                itemBuilder: (_) => [
                  PopupMenuItem(onTap: onCategories, child: const Text('Categories…')),
                  PopupMenuItem(onTap: onToggleHidden, child: Text(song.hidden ? 'Unhide' : 'Hide')),
                  if (onEdit != null) PopupMenuItem(onTap: onEdit, child: const Text('Edit details')),
                  if (onRemove != null) PopupMenuItem(onTap: onRemove, child: const Text('Remove')),
                ],
              ),
            ]),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(spacing: 12, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Tooltip(
                    message: 'Difficulty ${song.difficulty} of 5',
                    child: Text('★' * song.difficulty + '☆' * (5 - song.difficulty),
                        style: TextStyle(color: theme.colorScheme.tertiary, letterSpacing: 1)),
                  ),
                  Text(song.keyName, style: muted),
                  Text('${song.measures} bars', style: muted),
                ]),
                const SizedBox(height: 8),
                Row(children: [
                  if (best != null) ...[
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: best,
                          minHeight: 6,
                          color: best >= masteredAccuracy ? Colors.green : theme.colorScheme.primary,
                          backgroundColor: theme.colorScheme.surfaceContainerHighest,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text('Best ${(best * 100).round()}%',
                        style: muted?.copyWith(
                            color: best >= masteredAccuracy ? Colors.green : null, fontWeight: FontWeight.bold)),
                  ] else
                    Expanded(child: Text(song.plays == 0 ? 'Not played yet' : 'No finished run yet', style: muted)),
                ]),
                if (song.lastPlayed != null) ...[
                  const SizedBox(height: 2),
                  Text('Played ${song.plays}× · last ${_ago(song.lastPlayed!)}', style: muted),
                ],
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

String _ago(DateTime t) {
  // Compare calendar dates in UTC so a daylight-saving change can't shorten a day.
  final now = DateTime.now();
  final days = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(t.year, t.month, t.day)).inDays;
  if (days <= 0) return 'today';
  if (days == 1) return 'yesterday';
  if (days < 14) return '$days days ago';
  if (days < 60) return '${days ~/ 7} weeks ago';
  return '${days ~/ 30} months ago';
}

/// Tick the categories a song belongs to, or create new ones.
class _CategoriesDialog extends StatefulWidget {
  const _CategoriesDialog({required this.library, required this.song});
  final SongLibrary library;
  final SongEntry song;

  @override
  State<_CategoriesDialog> createState() => _CategoriesDialogState();
}

class _CategoriesDialogState extends State<_CategoriesDialog> {
  late final _selected = {...widget.song.categories};
  final _newName = TextEditingController();

  @override
  void dispose() {
    _newName.dispose();
    super.dispose();
  }

  void _add() {
    final name = _newName.text.trim();
    if (name.isEmpty) return;
    final created = widget.library.addCategory(name);
    _newName.clear();
    setState(() => _selected.add(created));
  }

  @override
  Widget build(BuildContext context) {
    final categories = widget.library.categories;
    return AlertDialog(
      title: Text('Categories for "${widget.song.title}"'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (categories.isEmpty)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text('No categories yet. Create one below.'),
            )
          else
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final c in categories)
                  CheckboxListTile(
                    title: Text(c),
                    value: _selected.contains(c),
                    onChanged: (v) => setState(() => v == true ? _selected.add(c) : _selected.remove(c)),
                  ),
              ]),
            ),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _newName,
                decoration: const InputDecoration(hintText: 'New category'),
                onSubmitted: (_) => _add(),
              ),
            ),
            IconButton(tooltip: 'Add category', icon: const Icon(Icons.add), onPressed: _add),
          ]),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            widget.library.setCategories(widget.song, _selected);
            Navigator.pop(context);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Asks for a single name (new or renamed category).
class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.action, required this.initial});
  final String title;
  final String action;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 360,
        child: TextField(
          controller: _name,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name'),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _name.text.trim().isEmpty ? null : _submit, child: Text(widget.action)),
      ],
    );
  }
}

class _EditSongDialog extends StatefulWidget {
  const _EditSongDialog({required this.song});
  final SongEntry song;

  @override
  State<_EditSongDialog> createState() => _EditSongDialogState();
}

class _EditSongDialogState extends State<_EditSongDialog> {
  late final _title = TextEditingController(text: widget.song.title);
  late final _composer = TextEditingController(text: widget.song.composer ?? '');

  @override
  void dispose() {
    _title.dispose();
    _composer.dispose();
    super.dispose();
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) return;
    final composer = _composer.text.trim();
    Navigator.pop(context, (title: title, composer: composer.isEmpty ? null : composer));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit details'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: _title,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Title'),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _composer,
            decoration: const InputDecoration(labelText: 'Composer'),
            onSubmitted: (_) => _save(),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _title.text.trim().isEmpty ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
