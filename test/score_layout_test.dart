import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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

  test('note names use sharps and flats without the octave', () {
    expect(const Pitch(1, 1, 4).name, 'D♯');
    expect(const Pitch(6, -1, 3).name, 'B♭');
    expect(const Pitch(0, 0, 5).name, 'C');
  });
}
