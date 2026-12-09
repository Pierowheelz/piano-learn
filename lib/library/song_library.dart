import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import '../score/musicxml_parser.dart';
import '../score/score.dart';

/// One song in the local library (bundled catalogue song or imported file).
class SongEntry {
  SongEntry({
    required this.id,
    required this.title,
    required this.composer,
    required this.keyName,
    required this.difficulty,
    required this.measures,
    required this.path,
    required this.bundled,
    required this.added,
    this.builtInCategories = const [],
    this.best,
    this.favourite = false,
    this.plays = 0,
    this.lastPlayed,
    this.hidden = false,
    Set<String>? categories,
  }) : categories = categories ?? {};

  final String id;
  String title; // editable for imported songs
  String? composer;
  final String keyName;
  int difficulty; // hand grade for bundled songs; estimated from the notes for imports
  final int measures;
  final String path; // asset key (bundled) or file path (imported)
  final bool bundled;
  final DateTime added;
  final List<String> builtInCategories; // catalogue sections; empty for imports
  double? best; // best accuracy 0..1
  bool favourite;
  int plays; // times opened for practice
  DateTime? lastPlayed;
  bool hidden; // left out of the browser unless viewing hidden songs
  Set<String> categories; // the user's own categories

  /// Catalogue sections plus the user's own categories.
  Iterable<String> get allCategories => {...builtInCategories, ...categories};

  /// [allCategories] A–Z, as the list shows and sorts them.
  String get categoryLabel => (allCategories.toList()..sort()).join(', ');

  /// Carries the user's own data (favourite, history, scores) over to a refreshed entry.
  SongEntry keepUserState(SongEntry? old) => old == null
      ? this
      : (this
        ..best = old.best
        ..favourite = old.favourite
        ..plays = old.plays
        ..lastPlayed = old.lastPlayed
        ..hidden = old.hidden
        ..categories = old.categories);

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'composer': composer,
        'keyName': keyName,
        'difficulty': difficulty,
        'measures': measures,
        'path': path,
        'bundled': bundled,
        'added': added.toIso8601String(),
        'categories': builtInCategories,
        'best': best,
        'favourite': favourite,
        'plays': plays,
        'lastPlayed': lastPlayed?.toIso8601String(),
        'hidden': hidden,
        'userCategories': categories.toList(),
      };

  static SongEntry fromJson(Map<String, dynamic> j) => SongEntry(
        id: j['id'] as String,
        title: j['title'] as String,
        composer: j['composer'] as String?,
        keyName: j['keyName'] as String,
        difficulty: j['difficulty'] as int,
        measures: j['measures'] as int,
        path: j['path'] as String,
        bundled: j['bundled'] as bool,
        added: DateTime.parse(j['added'] as String),
        builtInCategories: [...?(j['categories'] as List?)?.cast<String>()],
        best: (j['best'] as num?)?.toDouble(),
        favourite: j['favourite'] as bool? ?? false,
        plays: j['plays'] as int? ?? 0,
        lastPlayed: DateTime.tryParse(j['lastPlayed'] as String? ?? ''),
        hidden: j['hidden'] as bool? ?? false,
        categories: {...?(j['userCategories'] as List?)?.cast<String>()},
      );

  static SongEntry fromScore(String id, Score s, String path, {required bool bundled}) => SongEntry(
        id: id,
        title: s.title,
        composer: s.composer,
        keyName: s.keyName,
        difficulty: s.difficulty,
        measures: s.measures.length,
        path: path,
        bundled: bundled,
        added: DateTime.now(),
      );
}

class SongLibrary extends ChangeNotifier {
  /// Bundled catalogue folders; each has an index.json written by
  /// tool/build_catalogue.dart.
  static const _catalogues = ['assets/catalogue/public', 'assets/catalogue/church', 'assets/catalogue/soundtracks'];
  static const _catalogueOrder = ['Church', 'Hymns', 'Christmas', 'Classical', 'Folk', 'Kids'];

  /// Bump when the difficulty estimate changes, so imported songs are re-rated once on the next launch.
  static const difficultyVersion = 2;

  List<SongEntry> songs = [];
  List<String> categories = []; // user-made, sorted A–Z
  late Directory _dir;
  bool loaded = false;

  File get _index => File('${_dir.path}/library.json');

  /// Catalogue sections present in the library, in display order.
  List<String> get catalogueCategories {
    final present = {for (final s in songs) ...s.builtInCategories};
    return [
      ..._catalogueOrder.where(present.contains),
      ...(present.difference(_catalogueOrder.toSet()).toList()..sort()),
    ];
  }

  Future<void> load({Directory? dir}) async {
    _dir = Directory('${(dir ?? await getApplicationSupportDirectory()).path}/library');
    await _dir.create(recursive: true);
    var savedVersion = 1; // indexes from before difficultyVersion was saved
    if (await _index.exists()) {
      try {
        // Older indexes are a bare list of songs.
        final data = jsonDecode(await _index.readAsString());
        final list = (data is List ? data : data['songs']) as List;
        songs = list.map((e) => SongEntry.fromJson(e as Map<String, dynamic>)).toList();
        if (data is Map) categories = [...?(data['categories'] as List?)?.cast<String>()];
        if (data is Map) savedVersion = data['difficultyVersion'] as int? ?? 1;
      } catch (e) {
        debugPrint('Library index unreadable, rebuilding: $e');
      }
    }
    if (savedVersion != difficultyVersion) await _reestimateImports();
    // Replace bundled entries with the current catalogue, keeping the user's data for each song.
    final old = {for (final s in songs) s.id: s};
    final bundled = <SongEntry>[];
    for (final dir in _catalogues) {
      try {
        final list = jsonDecode(await rootBundle.loadString('$dir/index.json')) as List;
        for (final e in list.cast<Map<String, dynamic>>()) {
          bundled.add(SongEntry(
            id: e['id'] as String,
            title: e['title'] as String,
            composer: e['composer'] as String?,
            keyName: e['keyName'] as String,
            difficulty: e['difficulty'] as int,
            measures: e['measures'] as int,
            path: '$dir/${e['file']}',
            bundled: true,
            added: DateTime(2026),
            builtInCategories: [...(e['categories'] as List).cast<String>()],
          ).keepUserState(old[e['id']]));
        }
      } catch (e) {
        debugPrint('Catalogue $dir not loaded: $e');
      }
    }
    songs = [...bundled, ...songs.where((s) => !s.bundled)];
    loaded = true;
    await _save();
    notifyListeners();
  }

  /// Re-rates imported songs with the current estimate (bundled songs get theirs from the catalogue).
  Future<void> _reestimateImports() async {
    for (final s in songs.where((s) => !s.bundled)) {
      try {
        s.difficulty = (await loadScore(s)).difficulty;
      } catch (e) {
        debugPrint('Could not re-rate ${s.path}: $e'); // keeps its old rating
      }
    }
  }

  Future<void> _saving = Future.value();

  /// Saves the index, one write at a time so overlapping saves can't interleave.
  /// The caller sees a failed write; the queue carries on regardless.
  Future<void> _save() {
    final json = jsonEncode({
      'songs': songs.map((s) => s.toJson()).toList(),
      'categories': categories,
      'difficultyVersion': difficultyVersion,
    });
    final write = _saving.then((_) => _index.writeAsString(json));
    _saving = write.then((_) {}, onError: (Object e) => debugPrint('Library index save failed: $e'));
    return write;
  }

  Future<void> _changed() async {
    notifyListeners();
    try {
      await _save();
    } catch (_) {} // already logged by the save queue
  }

  /// Validates and copies an imported file into the library.
  Future<SongEntry> import(Uint8List bytes, String fileName) async {
    final score = parseScoreBytes(bytes, fileName: fileName);
    if (score.notes.isEmpty) throw ScoreFormatException('No notes found in $fileName');
    final ext = fileName.toLowerCase().endsWith('.mxl') ? 'mxl' : 'musicxml';
    final id = 'file:${DateTime.now().microsecondsSinceEpoch}';
    final file = File('${_dir.path}/${id.substring(5)}.$ext');
    await file.writeAsBytes(bytes);
    final entry = SongEntry.fromScore(id, score, file.path, bundled: false);
    songs.add(entry);
    await _save();
    notifyListeners();
    return entry;
  }

  Future<Score> loadScore(SongEntry e) async {
    final bytes = e.bundled ? (await rootBundle.load(e.path)).buffer.asUint8List() : await File(e.path).readAsBytes();
    return parseScoreBytes(bytes, fileName: e.path.split(RegExp(r'[/\\]')).last);
  }

  Future<void> remove(SongEntry e) async {
    songs.remove(e);
    notifyListeners();
    try {
      await _save();
    } catch (_) {
      return; // logged by the save queue; keep the file so the old index still opens it
    }
    if (!e.bundled) {
      try {
        await File(e.path).delete();
      } catch (_) {}
    }
  }

  Future<void> recordResult(SongEntry e, double accuracy) async {
    if ((e.best ?? -1) >= accuracy) return;
    e.best = accuracy;
    await _changed();
  }

  Future<void> toggleFavourite(SongEntry e) {
    e.favourite = !e.favourite;
    return _changed();
  }

  Future<void> markPlayed(SongEntry e) {
    e.plays++;
    e.lastPlayed = DateTime.now();
    return _changed();
  }

  /// Renames an imported song (bundled samples are refreshed from their files on every launch).
  Future<void> updateDetails(SongEntry e, {required String title, String? composer}) {
    e.title = title;
    e.composer = composer;
    return _changed();
  }

  Future<void> toggleHidden(SongEntry e) {
    e.hidden = !e.hidden;
    return _changed();
  }

  Future<void> setCategories(SongEntry e, Set<String> categories) {
    e.categories = {...categories};
    return _changed();
  }

  /// Adds a category (saved in the background), or returns the existing one with the same name ignoring case.
  /// A catalogue section's name gives that section, so songs can be added to it too.
  String addCategory(String name) {
    final existing = _findCategory(name);
    if (existing != null) return existing;
    categories = [...categories, name.trim()]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    _changed();
    return name.trim();
  }

  /// Renames a category on every song in it. Returns false if [to] is already taken.
  Future<bool> renameCategory(String from, String to) async {
    to = to.trim();
    final clash = _findCategory(to);
    if (clash != null && clash != from) return false;
    categories = [for (final c in categories) c == from ? to : c]
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    for (final s in songs) {
      if (s.categories.remove(from)) s.categories.add(to);
    }
    await _changed();
    return true;
  }

  /// Deletes a category. Its songs stay in the library.
  Future<void> deleteCategory(String name) {
    categories = [...categories]..remove(name);
    for (final s in songs) {
      s.categories.remove(name);
    }
    return _changed();
  }

  String? _findCategory(String name) {
    final key = name.trim().toLowerCase();
    for (final c in [...catalogueCategories, ...categories]) {
      if (c.toLowerCase() == key) return c;
    }
    return null;
  }
}
