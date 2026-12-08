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
  static const _samples = [
    'assets/songs/twinkle.musicxml',
    'assets/songs/ode_to_joy.musicxml',
    'assets/songs/fur_elise.musicxml',
  ];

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
    // Make sure every bundled sample is present (and refreshed if regenerated).
    for (final asset in _samples) {
      final id = 'sample:${asset.split('/').last}';
      try {
        final score = parseScoreBytes((await rootBundle.load(asset)).buffer.asUint8List(), fileName: asset);
        final fresh = SongEntry.fromScore(id, score, asset, bundled: true);
        final i = songs.indexWhere((s) => s.id == id);
        if (i < 0) {
          songs.add(fresh);
        } else {
          songs[i] = fresh..best = songs[i].best;
        }
      } catch (e) {
        debugPrint('Sample $asset failed to load: $e');
      }
    }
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
