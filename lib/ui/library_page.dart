import 'dart:io';

import 'dart:ui' show PointerDeviceKind;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../library/song_library.dart';
import '../library/song_query.dart';
import 'connection_panel.dart';
import 'free_play_page.dart';
import 'library_transfer_dialog.dart';
import 'play_page.dart';
import 'practice_stats.dart';
import 'song_progress.dart';
import 'versions_menu.dart';

const _sortPref = 'library.sort';
const _sortDescendingPref = 'library.sortDescending';
const _listViewPref = 'library.listView';

/// Below this width the sidebar turns into a row of chips.
const _sidebarBreakpoint = 840.0;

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
  late SongSort _sort;
  late bool _descending;
  late bool _listView;
  bool _importing = false;
  final _expanded = <String>{}; // variant keys of groups opened in the list

  void _toggleGroup(String key) => setState(() => _expanded.contains(key) ? _expanded.remove(key) : _expanded.add(key));

  SongLibrary get library => widget.services.library;

  @override
  void initState() {
    super.initState();
    final prefs = widget.services.prefs;
    _sort = SongSort.values.asNameMap()[prefs.getString(_sortPref)] ?? SongSort.title;
    _descending = prefs.getBool(_sortDescendingPref) ?? _sort.descendingFirst;
    _listView = prefs.getBool(_listViewPref) ?? true;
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

  /// Picking the current sort again flips its direction.
  void _setSort(SongSort s) {
    setState(() {
      _descending = s == _sort ? !_descending : s.descendingFirst;
      _sort = s;
    });
    widget.services.prefs
      ..setString(_sortPref, s.name)
      ..setBool(_sortDescendingPref, _descending);
  }

  void _setListView(bool list) {
    setState(() => _listView = list);
    widget.services.prefs.setBool(_listViewPref, list);
  }

  void _clearSearchAndFilters() {
    _search.clear();
    _setFilter(_filter.cleared());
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
        dialogTitle: 'Import MusicXML or a library export',
        type: Platform.isAndroid ? FileType.any : FileType.custom,
        allowedExtensions: Platform.isAndroid ? null : ['musicxml', 'xml', 'mxl', 'zip'],
      );
      if (files.isEmpty) return;
      final f = files.first;
      final bytes = await f.xFile.readAsBytes();
      if (f.name.toLowerCase().endsWith('.zip')) {
        if (!mounted) return;
        final message = await importPackFlow(context, widget.services, bytes);
        if (message != null && mounted) _toast(message);
        return;
      }
      final entry = await library.import(bytes, f.name);
      if (mounted) _toast('Added "${entry.title}"');
    } catch (e) {
      if (mounted) _toast('Import failed: $e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _export() async {
    try {
      final message = await exportLibraryFlow(context, widget.services);
      if (message != null && mounted) _toast(message);
    } catch (e) {
      if (mounted) _toast('Export failed: $e');
    }
  }

  void _open(SongEntry song) {
    library.markPlayed(song);
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayPage(services: widget.services, source: PlaySource.song(widget.services, song))));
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
      message: '"${song.title}", its best score and its run history will be removed from your library.',
      action: 'Remove',
    );
    if (!ok) return;
    await library.remove(song);
    await widget.services.progress.forget(song.id);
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
    if (name == null || !mounted) return;
    _setFilter(_filter.inScope(SongScope.category, library.addCategory(name)));
  }

  Future<void> _renameCategory(String category) async {
    final name = await _askName(title: 'Rename category', initial: category, action: 'Rename');
    if (name == null || name == category) return;
    if (!await library.renameCategory(category, name)) {
      if (mounted) _toast('There is already a category called "$name"');
      return;
    }
    if (mounted) _setFilter(_filter.inScope(SongScope.category, name));
  }

  Future<void> _deleteCategory(String category) async {
    final ok = await _confirm(
      title: 'Delete "$category"?',
      message: 'The category is removed. Its songs stay in your library.',
      action: 'Delete',
    );
    if (!ok) return;
    await library.deleteCategory(category);
    if (mounted) _setFilter(_filter.inScope(SongScope.all));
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

  /// The ⋮ menu shared by cards and list rows.
  Widget _songMenu(SongEntry s) => PopupMenuButton<void>(
    tooltip: 'More',
    itemBuilder: (_) => [
      PopupMenuItem(
        onTap: () => showSongProgress(context, progress: widget.services.progress, songId: s.id, title: s.title),
        child: const Text('Progress…'),
      ),
      PopupMenuItem(onTap: () => _editCategories(s), child: const Text('Categories…')),
      PopupMenuItem(onTap: () => _toggleHidden(s), child: Text(s.hidden ? 'Unhide' : 'Hide')),
      if (!s.bundled) ...[
        PopupMenuItem(onTap: () => _edit(s), child: const Text('Edit details')),
        PopupMenuItem(onTap: () => _remove(s), child: const Text('Remove')),
      ],
    ],
  );

  /// Everything the sidebar (or the chip row on narrow screens) offers.
  ({List<_ScopeItem> library, List<_ScopeItem> catalogue, List<_ScopeItem> mine}) _scopes() {
    final f = _filter;
    _ScopeItem item(String label, IconData icon, SongScope scope, [String? category]) {
      final target = f.inScope(scope, category);
      return _ScopeItem(
        label: label,
        icon: icon,
        count: library.songs.where(target.inScopeOf).length,
        selected: f.scope == scope && f.category == category,
        onTap: () => _setFilter(target),
      );
    }

    final imports = item('My imports', Icons.upload_file_outlined, SongScope.imports);
    final hidden = item('Hidden', Icons.visibility_off_outlined, SongScope.hidden);
    return (
      library: [
        item('All songs', Icons.library_music_outlined, SongScope.all),
        if (imports.count > 0 || imports.selected) imports,
        if (hidden.count > 0 || hidden.selected) hidden,
      ],
      catalogue: [
        for (final c in library.catalogueCategories) item(c, Icons.label_outline, SongScope.category, c),
      ],
      mine: [for (final c in library.categories) item(c, Icons.folder_outlined, SongScope.category, c)],
    );
  }

  String get _scopeLabel => switch (_filter.scope) {
    SongScope.all => 'All songs',
    SongScope.imports => 'My imports',
    SongScope.hidden => 'Hidden',
    SongScope.category => _filter.category!,
  };

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.keyF, control: true): _searchFocus.requestFocus},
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
              PracticeTimeButton(progress: widget.services.progress),
              ThemeToggle(widget.services),
              ConnectionChip(midi: widget.services.midi),
              const SizedBox(width: 16),
            ],
          ),
          endDrawer: ConnectionPanel(midi: widget.services.midi),
          floatingActionButton: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
            FloatingActionButton.small(
              heroTag: 'export',
              tooltip: 'Export library',
              onPressed: _export,
              child: const Icon(Icons.ios_share),
            ),
            const SizedBox(height: 12),
            FloatingActionButton.extended(
              heroTag: 'import',
              onPressed: _importing ? null : _import,
              icon: _importing
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.file_open),
              label: const Text('Import'),
            ),
          ]),
          body: ListenableBuilder(
            listenable: library,
            builder: (context, _) {
              if (!library.loaded) return const Center(child: CircularProgressIndicator());
              final songs = groupVariants(browseSongs(library.songs, _filter, _sort, descending: _descending));
              final scopes = _scopes();
              return LayoutBuilder(builder: (context, constraints) {
                if (constraints.maxWidth < _sidebarBreakpoint) return _main(songs, scopes, narrow: true);
                return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  SizedBox(
                    width: 248,
                    child: _Sidebar(
                      library: scopes.library,
                      catalogue: scopes.catalogue,
                      mine: scopes.mine,
                      onNewCategory: _newCategory,
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: _main(songs, scopes, narrow: false)),
                ]);
              });
            },
          ),
        ),
      ),
    );
  }

  /// List rows: each group's lead, followed by its other variants when the group is expanded.
  List<_Row> _rows(List<SongGroup> groups) => [
    for (final g in groups)
      if (g.others.isEmpty)
        (song: g.lead, label: null, versions: 1, group: null, child: false, expanded: false)
      else if ((variantKey(g.lead.title), [g.lead, ...g.others]) case (final key, final all)) ...[
        (song: g.lead, label: variantLabel(g.lead, all), versions: all.length, group: key, child: false,
            expanded: _expanded.contains(key)),
        if (_expanded.contains(key))
          for (final o in g.others)
            (song: o, label: variantLabel(o, all), versions: 1, group: null, child: true, expanded: false),
      ],
  ];

  Widget _main(
    List<SongGroup> songs,
    ({List<_ScopeItem> library, List<_ScopeItem> catalogue, List<_ScopeItem> mine}) scopes, {
    required bool narrow,
  }) {
    final f = _filter;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _search,
              focusNode: _searchFocus,
              textInputAction: TextInputAction.search,
              // Flutter only unfocuses on outside taps for mouse input; on
              // touch the keyboard would otherwise stay up.
              onTapOutside: (_) => _searchFocus.unfocus(),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search),
                hintText: 'Search title, composer, key or category',
                border: const OutlineInputBorder(),
                suffixIcon: f.query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _search.clear();
                          _setFilter(_filter.copyWith(query: ''));
                        },
                      ),
              ),
              onChanged: (v) => _setFilter(_filter.copyWith(query: v)),
            ),
          ),
          const SizedBox(width: 12),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: true, icon: Icon(Icons.view_list), tooltip: 'List'),
              ButtonSegment(value: false, icon: Icon(Icons.grid_view), tooltip: 'Cards'),
            ],
            selected: {_listView},
            onSelectionChanged: (v) => _setListView(v.first),
          ),
        ]),
      ),
      if (narrow)
        SizedBox(
          height: 40,
          // Let a mouse drag the row too (narrow desktop windows).
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 24), children: [
              for (final s in [...scopes.library, ...scopes.catalogue, ...scopes.mine])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    avatar: Icon(s.icon, size: 18),
                    label: Text('${s.label}  ${s.count}'),
                    showCheckmark: false,
                    selected: s.selected,
                    onSelected: (_) => s.onTap(),
                  ),
                ),
              ActionChip(
                avatar: const Icon(Icons.create_new_folder_outlined, size: 18),
                label: const Text('New category'),
                onPressed: _newCategory,
              ),
            ]),
          ),
        ),
      Padding(
        padding: EdgeInsets.fromLTRB(24, narrow ? 8 : 0, 24, 0),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilterChip(
            avatar: Icon(f.favouritesOnly ? Icons.favorite : Icons.favorite_border, size: 18),
            label: const Text('Favourites'),
            showCheckmark: false,
            selected: f.favouritesOnly,
            onSelected: (v) => _setFilter(_filter.copyWith(favouritesOnly: v)),
          ),
          _difficultyChip(),
          _MenuChip<SongProgress>(
            icon: Icons.trending_up,
            value: f.progress,
            options: SongProgress.values,
            labelOf: (p) => p.label,
            active: f.progress != SongProgress.any,
            onChanged: (p) => _setFilter(_filter.copyWith(progress: p)),
          ),
          if (f.hasFilters)
            ActionChip(
              avatar: const Icon(Icons.filter_alt_off, size: 18),
              label: const Text('Clear filters'),
              onPressed: () => _setFilter(SongFilter(query: f.query, scope: f.scope, category: f.category)),
            ),
        ]),
      ),
      Padding(padding: const EdgeInsets.fromLTRB(24, 4, 12, 4), child: _resultBar(songs.length)),
      Expanded(
        child: songs.isEmpty
            ? _emptyState()
            : _listView
                ? _SongTable(
                    rows: _rows(songs),
                    sort: _sort,
                    descending: _descending,
                    onSort: _setSort,
                    onToggleGroup: _toggleGroup,
                    onOpen: _open,
                    onFavourite: library.toggleFavourite,
                    menuFor: _songMenu,
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(24, 4, 24, 96),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 380,
                      mainAxisExtent: 184,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                    ),
                    itemCount: songs.length,
                    itemBuilder: (context, i) {
                      final (lead: s, :others) = songs[i];
                      return _SongCard(
                        // A different group at this spot gets a fresh card, so an open versions menu never
                        // shows another song's versions.
                        key: ValueKey(variantKey(s.title)),
                        song: s,
                        onOpen: () => _open(s),
                        onFavourite: () => library.toggleFavourite(s),
                        menu: _songMenu(s),
                        versions: others.isEmpty
                            ? null
                            : VersionsMenu(
                                variants: [s, ...others],
                                current: s,
                                onPick: _open,
                                onFavourite: library.toggleFavourite,
                                builder: (context, controller) => _VersionsPill(
                                  label: '${others.length + 1}',
                                  tooltip: '${others.length + 1} versions',
                                  icon: Icons.expand_more,
                                  onTap: () => controller.isOpen ? controller.close() : controller.open(),
                                ),
                              ),
                      );
                    },
                  ),
      ),
    ]);
  }

  Widget _difficultyChip() {
    final selected = _filter.difficulties.toList()..sort();
    return MenuAnchor(
      menuChildren: [
        for (var d = 1; d <= 5; d++)
          CheckboxMenuButton(
            value: _filter.difficulties.contains(d),
            closeOnActivate: false,
            onChanged: (_) => _setFilter(_filter.toggleDifficulty(d)),
            child: Text('★' * d + '☆' * (5 - d)),
          ),
      ],
      builder: (context, controller, _) => FilterChip(
        avatar: const Icon(Icons.star_outline, size: 18),
        label: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(selected.isEmpty ? 'Difficulty' : 'Difficulty ${selected.join(', ')}'),
          const Icon(Icons.arrow_drop_down, size: 18),
        ]),
        showCheckmark: false,
        selected: selected.isNotEmpty,
        onSelected: (_) => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }

  Widget _resultBar(int count) {
    final theme = Theme.of(context);
    final category = _filter.category;
    final mine = category != null && library.categories.contains(category);
    return SizedBox(
      height: 40,
      child: Row(children: [
        Flexible(
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: _scopeLabel, style: const TextStyle(fontWeight: FontWeight.bold)),
              TextSpan(text: '  ·  $count ${count == 1 ? 'song' : 'songs'}'),
            ]),
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        if (mine)
          PopupMenuButton<void>(
            tooltip: 'Category options',
            iconSize: 20,
            itemBuilder: (_) => [
              PopupMenuItem(onTap: () => _renameCategory(category), child: const Text('Rename category')),
              PopupMenuItem(onTap: () => _deleteCategory(category), child: const Text('Delete category')),
            ],
          ),
        const Spacer(),
        // In the list, the column headers sort.
        if (!_listView)
          MenuAnchor(
            menuChildren: [
              for (final s in SongSort.values)
                MenuItemButton(
                  leadingIcon: Icon(s == _sort ? (_descending ? Icons.arrow_downward : Icons.arrow_upward) : null),
                  onPressed: () => _setSort(s),
                  child: Text(s.label),
                ),
            ],
            builder: (context, controller, _) => TextButton.icon(
              icon: Icon(_descending ? Icons.arrow_downward : Icons.arrow_upward),
              label: Text(_sort.label),
              onPressed: () => controller.isOpen ? controller.close() : controller.open(),
            ),
          ),
      ]),
    );
  }

  Widget _emptyState() {
    final theme = Theme.of(context);
    final f = _filter;
    final inScope = library.songs.where(f.inScopeOf);
    final canClear = f.query.isNotEmpty || f.hasFilters;
    final (icon, message) = switch (f) {
      SongFilter(scope: SongScope.hidden) when inScope.isEmpty => (Icons.visibility_outlined, 'No hidden songs.'),
      SongFilter(scope: SongScope.imports) when inScope.isEmpty => (
        Icons.upload_file_outlined,
        'No imported songs yet. Use Import to add MusicXML files or a song pack.',
      ),
      SongFilter(scope: SongScope.category, :final category) when inScope.isEmpty => (
        Icons.folder_open,
        'Nothing in "$category" yet. Use a song\'s ⋮ menu › Categories to add it.',
      ),
      SongFilter(favouritesOnly: true) when !inScope.any((s) => s.favourite) => (
        Icons.favorite_border,
        'No favourites here yet. Tap the heart on a song to add it.',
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
          if (canClear) ...[
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _clearSearchAndFilters, child: const Text('Clear search and filters')),
          ],
        ]),
      ),
    );
  }
}

/// One entry in the sidebar: a part of the library and how many songs it has.
class _ScopeItem {
  const _ScopeItem({
    required this.label,
    required this.icon,
    required this.count,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final IconData icon;
  final int count;
  final bool selected;
  final VoidCallback onTap;
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.library, required this.catalogue, required this.mine, required this.onNewCategory});
  final List<_ScopeItem> library;
  final List<_ScopeItem> catalogue;
  final List<_ScopeItem> mine;
  final VoidCallback onNewCategory;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget header(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(text, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    );
    Widget tile(_ScopeItem s) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        shape: const StadiumBorder(),
        selected: s.selected,
        selectedTileColor: theme.colorScheme.secondaryContainer,
        selectedColor: theme.colorScheme.onSecondaryContainer,
        leading: Icon(s.icon, size: 20),
        title: Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: Text('${s.count}', style: theme.textTheme.labelMedium),
        onTap: s.onTap,
      ),
    );
    return ListView(padding: const EdgeInsets.only(bottom: 96), children: [
      header('Library'),
      ...library.map(tile),
      if (catalogue.isNotEmpty) ...[header('Catalogue'), ...catalogue.map(tile)],
      header('My categories'),
      ...mine.map(tile),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.create_new_folder_outlined),
            label: const Text('New category'),
            onPressed: onNewCategory,
          ),
        ),
      ),
    ]);
  }
}

/// A list column: which sort its header applies, its width, and the narrowest screen that shows it.
typedef _Column = ({SongSort sort, String label, int flex, double width, double minWidth});

const List<_Column> _columns = [
  (sort: SongSort.title, label: 'Title', flex: 5, width: 0, minWidth: 0),
  (sort: SongSort.composer, label: 'Composer', flex: 3, width: 0, minWidth: 460),
  (sort: SongSort.category, label: 'Category', flex: 2, width: 0, minWidth: 980),
  (sort: SongSort.key, label: 'Key', flex: 0, width: 112, minWidth: 740),
  (sort: SongSort.difficulty, label: 'Difficulty', flex: 0, width: 104, minWidth: 560),
  (sort: SongSort.length, label: 'Bars', flex: 0, width: 64, minWidth: 1080),
  (sort: SongSort.best, label: 'Best', flex: 0, width: 72, minWidth: 640),
  (sort: SongSort.lastPlayed, label: 'Last played', flex: 0, width: 116, minWidth: 860),
];

/// One list row. A group's lead carries the variant count; its other variants follow as child rows.
typedef _Row = ({SongEntry song, String? label, int versions, String? group, bool child, bool expanded});

/// The small "2 ▾" pill that opens a song's other versions.
class _VersionsPill extends StatelessWidget {
  const _VersionsPill({required this.label, required this.icon, required this.onTap, required this.tooltip});
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pill = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      // The padding widens the touch target around the 24px pill.
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        child: Container(
          height: 24,
          padding: const EdgeInsets.only(left: 8, right: 4),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: theme.textTheme.labelMedium),
            Icon(icon, size: 16),
          ]),
        ),
      ),
    );
    return Tooltip(message: tooltip, child: pill);
  }
}

/// The list view: one row per song, with sortable column headers. Less important columns drop off
/// as the space narrows.
class _SongTable extends StatelessWidget {
  const _SongTable({
    required this.rows,
    required this.sort,
    required this.descending,
    required this.onSort,
    required this.onToggleGroup,
    required this.onOpen,
    required this.onFavourite,
    required this.menuFor,
  });

  final List<_Row> rows;
  final SongSort sort;
  final bool descending;
  final ValueChanged<SongSort> onSort;
  final ValueChanged<String> onToggleGroup;
  final ValueChanged<SongEntry> onOpen;
  final ValueChanged<SongEntry> onFavourite;
  final Widget Function(SongEntry) menuFor;

  static Widget _cell(_Column c, Widget child) {
    final padded = Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: child);
    return c.flex > 0 ? Expanded(flex: c.flex, child: padded) : SizedBox(width: c.width, child: padded);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant);
    return LayoutBuilder(builder: (context, constraints) {
      final cols = _columns.where((c) => constraints.maxWidth >= c.minWidth).toList();

      Widget content(_Column c, _Row r) {
        Widget text(String v, [TextStyle? style]) => Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
        final s = r.song;
        final best = s.best;
        return switch (c.sort) {
          SongSort.title when r.child => Row(children: [
            const SizedBox(width: 8),
            Icon(Icons.subdirectory_arrow_right, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Flexible(child: text(r.label!, muted)),
          ]),
          SongSort.title => Row(children: [
            Flexible(
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(text: s.title),
                  if (r.label != null && r.label != variantSubtitle(s.title))
                    TextSpan(text: '  ·  ${r.label}', style: muted),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyLarge,
              ),
            ),
            if (r.group != null) ...[
              const SizedBox(width: 4),
              _VersionsPill(
                label: '${r.versions}',
                tooltip: r.expanded ? 'Hide versions' : 'Show ${r.versions} versions',
                icon: r.expanded ? Icons.expand_less : Icons.expand_more,
                onTap: () => onToggleGroup(r.group!),
              ),
            ],
          ]),
          SongSort.composer => text(s.composer ?? '—', muted),
          SongSort.category => text(s.categoryLabel, muted),
          SongSort.key => text(s.keyName),
          SongSort.difficulty => Tooltip(
            message: 'Difficulty ${s.difficulty} of 5',
            child: text('★' * s.difficulty + '☆' * (5 - s.difficulty), TextStyle(color: scheme.tertiary)),
          ),
          SongSort.length => text('${s.measures}'),
          SongSort.best => best == null
              ? text('—', muted)
              : text('${(best * 100).round()}%', TextStyle(color: best >= masteredAccuracy ? Colors.green : null)),
          SongSort.lastPlayed => text(s.lastPlayed == null ? '—' : _ago(s.lastPlayed!), muted),
          SongSort.added => const SizedBox(),
        };
      }

      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          color: scheme.surfaceContainer,
          child: Row(children: [
            const SizedBox(width: 48),
            for (final c in cols)
              _cell(
                c,
                InkWell(
                  onTap: () => onSort(c.sort),
                  child: Row(children: [
                    Flexible(
                      child: Text(c.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                              color: c.sort == sort ? scheme.primary : scheme.onSurfaceVariant)),
                    ),
                    if (c.sort == sort)
                      Icon(descending ? Icons.arrow_downward : Icons.arrow_upward, size: 16, color: scheme.primary),
                  ]),
                ),
              ),
            const SizedBox(width: 48),
          ]),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 96),
            itemExtent: 52,
            itemCount: rows.length,
            itemBuilder: (context, i) {
              final r = rows[i];
              final s = r.song;
              return InkWell(
                onTap: () => onOpen(s),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: r.child ? scheme.surfaceContainerLow : null,
                    border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(children: [
                      SizedBox(
                        width: 48,
                        child: IconButton(
                          iconSize: 20,
                          tooltip: s.favourite ? 'Remove from favourites' : 'Add to favourites',
                          icon: Icon(s.favourite ? Icons.favorite : Icons.favorite_border),
                          color: s.favourite ? Colors.pink : scheme.onSurfaceVariant,
                          onPressed: () => onFavourite(s),
                        ),
                      ),
                      for (final c in cols) _cell(c, content(c, r)),
                      SizedBox(width: 48, child: menuFor(s)),
                    ]),
                  ),
                ),
              );
            },
          ),
        ),
      ]);
    });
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
    super.key,
    required this.song,
    required this.onOpen,
    required this.onFavourite,
    required this.menu,
    this.versions,
  });
  final SongEntry song;
  final VoidCallback onOpen;
  final VoidCallback onFavourite;
  final Widget menu;
  final Widget? versions; // menu of the song's other variants, if it has any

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
              // In the header, beside the buttons, so it adds no height to the fixed-height card.
              if (versions case final v?) Padding(padding: const EdgeInsets.only(top: 4), child: v),
              IconButton(
                tooltip: song.favourite ? 'Remove from favourites' : 'Add to favourites',
                icon: Icon(song.favourite ? Icons.favorite : Icons.favorite_border),
                color: song.favourite ? Colors.pink : theme.colorScheme.onSurfaceVariant,
                onPressed: onFavourite,
              ),
              menu,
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

/// Tick the categories a song belongs to, or create new ones. Catalogue songs stay in their own sections.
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
    final fixed = widget.song.builtInCategories;
    final categories = [...widget.library.catalogueCategories, ...widget.library.categories];
    return AlertDialog(
      title: Text('Categories for "${widget.song.title}"'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              for (final c in categories)
                CheckboxListTile(
                  title: Text(c),
                  subtitle: fixed.contains(c) ? const Text('From the catalogue') : null,
                  value: fixed.contains(c) || _selected.contains(c),
                  onChanged: fixed.contains(c)
                      ? null
                      : (v) => setState(() => v == true ? _selected.add(c) : _selected.remove(c)),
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
