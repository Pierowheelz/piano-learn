import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/practice_session.dart';
import 'package:piano_learn/score/musicxml_parser.dart';

void main() {
  testWidgets('tempo mode: first tap arms, the first note played starts the run there', (tester) async {
    final kb = KeyboardState();
    final score = parseScoreBytes(File('assets/songs/twinkle.musicxml').readAsBytesSync());
    final s = PracticeSession(score: score, keyboard: kb, metronome: Metronome(), vsync: const TestVSync());
    final c4 = score.notes.firstWhere((n) => n.midi == 60);

    s.play();
    expect(s.state, SessionState.armed);
    kb.noteOn(61, 80); // not in the first chord: ignored
    expect(s.state, SessionState.armed);
    kb.noteOn(60, 80);
    expect(s.state, SessionState.playing);
    expect(s.tick.value, c4.onset);
    expect(s.stateOf(c4), NoteState.hit);
    expect(s.wrongNotes, isEmpty);
    s.dispose();
  });
}
