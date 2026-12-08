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
    this.categories = const [],
    this.best,
  });

  final String id;
  final String title;
  final String? composer;
  final String keyName;
  final int difficulty;
  final int measures;
  final String path; // asset key (bundled) or file path (imported)
  final bool bundled;
  final DateTime added;
  final List<String> categories; // catalogue sections; empty for imports
  double? best; // best accuracy 0..1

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
        'categories': categories,
        'best': best,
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
        categories: [...?(j['categories'] as List?)?.cast<String>()],
        best: (j['best'] as num?)?.toDouble(),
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
  /// tool/build_catalogue.dart. The church folder is git-ignored and may be empty.
  static const _catalogues = ['assets/catalogue/public', 'assets/catalogue/church'];

  List<SongEntry> songs = [];
  late Directory _dir;
  bool loaded = false;

  File get _index => File('${_dir.path}/library.json');

  Future<void> load() async {
    _dir = Directory('${(await getApplicationSupportDirectory()).path}/library');
    await _dir.create(recursive: true);
    if (await _index.exists()) {
      try {
        final list = jsonDecode(await _index.readAsString()) as List;
        songs = list.map((e) => SongEntry.fromJson(e as Map<String, dynamic>)).toList();
      } catch (e) {
        debugPrint('Library index unreadable, rebuilding: $e');
      }
    }
    // Replace bundled entries with the current catalogue, keeping best scores.
    final best = {for (final s in songs) s.id: s.best};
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
            categories: [...(e['categories'] as List).cast<String>()],
            best: best[e['id']],
          ));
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

  Future<void> _save() => _index.writeAsString(jsonEncode(songs.map((s) => s.toJson()).toList()));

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
    await _save();
    notifyListeners();
  }
}
