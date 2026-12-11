import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/notation/score_layout.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/note_output.dart';
import 'package:piano_learn/practice/practice_session.dart';
import 'package:piano_learn/progress/progress_store.dart';
import 'package:piano_learn/progress/run_record.dart';
import 'package:piano_learn/progress/run_recorder.dart';
import 'package:piano_learn/score/chord_symbol.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';
import 'package:xml/xml.dart';

import 'press_clock.dart';
import 'private_songs.dart';

/// A small lead sheet: melody on top, a written triad below, chord symbols,
/// and a repeat with first and second endings.
///   |: C (E5)  G7 (D5) | 1. Am7 (C5) :| 2. F/A on beat 2 (C5) |
Score leadSheet() {
  String n(String step, int octave, int dur, String type, int staff, {bool chord = false}) =>
      '<note>${chord ? '<chord/>' : ''}<pitch><step>$step</step><octave>$octave</octave></pitch><duration>$dur</duration>'
      '<voice>$staff</voice><type>$type</type><staff>$staff</staff></note>';
  String triad(List<(String, int)> ps) =>
      '<backup><duration>4</duration></backup>'
      '${[for (var i = 0; i < ps.length; i++) n(ps[i].$1, ps[i].$2, 4, 'whole', 2, chord: i > 0)].join()}';
  String h(String step, String kind, {String? text, String? bass, int? offset}) =>
      '<harmony><root><root-step>$step</root-step></root><kind${text == null ? '' : ' text="$text"'}>$kind</kind>'
      '${bass == null ? '' : '<bass><bass-step>$bass</bass-step></bass>'}${offset == null ? '' : '<offset>$offset</offset>'}</harmony>';
  return parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
      '<measure number="1"><attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time>'
      '<staves>2</staves><clef number="1"><sign>G</sign><line>2</line></clef><clef number="2"><sign>F</sign><line>4</line></clef>'
      '</attributes><barline location="left"><repeat direction="forward"/></barline>'
      '${h('C', 'major')}${n('E', 5, 2, 'half', 1)}${h('G', 'dominant')}${n('D', 5, 2, 'half', 1)}'
      '${triad([('C', 3), ('E', 3), ('G', 3)])}</measure>'
      '<measure number="2"><barline location="left"><ending number="1" type="start"/></barline>'
      '${h('A', 'minor', text: 'm7')}${n('C', 5, 4, 'whole', 1)}${triad([('A', 2), ('C', 3), ('E', 3)])}'
      '<barline location="right"><ending number="1" type="stop"/><repeat direction="backward"/></barline></measure>'
      '<measure number="3"><barline location="left"><ending number="2" type="start"/></barline>'
      '${h('F', 'major', bass: 'A', offset: 1)}${n('C', 5, 4, 'whole', 1)}${triad([('A', 2), ('C', 3), ('F', 3)])}'
      '<barline location="right"><ending number="2" type="stop"/></barline></measure>'
      '</part></score-partwise>');
}

const q = ticksPerQuarter, bar = 4 * ticksPerQuarter;

void main() {
  group('chord symbols: parsing', () {
    test('qualities as lead sheets write them', () {
      Set<int>? iv(String s) => parseChordQuality(s);
      expect(iv(''), {0, 4, 7});
      expect(iv('m'), {0, 3, 7});
      expect(iv('7'), {0, 4, 7, 10});
      expect(iv('maj7'), {0, 4, 7, 11});
      expect(iv('m7'), {0, 3, 7, 10});
      expect(iv('sus'), {0, 5, 7});
      expect(iv('sus2'), {0, 2, 7});
      expect(iv('7sus'), {0, 5, 7, 10});
      expect(iv('2'), {0, 2, 4, 7}, reason: 'D2: the 2nd, with or without the 3rd');
      expect(iv('2(no3)'), {0, 2, 7});
      expect(iv('(4)'), {0, 4, 5, 7}, reason: 'a 4th added, not a sus');
      expect(iv('m7(4)'), {0, 3, 5, 7, 10});
      expect(iv('5'), {0, 7});
      expect(iv('6'), {0, 4, 7, 9});
      expect(iv('m11'), {0, 2, 3, 5, 7, 10});
      expect(iv('add9'), {0, 2, 4, 7});
      expect(iv('°7'), {0, 3, 6, 9});
      expect(iv('dim'), {0, 3, 6});
      expect(iv('ø7'), {0, 3, 6, 10});
      expect(iv('m7b5'), {0, 3, 6, 10});
      expect(iv('aug'), {0, 4, 8});
      expect(iv('7b9'), {0, 1, 4, 7, 10});
      expect(iv('not a chord'), isNull);
    });

    HarmonyData harmony(String xml) => parseHarmony(XmlDocument.parse(xml).rootElement)!;

    test('kind, degrees, text and slash bass', () {
      // MusicXML kinds with no text: our own abbreviations.
      final m7 = harmony('<harmony><root><root-step>E</root-step></root><kind>minor-seventh</kind></harmony>');
      expect(m7.suffix, 'm7');
      expect(m7.intervals, {0, 3, 7, 10});
      final altered = harmony('<harmony><root><root-step>B</root-step><root-alter>-1</root-alter></root><kind>dominant</kind>'
          '<degree><degree-value>5</degree-value><degree-alter>-1</degree-alter><degree-type>alter</degree-type></degree></harmony>');
      expect((altered.root!.name, altered.suffix), ('B♭', '7♭5'));
      expect(altered.intervals, {0, 4, 6, 10});
      // The church lead sheets say only "major" and put the quality in the text.
      final sus = harmony('<harmony><root><root-step>D</root-step></root><kind text="sus">major</kind></harmony>');
      expect(sus.suffix, 'sus');
      expect(sus.intervals, {0, 5, 7});
      final slash = harmony('<harmony><root><root-step>D</root-step></root><kind text="">major</kind>'
          '<bass><bass-step>F</bass-step><bass-alter>1</bass-alter></bass></harmony>');
      final c = ChordSymbol(tick: 0, measure: 0, root: slash.root, suffix: slash.suffix, intervals: slash.intervals, bass: slash.bass);
      expect(c.label, 'D/F♯');
      expect(c.pitchClasses, {2, 6, 9});
      final nc = harmony('<harmony><kind>none</kind></harmony>');
      expect(nc.root, isNull);
      expect(parseHarmony(XmlDocument.parse('<harmony print-object="no"><root><root-step>C</root-step></root>'
              '<kind>major</kind></harmony>')
          .rootElement), isNull);
    });

    test('timed like notes: offsets, repeats and endings unrolled', () {
      final s = leadSheet();
      expect([for (final c in s.chords) (c.label, c.tick, c.measure)], [
        ('C', 0, 0),
        ('G7', 2 * q, 0),
        ('Am7', bar, 1),
        ('C', 2 * bar, 2), // second time through the repeat
        ('G7', 2 * bar + 2 * q, 2),
        ('F/A', 3 * bar + q, 3), // second ending, on beat 2
      ]);
    });

    test('a church lead sheet: every chord symbol is read, slash chords and sus included', () {
      final xml = File('$privateSongs/church/cornerstone.musicxml').readAsStringSync();
      final s = parseMusicXml(xml);
      expect(s.chords.length, greaterThanOrEqualTo('<harmony'.allMatches(xml).length));
      expect(s.chords.map((c) => c.label).toSet(), containsAll(['D', 'Bm', 'G', 'A', 'D/F♯', 'Dsus', 'Bm/A']));
      expect(s.chords.every((c) => c.pitchClasses.isNotEmpty), isTrue);
    }, skip: skipWithoutPrivateSongs);

    test('room is left above the staff only when there are chord symbols', () {
      final twinkle = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
      expect(ScoreLayout(twinkle, 80).lines.first.above, ScoreLayout.topMargin);
      final line = ScoreLayout(leadSheet(), 80).lines.first;
      expect(line.above, greaterThan(ScoreLayout.topMargin));
      expect(line.staffTop(0), line.above);
    });
  });

  group('chord symbols: what counts as playing the chord', () {
    ChordSymbol chord(String root, String quality, {String? bass}) => ChordSymbol(
          tick: 0,
          measure: 0,
          root: Pitch(Pitch.stepFromLetter(root), 0, 4),
          suffix: quality,
          intervals: parseChordQuality(quality)!,
          bass: bass == null ? null : Pitch(Pitch.stepFromLetter(bass), 0, 4),
        );

    test('two chord tones, one of them the root or the written bass, in any octave', () {
      final c = chord('C', '');
      expect(c.satisfiedBy([48]), isFalse); // the root alone
      expect(c.satisfiedBy([36, 48]), isFalse); // root in octaves: still one tone
      expect(c.satisfiedBy([36, 79]), isTrue); // root and fifth, far apart
      expect(c.satisfiedBy([52, 55]), isFalse); // no root
      expect(c.satisfiedBy([52, 55, 60]), isTrue); // first inversion
      expect(c.satisfiedBy([48, 50]), isFalse); // D isn't in C major
      final slash = chord('G', '', bass: 'A');
      expect(slash.contains(45), isTrue);
      expect(slash.satisfiedBy([45, 59]), isTrue); // bass A and the third
      final power = chord('E', '5');
      expect(power.satisfiedBy([40, 47]), isTrue);
      expect(power.contains(44), isFalse); // a G♯ is outside a power chord
    });
  });

  group('chord practice', () {
    late KeyboardState kb;
    late _Sound sound;
    late PracticeSession s;
    setUp(() {
      kb = KeyboardState();
      sound = _Sound();
      s = PracticeSession(score: leadSheet(), keyboard: kb, metronome: Metronome(), sound: sound, vsync: const TestVSync(), clockMicros: pressClock(kb));
    });
    void press(int midi) {
      kb.noteOn(midi, 80);
      kb.noteOff(midi);
    }

    testWidgets('wait mode, both hands: waits for a voicing of each chord as well as the melody', (tester) async {
      s
        ..setMode(PracticeMode.wait)
        ..setChordMode(true);
      expect(s.chordsActive, isTrue);
      final c3 = s.score.notes.firstWhere((n) => n.staff == 1);
      expect(s.counts(c3), isFalse); // the written left hand isn't required
      expect(s.stats.total, 6 + 6); // six melody notes, six chord changes

      press(76); // E5 starts the run
      expect(s.state, SessionState.playing);
      press(36); // C2: the root alone isn't enough
      expect(s.chordStateOf(0), NoteState.pending);
      press(67); // G4, below the melody: root and fifth
      expect(s.chordStateOf(0), NoteState.hit);
      press(54); // F♯3: not in C major (nor in the G7 coming next)
      expect(s.wrongNotes.length, 1);
      press(52); // E3: re-striking the chord in your own rhythm is fine
      expect(s.wrongNotes.length, 1);

      // G7 on beat 3: B and F without the root don't make it.
      press(74);
      press(47);
      press(53);
      expect(s.chordStateOf(1), NoteState.pending);
      press(43);
      expect(s.chordStateOf(1), NoteState.hit);
      expect(s.stats.hit, 4);
      s.dispose();
    });

    testWidgets('left hand only: the app plays the melody, never the written left hand', (tester) async {
      s
        ..setHands(Hands.left)
        ..setMode(PracticeMode.wait)
        ..setChordMode(true);
      press(48); // C3 starts the run
      expect(sound.events, isEmpty); // the melody waits for your chord
      press(64); // E4: no melody to keep clear of, so anywhere counts
      expect(s.chordStateOf(0), NoteState.hit);
      expect(sound.events, ['on 76']); // E5 joins your chord
      await _run(tester, until: () => s.tick.value >= 2 * q);
      expect(s.tick.value, 2 * q); // parked at G7
      expect(sound.events.where((e) => e.startsWith('on')), ['on 76']);
      s.dispose();
    });

    testWidgets('wait mode: re-striking a shared note before the next change does not play it early', (tester) async {
      s
        ..setHands(Hands.left)
        ..setMode(PracticeMode.wait)
        ..setChordMode(true);
      press(48);
      press(55); // C: hit, the playhead is at the start of the bar
      press(43); // G2: part of C, and of the G7 coming on beat 3
      press(47); // B2: only in G7, so it counts towards it
      expect(s.chordStateOf(1), NoteState.pending); // the G was a re-strike of C
      expect(s.wrongNotes, isEmpty);
      s.tick.value = 2.0 * q; // the playhead reaches G7
      press(43);
      expect(s.chordStateOf(1), NoteState.hit);
      s.dispose();
    });

    testWidgets('tempo mode: a chord change not played within a beat is missed', (tester) async {
      s
        ..setHands(Hands.left)
        ..setChordMode(true)
        ..play(); // armed
      press(55); // G3 starts the run at the first change
      expect(s.state, SessionState.playing);
      press(60);
      expect(s.chordStateOf(0), NoteState.hit);
      await _run(tester, until: () => s.tick.value > 3.6 * q);
      expect(s.chordStateOf(1), NoteState.missed); // G7 on beat 3, never played
      press(61); // C♯: not in G7
      expect(s.wrongNotes.length, 1);
      s.dispose();
    });

    testWidgets('switching chord practice on or off mid-run starts the attempt again', (tester) async {
      s
        ..setMode(PracticeMode.wait)
        ..setChordMode(true);
      press(76);
      press(48);
      press(55);
      expect(s.stats.hit, 2);
      s.setChordMode(false); // a mixed attempt could otherwise finish and set the library best
      expect((s.stats.hit, s.tick.value, s.state), (0, 0.0, SessionState.stopped));
      s.setChordMode(true);
      press(76);
      press(48);
      press(55);
      s.setHands(Hands.right); // chord scoring off through the Hands menu: the same
      expect((s.stats.hit, s.tick.value, s.state), (0, 0.0, SessionState.stopped));
      s.dispose();
    });

    testWidgets('tempo mode: a looped bar leaves the chords after it alone', (tester) async {
      final store = ProgressStore();
      final recorder = RunRecorder(s, songId: 'lead', store: store);
      s
        ..setHands(Hands.left)
        ..setChordMode(true)
        ..setLoop(on: true, start: 0, end: 0)
        ..play();
      press(48);
      press(55);
      await _run(tester, until: () => store.troubleFor('lead') != null);
      // G7 was missed in bar 1; Am7 in bar 2 lies outside the loop and was never due.
      expect(store.troubleFor('lead')![1], 0);
      recorder.dispose();
      await tester.idle();
      s.dispose();
    });

    testWidgets('church songs play through with a simple voicing of every chord', (tester) async {
      // Repeats, slash chords, sevenths, sus, m11 and °7 between them.
      for (final name in ['how-deep-the-fathers-love-for-us', 'god-of-wonders', 'take-my-life-traditional', 'the-power-of-your-love1']) {
        for (final hands in [Hands.both, Hands.left]) {
          final kb = KeyboardState();
          final score = parseScoreBytes(File('$privateSongs/church/$name.musicxml').readAsBytesSync());
          final song = PracticeSession(score: score, keyboard: kb, metronome: Metronome(), vsync: const TestVSync(), clockMicros: pressClock(kb))
            ..setHands(hands)
            ..setMode(PracticeMode.wait)
            ..setChordMode(true);
          // Bass (slash bass if written) low down, a chord tone above it, the root an octave up.
          final events = <(int, List<int>)>[
            for (final i in song.chordTargets)
              () {
                final c = score.chords[i];
                final b = c.bassClass ?? c.rootClass;
                final other = c.pitchClasses.firstWhere((p) => p != b);
                return (c.tick, [24 + b, 24 + b + (other - b) % 12, 36 + c.rootClass]);
              }(),
            if (hands == Hands.both)
              for (final n in score.notes)
                if (n.staff == 0 && n.playable) (n.onset, [n.midi]),
          ]..sort((a, b) => a.$1 - b.$1);
          for (final (t, keys) in events) {
            if (t > song.tick.value) song.tick.value = t.toDouble(); // the playhead has got there
            for (final k in keys) {
              kb.noteOn(k, 80);
            }
            for (final k in keys) {
              kb.noteOff(k);
            }
          }
          final st = song.stats;
          expect((st.hit, st.wrong), (st.total, 0), reason: '$name, $hands');
          expect(st.total, greaterThan(song.chordTargets.length - 1));
          song.dispose();
        }
      }
      s.dispose();
    }, skip: skipWithoutPrivateSongs != null);

    testWidgets('right hand only, or chord mode off: the written notes count as before', (tester) async {
      final c3 = s.score.notes.firstWhere((n) => n.staff == 1);
      expect(s.counts(c3), isTrue);
      s.setChordMode(true);
      s.setHands(Hands.right);
      expect(s.chordsActive, isFalse);
      expect(s.stats.total, 6);
      s.setMode(PracticeMode.listen);
      s.setHands(Hands.both);
      expect(s.chordsActive, isFalse); // Listen plays the song as written
      expect(s.counts(c3), isTrue);
      s.dispose();
    });
  });

  group('chord practice in the run history', () {
    RunRecord run({bool chords = false, int hit = 10}) => RunRecord(
          at: DateTime(2026, 12, 9, 10, hit),
          mode: PracticeMode.wait,
          speed: 1,
          hands: Hands.both,
          hit: hit,
          missed: 10 - hit,
          wrong: 0,
          total: 10,
          seconds: 30,
          chords: chords,
        );

    test('saved with the run, and old runs read as written notes', () {
      expect(RunRecord.fromJson(run(chords: true).toJson()).chords, isTrue);
      final old = run().toJson();
      expect(old.containsKey('c'), isFalse);
      expect(RunRecord.fromJson(old).chords, isFalse);
    });

    test('a chord run never takes the place of a note-for-note best', () {
      final bests = bestBySetting([run(hit: 6), run(chords: true, hit: 10), run(chords: true, hit: 8)]);
      expect(bests.length, 2);
      expect((bests[0].best.chords, bests[0].best.hit, bests[0].runs), (false, 6, 1));
      expect((bests[1].best.chords, bests[1].best.hit, bests[1].runs), (true, 10, 2));
      // Compacting keeps both personal bests.
      final many = [run(chords: true, hit: 10), run(hit: 9), for (var i = 0; i < 100; i++) run(hit: 1)];
      expect(compactRuns(many).where((r) => r.hit >= 9).length, 2);
    });

    testWidgets('the recorder marks chord runs, and switching chord mode ends the run', (tester) async {
      final kb = KeyboardState();
      final s = PracticeSession(score: leadSheet(), keyboard: kb, metronome: Metronome(), vsync: const TestVSync())
        ..setHands(Hands.left)
        ..setMode(PracticeMode.wait)
        ..setChordMode(true);
      final store = ProgressStore();
      final recorder = RunRecorder(s, songId: 'lead', store: store);
      for (final (t, keys) in [(0, [48, 52]), (2 * q, [43, 47]), (bar, [45, 48]), (2 * bar, [48, 55])]) {
        if (t > s.tick.value) s.tick.value = t.toDouble(); // the playhead has got there
        for (final midi in keys) {
          kb.noteOn(midi, 80);
          kb.noteOff(midi);
        }
      }
      expect(s.stats.hit, 4); // C, G7, Am7, C
      s.setChordMode(false);
      final r = store.runsFor('lead').single;
      expect((r.chords, r.hit, r.total), (true, 4, 6));
      recorder.dispose();
      await tester.idle();
      expect(store.runsFor('lead').length, 1);
      s.dispose();
    });
  });
}

class _Sound implements NoteOutput {
  final List<String> events = [];

  @override
  Future<void> prepare(Iterable<int> midis) => Future.value();

  @override
  Object? noteOn(int midi, {double velocity = 1, double delay = 0}) {
    events.add('on $midi');
    return midi;
  }

  @override
  void noteOff(Object voice) => events.add('off $voice');

  @override
  void allOff() {}
}

Future<void> _run(WidgetTester tester, {required bool Function() until, int maxFrames = 200}) async {
  for (var i = 0; i < maxFrames && !until(); i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
