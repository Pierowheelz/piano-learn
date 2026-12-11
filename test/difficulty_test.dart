import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/library/song_library.dart';
import 'package:piano_learn/score/difficulty.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';

import 'private_songs.dart';

/// The bundled catalogue, plus the private song pack's folders when they're checked out.
final _catalogues = [
  'assets/catalogue/public',
  if (skipWithoutPrivateSongs == null) ...privateCatalogues,
];

/// A one-staff piece in C, 4/4 at [bpm]: each bar is a list of (step, octave, type) notes.
Score _melody(List<List<(String, int, String)>> bars, {int bpm = 100, int fifths = 0}) {
  const div = {'whole': 16, 'half': 8, 'quarter': 4, 'eighth': 2, '16th': 1};
  final measures = [
    for (final (i, bar) in bars.indexed)
      '<measure number="${i + 1}">'
          '${i == 0 ? '<attributes><divisions>4</divisions><key><fifths>$fifths</fifths></key>'
              '<time><beats>4</beats><beat-type>4</beat-type></time></attributes>'
              '<sound tempo="$bpm"/>' : ''}'
          '${bar.map((n) => '<note><pitch><step>${n.$1}</step><octave>${n.$2}</octave></pitch>'
              '<duration>${div[n.$3]}</duration><type>${n.$3}</type></note>').join()}'
          '</measure>',
  ];
  return parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list>'
      '<part id="P1">${measures.join()}</part></score-partwise>');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('estimate', () {
    test('a short plain tune in quarter notes is level 1', () {
      final bar = [('C', 4, 'quarter'), ('D', 4, 'quarter'), ('E', 4, 'quarter'), ('C', 4, 'quarter')];
      expect(_melody([bar, bar, bar, [('G', 4, 'whole')]]).difficulty, 1);
    });

    test('fast sixteenths in a sharp key rate higher than the same tune slow', () {
      final slow = [('C', 4, 'quarter'), ('E', 4, 'quarter'), ('G', 4, 'quarter'), ('E', 4, 'quarter')];
      final run = [
        for (final s in ['C', 'D', 'E', 'F', 'G', 'A', 'B', 'C']) (s, s == 'C' ? 5 : 4, '16th'),
        for (final s in ['B', 'A', 'G', 'F', 'E', 'D', 'C', 'B']) (s, 4, '16th'),
      ];
      final easy = _melody(List.filled(8, slow)).difficulty;
      final hard = _melody(List.filled(8, run), bpm: 140, fifths: 4).difficulty;
      expect(hard, greaterThan(easy));
    });

    test('features of the reharmonised Mary Had a Little Lamb', () {
      final s = parseScoreBytes(File('assets/catalogue/public/mary_lamb.mxl').readAsBytesSync(), fileName: 'mary_lamb.mxl');
      final f = DifficultyFeatures.of(s);
      expect(f.right.maxChord, 4); // the reharmonised right hand
      expect(f.left, isNotNull);
      expect(f.bars, 8);
      expect(f.seconds, greaterThan(0));
    });

    // Guards the fit in docs/DIFFICULTY.md: the estimate should keep agreeing with the hand grades.
    test('agrees with the hand grades of the bundled catalogue', () {
      var total = 0, exact = 0, near = 0;
      for (final dir in _catalogues) {
        final meta = jsonDecode(File('$dir/catalogue.json').readAsStringSync()) as Map<String, dynamic>;
        for (final MapEntry(key: file, value: m) in meta.entries) {
          final s = parseScoreBytes(File('$dir/$file').readAsBytesSync(), fileName: file);
          final d = (s.difficulty - ((m as Map)['difficulty'] as int)).abs();
          total++;
          if (d == 0) exact++;
          if (d <= 1) near++;
        }
      }
      expect(total, greaterThanOrEqualTo(_catalogues.length > 1 ? 200 : 95));
      // The public songs alone fit a little less well (60 of 100 exact in December 2026).
      expect(exact / total, greaterThan(_catalogues.length > 1 ? 0.6 : 0.55), reason: '$exact of $total exact');
      expect(near / total, greaterThan(0.97), reason: '$near of $total within one level');
    });
  });

  test('every bundled song has a hand grade, and index.json uses it', () async {
    for (final dir in _catalogues) {
      final meta = jsonDecode(File('$dir/catalogue.json').readAsStringSync()) as Map<String, dynamic>;
      final index = jsonDecode(File('$dir/index.json').readAsStringSync()) as List;
      expect(index.length, meta.length, reason: dir);
      for (final e in index.cast<Map<String, dynamic>>()) {
        final grade = (meta[e['file']] as Map?)?['difficulty'];
        expect(grade, isA<int>(), reason: '${e['file']} has no hand grade');
        expect(grade, inInclusiveRange(1, 5));
        expect(e['difficulty'], grade, reason: '${e['file']}: rebuild with tool/build_catalogue.dart');
      }
    }
  });

  test('library: old ratings are replaced, the user\'s data is kept', () async {
    final dir = await Directory.systemTemp.createTemp('difficulty_test');
    addTearDown(() => dir.delete(recursive: true));
    await Directory('${dir.path}/library').create();
    final imported = File('${dir.path}/library/1.musicxml');
    await File('assets/catalogue/public/twinkle.musicxml').copy(imported.path);
    Map<String, Object?> entry(String id, String path, bool bundled) => {
          'id': id, 'title': 'x', 'composer': null, 'keyName': 'C major', 'difficulty': 5, 'measures': 1, //
          'path': path, 'bundled': bundled, 'added': '2026-01-01T00:00:00.000', 'favourite': true, 'plays': 3,
        };
    // An index saved before difficultyVersion existed, with stale ratings.
    await File('${dir.path}/library/library.json').writeAsString(jsonEncode({
      'songs': [
        entry('cat:public/frere_jacques.mxl', 'assets/catalogue/public/frere_jacques.mxl', true),
        entry('file:1', imported.path, false),
      ],
      'categories': [],
    }));
    final lib = SongLibrary();
    await lib.load(dir: dir);
    final frere = lib.songs.firstWhere((s) => s.id == 'cat:public/frere_jacques.mxl');
    expect(frere.difficulty, 1); // its hand grade
    expect(frere.favourite, isTrue);
    final mine = lib.songs.firstWhere((s) => s.id == 'file:1');
    expect(mine.difficulty, (await lib.loadScore(mine)).difficulty);
    expect(mine.difficulty, isNot(5));
    expect(mine.plays, 3);
    final saved = jsonDecode(await File('${dir.path}/library/library.json').readAsString()) as Map;
    expect(saved['difficultyVersion'], SongLibrary.difficultyVersion);
  });
}
