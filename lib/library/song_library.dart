import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import '../score/musicxml_parser.dart';
import '../score/score.dart';

/// One song in the local library (bundled sample or imported file).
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
  final int difficulty;
  final int measures;
  final String path; // asset key (bundled) or file path (imported)
  final bool bundled;
  final DateTime added;
  double? best; // best accuracy 0..1
  bool favourite;
  int plays; // times opened for practice
  DateTime? lastPlayed;
  bool hidden; // left out of the browser unless viewing hidden songs
  Set<String> categories;

  /// Carries the user's own data (favourite, history, scores) over to a refreshed entry.
  SongEntry keepUserState(SongEntry old) => this
    ..best = old.best
    ..favourite = old.favourite
    ..plays = old.plays
    ..lastPlayed = old.lastPlayed
    ..hidden = old.hidden
    ..categories = old.categories;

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
        'best': best,
        'favourite': favourite,
        'plays': plays,
        'lastPlayed': lastPlayed?.toIso8601String(),
        'hidden': hidden,
        'categories': categories.toList(),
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
        best: (j['best'] as num?)?.toDouble(),
        favourite: j['favourite'] as bool? ?? false,
        plays: j['plays'] as int? ?? 0,
        lastPlayed: DateTime.tryParse(j['lastPlayed'] as String? ?? ''),
        hidden: j['hidden'] as bool? ?? false,
        categories: {...?(j['categories'] as List?)?.cast<String>()},
      );

  static SongEntry fromScore(String id, Score s, String path, {required bool bundled, DateTime? added}) => SongEntry(
        id: id,
        title: s.title,
        composer: s.composer,
        keyName: s.keyName,
        difficulty: s.difficulty,
        measures: s.measures.length,
        path: path,
        bundled: bundled,
        added: added ?? DateTime.now(),
      );
}

class SongLibrary extends ChangeNotifier {
  static const _samples = [
    'assets/songs/twinkle.musicxml',
    'assets/songs/ode_to_joy.musicxml',
    'assets/songs/fur_elise.musicxml',
  ];

  List<SongEntry> songs = [];
  List<String> categories = []; // user-made, sorted A–Z
  late Directory _dir;
  bool loaded = false;

  File get _index => File('${_dir.path}/library.json');

  Future<void> load() async {
    _dir = Directory('${(await getApplicationSupportDirectory()).path}/library');
    await _dir.create(recursive: true);
    if (await _index.exists()) {
      try {
        // Old indexes are a bare list of songs.
        final data = jsonDecode(await _index.readAsString());
        final list = (data is List ? data : data['songs']) as List;
        songs = list.map((e) => SongEntry.fromJson(e as Map<String, dynamic>)).toList();
        if (data is Map) categories = [...?(data['categories'] as List?)?.cast<String>()];
      } catch (e) {
        debugPrint('Library index unreadable, rebuilding: $e');
      }
    }
    // Make sure every bundled sample is present (and refreshed if regenerated).
    for (final asset in _samples) {
      final id = 'sample:${asset.split('/').last}';
      try {
        final score = parseScoreBytes((await rootBundle.load(asset)).buffer.asUint8List(), fileName: asset);
        final i = songs.indexWhere((s) => s.id == id);
        final added = i < 0 ? DateTime.now() : songs[i].added;
        final fresh = SongEntry.fromScore(id, score, asset, bundled: true, added: added);
        if (i < 0) {
          songs.add(fresh);
        } else {
          songs[i] = fresh.keepUserState(songs[i]);
        }
      } catch (e) {
        debugPrint('Sample $asset failed to load: $e');
      }
    }
    loaded = true;
    await _save();
    notifyListeners();
  }

  Future<void> _saving = Future.value();

  /// Saves the index, one write at a time so overlapping saves can't interleave.
  /// The caller sees a failed write; the queue carries on regardless.
  Future<void> _save() {
    final json = jsonEncode({'songs': songs.map((s) => s.toJson()).toList(), 'categories': categories});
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
    if (!e.bundled) {
      try {
        await File(e.path).delete();
      } catch (_) {}
    }
    await _save();
    notifyListeners();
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
    for (final c in categories) {
      if (c.toLowerCase() == key) return c;
    }
    return null;
  }
}
