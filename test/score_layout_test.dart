import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/exercises/exercises.dart';
import 'package:piano_learn/exercises/keys.dart';
import 'package:piano_learn/notation/score_layout.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';

void main() {
  final score = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
  final layout = ScoreLayout(score, 80);

  test('dragging the cursor snaps to the onset under the finger, never past the line', () {
    for (final line in layout.lines) {
      final m = line.measures[line.measures.length ~/ 2];
      for (final e in m.onsetX.entries) {
        expect(line.tickNearX(e.value + ScoreLayout.headWidth / 2), e.key);
      }
      expect(line.tickNearX(-50), line.startTick);
      expect(line.tickNearX(line.width + 50), lessThan(line.endTick));
    }
  });

  test('a line with notes high above the staff gets room for them; plain lines keep the margins', () {
    final scale = ExerciseSpec(kind: ExerciseKind.scale, key: MusicKey.byId('F-major')!, octaves: 2).build();
    final high = ScoreLayout(scale, 200);
    final line = high.lines.single; // F6 at the top: 3 ledger lines up
    final top = scale.notes.where((n) => n.staff == 0).map((n) => high.yFor(line, n.written.diatonic, 0, n.onset)).reduce((a, b) => a < b ? a : b);
    expect(top - 0.5, greaterThan(0)); // the head's top edge is inside the system
    for (final l in layout.lines) {
      expect(l.above, ScoreLayout.topMargin);
      expect(l.gap, ScoreLayout.staffGap);
    }
  });

  test('line positions and offsets convert both ways', () {
    final tall = ScoreLayout(ExerciseSpec(kind: ExerciseKind.scale, key: MusicKey.byId('F-major')!, octaves: 2).build(), 30);
    expect(tall.lines.length, greaterThan(2));
    for (final pos in [0.0, 0.5, 1.25, 2.0]) {
      expect(tall.posAt(tall.offsetOf(pos)), closeTo(pos, 1e-9));
    }
    expect(tall.offsetOf(tall.lines.length.toDouble()), closeTo(tall.totalHeight, 1e-9));
  });

  test('note names use sharps and flats without the octave', () {
    expect(const Pitch(1, 1, 4).name, 'D♯');
    expect(const Pitch(6, -1, 3).name, 'B♭');
    expect(const Pitch(0, 0, 5).name, 'C');
  });
}
