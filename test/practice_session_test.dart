import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/note_output.dart';
import 'package:piano_learn/practice/piano_synth.dart';
import 'package:piano_learn/practice/practice_session.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';

import 'press_clock.dart';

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
  testWidgets('wait mode: the next note pressed along with this one is a wrong note, not played ahead', (tester) async {
    // C4 D4 quarters, then E4 F4 sixteenths, at 120 bpm.
    String n(String step, int dur, String type) =>
        '<note><pitch><step>$step</step><octave>4</octave></pitch><duration>$dur</duration><type>$type</type></note>';
    final score = parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
        '<measure number="1"><attributes><divisions>4</divisions><time><beats>4</beats><beat-type>4</beat-type></time></attributes>'
        '<sound tempo="120"/>${n('C', 4, 'quarter')}${n('D', 4, 'quarter')}${n('E', 1, '16th')}${n('F', 1, '16th')}'
        '${n('G', 2, 'eighth')}${n('A', 4, 'quarter')}</measure></part></score-partwise>');
    final kb = KeyboardState();
    var us = 0;
    final s = PracticeSession(score: score, keyboard: kb, metronome: Metronome(), vsync: const TestVSync(), clockMicros: () => us)
      ..setMode(PracticeMode.wait);
    final d4 = score.notes[1], f4 = score.notes[3];

    kb.noteOn(60, 80);
    us += 35000;
    kb.noteOn(62, 30); // D, 35 ms after C: the same finger caught it
    expect((s.stateOf(d4), s.wrongNotes.single.midi, s.tick.value), (NoteState.pending, 62, 0.0));
    us += 400000;
    kb.noteOn(62, 80); // played on its own, it counts
    expect(s.stateOf(d4), NoteState.hit);

    // Fast notes may follow that closely: sixteenths here are 125 ms apart.
    us += 400000;
    kb.noteOn(64, 80);
    us += 35000;
    kb.noteOn(65, 80);
    expect(s.stateOf(f4), NoteState.hit);
    expect(s.wrongNotes.length, 1);
    s.dispose();
  });

  testWidgets('listen mode holds the playhead until the piano samples are ready', (tester) async {
    final score = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
    final loaded = Completer<void>();
    final s = PracticeSession(
        score: score, keyboard: KeyboardState(), metronome: Metronome(), sound: _FakeSound(loaded.future), vsync: const TestVSync());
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
  group('play along', () {
    late KeyboardState kb;
    late _FakeSound sound;
    late PracticeSession s;
    setUp(() {
      kb = KeyboardState();
      sound = _FakeSound();
      s = PracticeSession(
          score: _twoHands(), keyboard: kb, metronome: Metronome(), sound: sound, vsync: const TestVSync(), clockMicros: pressClock(kb))
        ..setHands(Hands.right);
    });
    // Each test disposes `s` in its own body: the ticker must be gone before the test ends.

    testWidgets('picking a hand warms up the sound before you start', (tester) async {
      expect(s.state, SessionState.stopped);
      expect(sound.prepared, isTrue); // setUp picked Right hand
      s.dispose();
    });

    testWidgets('a new session warms up the sound as the page opens, before any hand is picked', (tester) async {
      s.dispose();
      final fresh = _FakeSound();
      final s2 = PracticeSession(score: _twoHands(), keyboard: kb, metronome: Metronome(), sound: fresh, vsync: const TestVSync());
      expect(fresh.prepared, isTrue);
      s2.dispose();
    });

    testWidgets('wait mode: the other hand waits for your chord, then sounds in time', (tester) async {
      expect(s.score.staffCount, 2);
      s.setMode(PracticeMode.wait);
      kb.noteOn(_c5, 80); // starts the run
      expect(sound.events, ['on 48']); // C3 sounds with your C5
      // The playhead sweeps to beat 3 and parks: D3 plays on beat 2, E3 waits.
      await _run(tester, until: () => s.tick.value >= 2 * ticksPerQuarter);
      await tester.pump(const Duration(milliseconds: 500));
      expect(s.tick.value, 2 * ticksPerQuarter);
      expect(sound.events, ['on 48', 'off 48', 'on 50', 'off 50']);
      kb.noteOn(_e5, 80);
      expect(sound.events.last, 'on 52'); // E3 joins the chord you just completed
      await _run(tester, until: () => s.state == SessionState.finished);
      expect(sound.events, ['on 48', 'off 48', 'on 50', 'off 50', 'on 52', 'off 52', 'on 53', 'off 53']);
      // The app's notes never score.
      expect(s.stats, (hit: 2, missed: 0, total: 2, wrong: 0));
      s.dispose();
    });

    testWidgets('wait mode: playing ahead skips the notes in between instead of bursting them', (tester) async {
      s.setMode(PracticeMode.wait);
      kb.noteOn(_c5, 80);
      kb.noteOn(_e5, 80); // straight away, before the playhead reaches beat 3
      expect(s.tick.value, 2 * ticksPerQuarter);
      expect(sound.events, ['on 48', 'off 48', 'on 52']); // no D3
      expect(s.wrongNotes, isEmpty);
      s.dispose();
    });

    testWidgets('wait mode, left hand: a wrong key starts nothing; your first note brings in the right hand', (tester) async {
      s.setHands(Hands.left);
      s.setMode(PracticeMode.wait);
      kb.noteOn(52, 80); // E3 isn't the first note (C3): nothing starts or sounds
      expect(sound.events, isEmpty);
      kb.noteOn(48, 80); // C3
      expect(sound.events, ['on $_c5']);
      s.dispose();
    });

    testWidgets('tempo mode: silent while armed and counting in, then plays the other hand', (tester) async {
      s.play();
      expect(s.state, SessionState.armed);
      await _run(tester, until: () => false, maxFrames: 5);
      expect(sound.events, isEmpty);
      s.play(); // count in
      await _run(tester, until: () => s.state != SessionState.countIn);
      expect(sound.events, isEmpty);
      await _run(tester, until: () => s.state == SessionState.finished);
      expect(sound.events, ['on 48', 'off 48', 'on 50', 'off 50', 'on 52', 'off 52', 'on 53', 'off 53']);
      expect(s.stats, (hit: 0, missed: 2, total: 2, wrong: 0));
      s.dispose();
    });

    testWidgets('tempo mode: starting on your first note brings the other hand in with it', (tester) async {
      s.play();
      kb.noteOn(_c5, 80);
      expect(s.state, SessionState.playing);
      expect(sound.events, ['on 48']);
      expect(s.stats.hit, 1);
      s.dispose();
    });

    testWidgets('pause and seek let go of every note; replaying starts clean', (tester) async {
      s.setMode(PracticeMode.wait);
      kb.noteOn(_c5, 80);
      s.pause();
      expect(sound.events, ['on 48', 'off 48']);
      s.seekTo(0);
      kb.noteOn(_c5, 80);
      expect(sound.events, ['on 48', 'off 48', 'on 48']);
      s.restart();
      expect(sound.held, isEmpty);
      s.dispose();
    });

    testWidgets('silent when off, with both hands, or turned off mid-run', (tester) async {
      s.setPlayAlong(false);
      s.setMode(PracticeMode.wait);
      kb.noteOn(_c5, 80);
      expect(sound.events, isEmpty);

      s.restart();
      s.setPlayAlong(true);
      s.setHands(Hands.both);
      expect(s.canPlayAlong, isFalse);
      kb.noteOn(_c5, 80);
      kb.noteOn(48, 80);
      expect(sound.events, isEmpty);

      s.restart();
      s.setHands(Hands.right);
      kb.noteOn(_c5, 80);
      expect(sound.held, {48});
      s.setPlayAlong(false);
      expect(sound.held, isEmpty);
      s.dispose();
    });
  });
  test('synth renders a WAV of at least a second across the keyboard', () {
    for (final midi in [21, 60, 108]) {
      final wav = renderPianoWav(midi);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(wav.length, greaterThan(44 + 22050 * 2)); // 16-bit mono at 22050 Hz
    }
  });
}

/// Records what the app plays, as 'on 48' / 'off 48', instead of making sound.
class _FakeSound implements NoteOutput {
  _FakeSound([Future<void>? ready]) : ready = ready ?? Future.value();
  final Future<void> ready;
  final List<String> events = [];
  final Set<int> held = {};
  var prepared = false;

  @override
  Future<void> prepare(Iterable<int> midis) {
    prepared = true;
    return ready;
  }

  @override
  Object? noteOn(int midi, {double velocity = 1}) {
    events.add('on $midi');
    held.add(midi);
    return midi;
  }

  @override
  void noteOff(Object voice) {
    events.add('off $voice');
    held.remove(voice);
  }

  @override
  void allOff() => held.clear();
}

/// One 4/4 bar on a grand staff. Right hand: C5 half, E5 half (onsets 0 and
/// beat 3). Left hand: C3 D3 E3 F3 quarters, so C3 and E3 start together with
/// the right hand and D3 / F3 fall in between.
Score _twoHands() {
  String n(String step, int octave, int dur, String type, int staff) =>
      '<note><pitch><step>$step</step><octave>$octave</octave></pitch><duration>$dur</duration>'
      '<voice>$staff</voice><type>$type</type><staff>$staff</staff></note>';
  return parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
      '<measure number="1"><attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time>'
      '<staves>2</staves><clef number="1"><sign>G</sign><line>2</line></clef><clef number="2"><sign>F</sign><line>4</line></clef>'
      '</attributes>${n('C', 5, 2, 'half', 1)}${n('E', 5, 2, 'half', 1)}<backup><duration>4</duration></backup>'
      '${n('C', 3, 1, 'quarter', 2)}${n('D', 3, 1, 'quarter', 2)}${n('E', 3, 1, 'quarter', 2)}${n('F', 3, 1, 'quarter', 2)}'
      '</measure></part></score-partwise>');
}

const _c5 = 72, _e5 = 76;

/// Advances the ticker in 100 ms frames (the session caps a frame at 0.1 s).
Future<void> _run(WidgetTester tester, {required bool Function() until, int maxFrames = 200}) async {
  for (var i = 0; i < maxFrames && !until(); i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
