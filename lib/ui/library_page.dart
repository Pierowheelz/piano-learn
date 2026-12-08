import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../library/song_library.dart';
import 'connection_panel.dart';
import 'free_play_page.dart';
import 'play_page.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.services});
  final AppServices services;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  String _query = '';
  String? _category; // null = all
  bool _importing = false;

  static const _myImports = 'My imports';
  static const _order = ['Church', 'Hymns', 'Christmas', 'Classical', 'Folk', 'Kids'];

  List<String> _cats(SongEntry s) => s.bundled ? s.categories : const [_myImports];

  SongLibrary get library => widget.services.library;

  @override
  void initState() {
    super.initState();
    // First run: open the keyboard panel straight away.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.services.midi.saved == null) _scaffoldKey.currentState?.openEndDrawer();
    });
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
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Added "${entry.title}"')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Import failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _open(SongEntry song) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayPage(services: widget.services, song: song)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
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
          ThemeToggle(widget.services),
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
          final q = _query.toLowerCase();
          final present = {for (final s in library.songs) ..._cats(s)};
          final categories = [
            ..._order.where(present.contains),
            ...(present.difference({..._order, _myImports}).toList()..sort()),
            if (present.contains(_myImports)) _myImports,
          ];
          final category = categories.contains(_category) ? _category : null;
          final songs = library.songs
              .where((s) => category == null || _cats(s).contains(category))
              .where((s) => q.isEmpty || s.title.toLowerCase().contains(q) || (s.composer ?? '').toLowerCase().contains(q))
              .toList()
            ..sort((a, b) => a.difficulty != b.difficulty ? a.difficulty - b.difficulty : a.title.compareTo(b.title));
          return CustomScrollView(slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
              sliver: SliverToBoxAdapter(
                child: TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search by title or composer',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              sliver: SliverToBoxAdapter(
                child: Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final c in [null, ...categories])
                    ChoiceChip(
                      label: Text(c == null
                          ? 'All (${library.songs.length})'
                          : '$c (${library.songs.where((s) => _cats(s).contains(c)).length})'),
                      selected: category == c,
                      onSelected: (_) => setState(() => _category = c),
                    ),
                ]),
              ),
            ),
            if (songs.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('No songs match', style: theme.textTheme.bodyLarge)),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 96),
              sliver: SliverGrid.extent(
                maxCrossAxisExtent: 380,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 2.1,
                children: [for (final s in songs) _SongCard(song: s, onOpen: () => _open(s), onDelete: s.bundled ? null : () => library.remove(s))],
              ),
            ),
          ]);
        },
      ),
    );
  }
}

class _SongCard extends StatelessWidget {
  const _SongCard({required this.song, required this.onOpen, this.onDelete});
  final SongEntry song;
  final VoidCallback onOpen;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Text(song.title, style: theme.textTheme.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
              if (onDelete != null)
                PopupMenuButton<void>(
                  padding: EdgeInsets.zero,
                  itemBuilder: (_) => [PopupMenuItem(onTap: onDelete, child: const Text('Remove'))],
                ),
            ]),
            if (song.composer != null)
              Text(song.composer!, style: theme.textTheme.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
            const Spacer(),
            Wrap(spacing: 12, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('★' * song.difficulty + '☆' * (5 - song.difficulty),
                  style: TextStyle(color: theme.colorScheme.tertiary, letterSpacing: 1)),
              Text(song.keyName, style: theme.textTheme.bodySmall),
              Text('${song.measures} bars', style: theme.textTheme.bodySmall),
              if (song.best != null)
                Text('Best ${(song.best! * 100).round()}%',
                    style: theme.textTheme.bodySmall?.copyWith(color: Colors.green, fontWeight: FontWeight.bold)),
            ]),
          ]),
        ),
      ),
    );
  }
}
