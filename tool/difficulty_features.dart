// ignore_for_file: avoid_print
// Prints the measured difficulty features of each score (lib/score/difficulty.dart), one tab-separated row
// per file, to grade songs against the rubric in docs/DIFFICULTY.md. The `hand` column is the grade in the
// folder's catalogue.json, `est` the heuristic for imported songs.
//
//   dart run tool/difficulty_features.dart assets/catalogue/public assets/catalogue/church ...
//   dart run tool/difficulty_features.dart some/file.mxl
//   dart run tool/difficulty_features.dart --show some/file.mxl   (also prints the notes bar by bar)
import 'dart:convert';
import 'dart:io';

import 'package:piano_learn/score/difficulty.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';

void main(List<String> argv) {
  final show = argv.contains('--show');
  final args = argv.where((a) => a != '--show').toList();
  final cols = [
    'folder', 'file', 'hand', 'old', 'est', 'bars', 'secs', 'bpm', 'notes', 'ops', 'peak', //
    'rFast', 'lFast', 'lShare', 'tog', 'indep', 'rChord', 'lChord', 'rBig', 'lBig', 'span',
    'rLeap', 'lLeap', 'leap8', 'rShift', 'lShift', 'rRange', 'lRange',
    'dot', 'tup', 'sync', '16th', 'fifths', 'ook',
  ];
  print(cols.join('\t'));
  for (final a in args) {
    final dir = FileSystemEntity.isDirectorySync(a);
    final files = dir
        ? (Directory(a).listSync().whereType<File>().map((f) => f.path).where((p) => RegExp(r'\.(mxl|musicxml)$').hasMatch(p)).toList()..sort())
        : [a];
    final metaFile = File('${dir ? a : File(a).parent.path}/catalogue.json');
    final meta = metaFile.existsSync() ? jsonDecode(metaFile.readAsStringSync()) as Map<String, dynamic> : const {};
    for (final path in files) {
      final name = path.split(RegExp(r'[/\\]')).last;
      try {
        final s = parseScoreBytes(File(path).readAsBytesSync(), fileName: name);
        final f = DifficultyFeatures.of(s);
        String p(double x, [int d = 2]) => x.toStringAsFixed(d);
        final l = f.left;
        print([
          File(path).parent.path.split(RegExp(r'[/\\]')).last, name,
          (meta[name] as Map?)?['difficulty'] ?? '-', s.difficulty, estimateDifficulty(f),
          f.bars, p(f.seconds, 0), p(f.bpm, 0), f.notes, p(f.onsetsPerSecond), p(f.peakOnsetsPerSecond),
          p(f.right.fastSeconds), l == null ? '-' : p(l.fastSeconds), p(f.leftShare), p(f.together), p(f.independent),
          f.right.maxChord, l?.maxChord ?? 0,
          p(f.right.bigChords), p(l?.bigChords ?? 0), [f.right.maxSpan, l?.maxSpan ?? 0].reduce((a, b) => a > b ? a : b),
          p(f.right.leaps), l == null ? '-' : p(l.leaps), p(f.right.bigLeaps + (l?.bigLeaps ?? 0)),
          p(f.right.shifts, 1), l == null ? '-' : p(l.shifts, 1), f.right.range, l?.range ?? 0,
          p(f.dotted), p(f.tuplets), p(f.syncopated), p(f.sixteenths), f.fifths, p(f.outOfKey),
        ].join('\t'));
        if (show) _show(s);
      } catch (e) {
        stderr.writeln('FAIL $path: $e');
      }
    }
  }
}

/// One line per bar and hand: pitch + length (w h q e s t = whole..32nd, . dotted, ~ tied on, ³ tuplet),
/// chords joined with +, ` at the start marks an attack off the beat.
void _show(Score s) {
  print('  tempo ${s.tempos.map((t) => t.bpm.round()).toSet().join('/')} bpm, '
      '${s.measures.first.beats}/${s.measures.first.beatType}, ${s.keyName}');
  const len = {
    NoteValue.breve: 'W', NoteValue.whole: 'w', NoteValue.half: 'h', NoteValue.quarter: 'q', //
    NoteValue.eighth: 'e', NoteValue.sixteenth: 's', NoteValue.thirtySecond: 't', NoteValue.sixtyFourth: 'x',
  };
  for (final m in s.measures) {
    for (final staff in [0, 1]) {
      final ns = s.notes.where((n) => n.measure == m.index && n.staff == staff && n.playable);
      final byOnset = <int, List<ScoreNote>>{};
      for (final n in ns) {
        (byOnset[n.onset] ??= []).add(n);
      }
      if (byOnset.isEmpty) continue;
      final words = [
        for (final t in byOnset.keys.toList()..sort())
          () {
            final c = byOnset[t]!..sort((a, b) => a.midi - b.midi);
            final n = c.first;
            final nominal = (n.value.quarters * ticksPerQuarter * (n.dots > 0 ? 1.5 : 1)).round();
            final off = (t - s.barOrigin(m.index)) % m.beatTicks != 0 ? '`' : '';
            return '$off${c.map((n) => n.pitch).join('+')}${len[n.value]}${n.dots > 0 ? '.' : ''}'
                '${(n.duration - nominal).abs() > 2 && !n.tieStart && !n.tieStop ? '³' : ''}${n.tieStart ? '~' : ''}';
          }(),
      ];
      print('  ${m.number.padLeft(3)} ${staff == 0 ? 'R' : 'L'}: ${words.join(' ')}');
    }
  }
}
