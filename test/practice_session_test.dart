import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/piano_synth.dart';
import 'package:piano_learn/practice/practice_session.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';

void main() {
  testWidgets('tempo mode: first tap arms, the first note played starts the run there', (tester) async {
    final kb = KeyboardState();
    final score = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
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
  testWidgets('count-in before a pickup covers a full bar plus the empty start of the pickup bar', (tester) async {
    const note = '<note><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note>';
    final score = parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
        '<measure number="0" implicit="yes"><attributes><divisions>1</divisions>'
        '<time><beats>4</beats><beat-type>4</beat-type></time></attributes>$note</measure>'
        '<measure number="1">$note$note$note$note</measure></part></score-partwise>');
    expect(score.pickupGap, 3 * ticksPerQuarter);
    expect(score.barOrigin(0), -3 * ticksPerQuarter);

    final s = PracticeSession(score: score, keyboard: KeyboardState(), metronome: Metronome(), vsync: const TestVSync());
    s.play();
    s.play(); // second tap: count in
    expect(s.state, SessionState.countIn);
    expect(s.tick.value, -(4 + 3) * ticksPerQuarter);
    expect(s.countInBeatsLeft, 4);
    s.dispose();
  });
  testWidgets('listen mode plays straight through, ignores key presses and records no result', (tester) async {
    final kb = KeyboardState();
    final score = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
    final s = PracticeSession(score: score, keyboard: kb, metronome: Metronome(), vsync: const TestVSync());
    var recorded = false;
    s.onFinished = (_) => recorded = true;

    s.setMode(PracticeMode.listen);
    s.play();
    expect(s.state, SessionState.playing); // no arming or count-in
    kb.noteOn(60, 80);
    expect(s.stats.hit, 0);
    expect(s.wrongNotes, isEmpty);

    s.seekTo(score.length - 1.0);
    s.play();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 500));
    expect(s.state, SessionState.stopped); // no result card
    expect(recorded, isFalse);
    s.dispose();
  });
  testWidgets('listen mode holds the playhead until the piano samples are ready', (tester) async {
    final score = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
    final loaded = Completer<void>();
    final s = PracticeSession(
        score: score, keyboard: KeyboardState(), metronome: Metronome(), synth: _SlowSynth(loaded.future), vsync: const TestVSync());
    s.setMode(PracticeMode.listen);
    s.play();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 100));
    expect(s.tick.value, 0); // opening notes aren't skipped while loading
    loaded.complete();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 100));
    expect(s.tick.value, greaterThan(0));
    s.dispose();
  });
  test('synth renders a WAV of at least a second across the keyboard', () {
    for (final midi in [21, 60, 108]) {
      final wav = renderPianoWav(midi);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(wav.length, greaterThan(44 + 22050 * 2)); // 16-bit mono at 22050 Hz
    }
  });
}

class _SlowSynth extends PianoSynth {
  _SlowSynth(this.ready);
  final Future<void> ready;

  @override
  Future<void> prepare(Iterable<int> midis) => ready;
}
