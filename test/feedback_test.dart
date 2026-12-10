import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/midi/latency_probe.dart';
import 'package:piano_learn/notation/score_painter.dart';
import 'package:piano_learn/notation/score_view.dart';
import 'package:piano_learn/practice/dynamics_judge.dart';
import 'package:piano_learn/practice/feedback_settings.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/performance.dart';
import 'package:piano_learn/practice/practice_session.dart';
import 'package:piano_learn/practice/timing.dart';
import 'package:piano_learn/progress/progress_store.dart';
import 'package:piano_learn/progress/run_record.dart';
import 'package:piano_learn/progress/run_recorder.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';
import 'package:piano_learn/ui/play_page.dart' show feedbackLines;

import 'press_clock.dart';

/// A one-staff score at 120 bpm: [bars] of four quarter notes, C D E F.
/// [directions] maps a bar index to direction XML placed at its start.
Score quarters({int bars = 2, Map<int, String> directions = const {}, Map<int, String> mid = const {}}) {
  const steps = ['C', 'D', 'E', 'F'];
  String note(String step) => '<note><pitch><step>$step</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note>';
  final measures = [
    for (var b = 0; b < bars; b++)
      '<measure number="${b + 1}">'
          '${b == 0 ? '<attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time></attributes>'
              '<sound tempo="120"/>' : ''}'
          '${directions[b] ?? ''}${note(steps[0])}${note(steps[1])}${mid[b] ?? ''}${note(steps[2])}${note(steps[3])}</measure>',
  ];
  return parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">${measures.join()}</part></score-partwise>');
}

String dyn(String mark, {int staff = 1, String placement = 'below'}) =>
    '<direction placement="$placement"><direction-type><dynamics><$mark/></dynamics></direction-type><staff>$staff</staff></direction>';
String wedge(String type, {int number = 1}) =>
    '<direction><direction-type><wedge type="$type" number="$number"/></direction-type></direction>';

class _SilentMetronome extends Metronome {
  @override
  Future<void> prepare() async {}
  @override
  void click({bool accent = false, double delay = 0}) {}
}

NoteHit hit(ScoreNote n, int velocity, {double? offset, double window = 0.06}) =>
    NoteHit(id: n.id, onset: n.onset, staff: n.staff, velocity: velocity, offset: offset, window: window);

void main() {
  group('timing maths', () {
    test('on time is 10% of a beat, between 50 and 120 ms', () {
      expect(onTimeWindow(0.6), closeTo(0.06, 1e-9)); // 100 bpm
      expect(onTimeWindow(0.25), 0.05); // fast: floor for MIDI jitter
      expect(onTimeWindow(2.4), 0.12); // 25% speed: ceiling
    });

    test('judging and latency correction', () {
      expect(judgeTiming(-0.07, 0.06), TimingVerdict.early);
      expect(judgeTiming(0.06, 0.06), TimingVerdict.onTime);
      expect(judgeTiming(0.061, 0.06), TimingVerdict.late);

      final score = quarters();
      final ns = score.notes;
      final hits = [
        hit(ns[0], 64, offset: 0.04),
        hit(ns[1], 64, offset: 0.05),
        hit(ns[2], 64, offset: 0.13),
        hit(ns[3], 64, offset: -0.03),
        hit(ns[4], 64), // wait mode / run start: no timing
      ];
      final raw = summarizeTiming(hits)!;
      expect((raw.early, raw.onTime, raw.late), (0, 3, 1));
      expect(raw.typicalMs, 45); // median of 40, 50 (and -30, 130)
      expect(raw.typicalText, 'typically 45 ms late');
      // 50 ms of latency taken off: the 130 ms press is now on time... almost.
      final fixed = summarizeTiming(hits, latency: 0.05)!;
      expect((fixed.early, fixed.onTime, fixed.late), (1, 2, 1));
      expect(fixed.typicalMs, -5);
      expect(fixed.typicalText, 'typically on the beat');
      expect(summarizeTiming([hit(ns[0], 64)]), isNull);
    });

    test('summary survives a JSON round trip on a run record', () {
      const t = TimingSummary(early: 2, onTime: 30, late: 4, typicalMs: 15);
      final r = RunRecord(
          at: DateTime(2026, 12, 9), mode: PracticeMode.tempo, speed: 1, hands: Hands.both, hit: 36, missed: 0, wrong: 0, total: 36, seconds: 40, timing: t);
      final back = RunRecord.fromJson(r.toJson());
      expect(back.timing!.toJson(), t.toJson());
      final plain = RunRecord.fromJson({...r.toJson()}..remove('tm'));
      expect(plain.timing, isNull); // runs saved before timing feedback
    });

    test('calibration: median of taps near a click', () {
      expect(latencyFromTaps([0.04, 0.05, 0.06, 0.045, 0.4]), closeTo(0.0475, 1e-9));
      expect(latencyFromTaps([0.04, 0.05, 0.4]), isNull);
    });
  });

  testWidgets('a press is timed against the clock, not the last frame', (tester) async {
    final score = quarters();
    final kb = KeyboardState();
    var us = 0;
    final s = PracticeSession(score: score, keyboard: kb, metronome: Metronome(), vsync: const TestVSync(), clockMicros: () => us);
    final ns = score.notes;
    s.play(); // armed
    kb.noteOn(60, 50);
    expect(s.performance[ns[0].id]!.offset, isNull); // started the run: on time by definition
    expect(s.performance[ns[0].id]!.velocity, 50);
    for (var i = 0; i < 31; i++) {
      us += 16000;
      await tester.pump(const Duration(milliseconds: 16));
    }
    final rate = 120 / 60 * ticksPerQuarter;
    us += 9000; // 9 ms after the last frame
    final expected = (s.tick.value + 0.009 * rate - ns[1].onset) / rate;
    kb.noteOn(62, 100);
    final h = s.performance[ns[1].id]!;
    expect(h.offset, closeTo(expected, 1e-6));
    expect(h.offset, isNot(closeTo((s.tick.value - ns[1].onset) / rate, 1e-3)));
    expect(h.velocity, 100);
    expect(h.window, closeTo(0.05, 1e-9)); // 120 bpm: 10% of 0.5 s is 50 ms
    expect(s.stateOf(ns[1]), NoteState.hit);

    s.seekTo(ns[1].onset.toDouble()); // seeking back forgets them, as it does the hits
    expect(s.performance[ns[1].id], isNull);
    expect(s.performance[ns[0].id], isNotNull);
    s.dispose();
  });

  testWidgets('a press Bluetooth held up is timed from when the key went down', (tester) async {
    final ns = quarters().notes;
    final kb = KeyboardState();
    var us = 0;
    final s = PracticeSession(score: quarters(), keyboard: kb, metronome: Metronome(), vsync: const TestVSync(), clockMicros: () => us);
    Future<void> frames(int n) async {
      for (var i = 0; i < n; i++) {
        us += 16000;
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    s.play(); // armed
    us += 30000;
    kb.noteOn(60, 60, agoMicros: 30000); // went down at 0, arrived at 30 ms
    await frames(1);
    expect(s.tick.value, closeTo(0.046 * 1920, 1e-6)); // the playhead has run since the key, not since it arrived
    await frames(29); // 0.51 s after the key
    us += 5000;
    kb.noteOn(62, 60, agoMicros: 20000); // went down at 0.495 s, a beat being 0.5 s
    expect(s.performance[ns[1].id]!.offset, closeTo(-0.005, 1e-6));
    s.dispose();
  });

  testWidgets('the playhead runs from the press that starts a run, and keeps what a frame overshoots', (tester) async {
    final kb = KeyboardState();
    var us = 0;
    final s = PracticeSession(score: quarters(), keyboard: kb, metronome: Metronome(), vsync: const TestVSync(), clockMicros: () => us);
    final rate = 120 / 60 * ticksPerQuarter;
    s.play(); // armed
    kb.noteOn(60, 50);
    us += 12000; // the first frame comes 12 ms after the press
    await tester.pump(const Duration(milliseconds: 16));
    expect(s.tick.value, closeTo(0.012 * rate, 1e-6));
    us += 16000;
    await tester.pump(const Duration(milliseconds: 16));
    expect(s.tick.value, closeTo(0.028 * rate, 1e-6));

    s.seekTo(0);
    s.play();
    s.play(); // count in: a 4/4 bar at 120 bpm is 2 s
    await tester.pump(const Duration(milliseconds: 30)); // first frame, straight after play
    for (var i = 0; i < 67; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(s.state, SessionState.playing);
    expect(s.tick.value, closeTo(0.01 * rate, 1e-6)); // 67 frames of 30 ms: 10 ms into the song

    // A loop wrap keeps its overshoot too: 20 ms before the end, a 30 ms frame lands 10 ms in.
    final nearEnd = s.score.length - 0.02 * rate;
    s
      ..setMode(PracticeMode.listen)
      ..setLoop(on: true)
      ..seekTo(nearEnd)
      ..play();
    await tester.pump(const Duration(milliseconds: 30)); // first frame
    await tester.pump(const Duration(milliseconds: 30));
    expect(s.tick.value, closeTo(0.01 * rate, 1e-6));
    // Tempo mode wraps into its count-in (2 s long, ending at tick 0).
    s
      ..setMode(PracticeMode.tempo)
      ..seekTo(nearEnd)
      ..play()
      ..play();
    await tester.pump(const Duration(milliseconds: 30)); // first frame
    for (var i = 0; i < 68; i++) {
      await tester.pump(const Duration(milliseconds: 30)); // count-in (10 ms over), then 30 ms: 20 ms past the end
    }
    expect(s.state, SessionState.countIn);
    expect(s.tick.value, closeTo((0.02 - 2) * rate, 1e-6));
    s.dispose();
  });

  testWidgets('latency comes off a hit unless your own first note set the pulse with nothing to follow', (tester) async {
    final ns = quarters().notes;
    final kb = KeyboardState();
    var us = 0;
    final s = PracticeSession(score: quarters(), keyboard: kb, metronome: _SilentMetronome(), vsync: const TestVSync(), clockMicros: () => us);
    Future<void> frames(int n) async {
      for (var i = 0; i < n; i++) {
        us += 16000;
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    s.play(); // armed
    kb.noteOn(60, 60);
    await frames(31); // about a beat at 120 bpm
    kb.noteOn(62, 60);
    s.setMetronome(true); // now there is a click to follow
    await frames(31);
    kb.noteOn(64, 60);
    final own = s.performance[ns[1].id]!, led = s.performance[ns[2].id]!;
    expect((own.selfTimed, led.selfTimed), (true, false));
    expect(own.offsetAfter(0.08), own.offset);
    expect(led.offsetAfter(0.08), closeTo(led.offset! - 0.08, 1e-9));
    expect(summarizeTiming([own], latency: 0.08)!.onTime, 1); // 4 ms early as played; 84 ms early if corrected

    s.setMetronome(false);
    s.seekTo(0);
    s.play();
    s.play(); // a count-in sets the pulse, even a silent one
    await frames(126);
    kb.noteOn(60, 60);
    expect(s.performance[ns[0].id]!.selfTimed, isFalse);
    s.dispose();
  });

  testWidgets('a loop your own first note started is still self-timed on its later passes', (tester) async {
    final ns = quarters().notes;
    final kb = KeyboardState();
    var us = 0;
    final s = PracticeSession(score: quarters(), keyboard: kb, metronome: _SilentMetronome(), vsync: const TestVSync(), clockMicros: () => us)
      ..setLoop(on: true);
    s.play(); // armed
    kb.noteOn(60, 60);
    // Two bars (4 s), then the next pass's silent count-in (2 s).
    for (var i = 0; i < 375; i++) {
      us += 16000;
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect((s.state, s.performance[ns[0].id]), (SessionState.playing, null));
    kb.noteOn(60, 60);
    expect(s.performance[ns[0].id]!.selfTimed, isTrue);
    s.dispose();
  });

  testWidgets('muted input (settings open) neither starts nor scores a run', (tester) async {
    final kb = KeyboardState();
    final s = PracticeSession(score: quarters(), keyboard: kb, metronome: Metronome(), vsync: const TestVSync());
    s.setMode(PracticeMode.wait);
    s.inputMuted = true;
    kb.noteOn(60, 70);
    kb.noteOn(61, 70);
    expect((s.state, s.stats.hit, s.wrongNotes.length), (SessionState.stopped, 0, 0));
    s.dispose();
  });

  testWidgets('wait mode records velocity but no timing', (tester) async {
    final score = quarters();
    final kb = KeyboardState();
    final s = PracticeSession(score: score, keyboard: kb, metronome: Metronome(), vsync: const TestVSync(), clockMicros: pressClock(kb));
    s.setMode(PracticeMode.wait);
    kb.noteOn(60, 70);
    kb.noteOn(62, 80);
    expect(s.performance.values.map((h) => (h.velocity, h.offset)), [(70, null), (80, null)]);
    s.dispose();
  });

  group('MIDI round trip', () {
    test('half the median round trip; nothing back means no measurement', () async {
      final back = StreamController<int>.broadcast(sync: true);
      final sent = <(int, int)>[];
      final trip = await measureMidiRoundTrip(
        send: (n, v) {
          sent.add((n, v));
          if (v > 0) Timer(const Duration(milliseconds: 30), () => back.add(n)); // a piano echoing after 30 ms
        },
        returns: [back.stream],
        count: 4,
        gap: Duration.zero,
      );
      expect(trip, inInclusiveRange(0.025, 0.2));
      expect(sent, [for (var i = 0; i < 4; i++) ...[(108, 1), (108, 0)]]); // every note released again

      final silent = await measureMidiRoundTrip(
          send: (_, _) {}, returns: [back.stream], count: 3, gap: Duration.zero, timeout: const Duration(milliseconds: 20));
      expect(silent, isNull);
      await back.close();
    });
  });

  group('dynamics parsing', () {
    test('marks and hairpins land on the right ticks and staves', () {
      final score = quarters(
        bars: 3,
        directions: {0: dyn('p'), 2: dyn('ff', placement: 'above')},
        mid: {0: wedge('crescendo'), 1: wedge('stop')},
      );
      expect(score.dynamics.map((d) => (d.tick, d.staff, d.text, d.level, d.below)), [
        (0, 0, 'p', -2, true),
        (8 * ticksPerQuarter, 0, 'ff', 4, false),
      ]);
      final h = score.hairpins.single;
      expect((h.start, h.end, h.crescendo), (2 * ticksPerQuarter, 6 * ticksPerQuarter, true));
    });

    test('levels, accents and the offset element', () {
      expect([for (final t in ['pp', 'p', 'mp', 'mf', 'f', 'ff']) dynamicLevel(t)], [-4, -2, -1, 1, 2, 4]);
      expect(dynamicLevel('fp'), -2); // loud attack, then piano
      expect(dynamicLevel('sfz'), isNull);
      expect(isAccent('sfz'), isTrue);
      expect(isAccent('fp'), isFalse);
      final score = quarters(directions: {
        1: '<direction><direction-type><dynamics><mf/></dynamics></direction-type><offset>2</offset></direction>',
      });
      expect(score.dynamics.single.tick, 4 * ticksPerQuarter + 2 * ticksPerQuarter);
    });

    test('repeats unroll the marks too, and a second staff keeps its own', () {
      const n = '<note><pitch><step>C</step><octave>4</octave></pitch><duration>4</duration><type>whole</type><staff>1</staff></note>'
          '<backup><duration>4</duration></backup>'
          '<note><pitch><step>C</step><octave>3</octave></pitch><duration>4</duration><type>whole</type><staff>2</staff></note>';
      final score = parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
          '<measure number="1"><attributes><divisions>1</divisions><staves>2</staves><time><beats>4</beats><beat-type>4</beat-type></time></attributes>'
          '${dyn('mf', staff: 2)}<barline location="left"><repeat direction="forward"/></barline>$n'
          '<barline location="right"><repeat direction="backward"/></barline></measure></part></score-partwise>');
      expect(score.measures.length, 2);
      expect(score.dynamics.map((d) => (d.tick, d.staff)), [(0, 1), (4 * ticksPerQuarter, 1)]);
    });

    test('bundled songs with dynamics parse them', () {
      final score = parseScoreBytes(File('assets/catalogue/public/danny_boy.mxl').readAsBytesSync());
      expect(score.dynamics, isNotEmpty);
      expect(score.dynamics.every((d) => d.tick >= 0 && d.tick <= score.length), isTrue);
    });
  });

  group('dynamics judging', () {
    // p for a bar, f for a bar: playing the second bar louder follows the mark.
    final score = quarters(directions: {0: dyn('p'), 1: dyn('f')});
    final ns = score.notes;
    bool all(ScoreNote _) => true;

    PerformanceLog log(List<int> velocities) {
      final l = PerformanceLog();
      for (var i = 0; i < velocities.length; i++) {
        l.record(hit(ns[i], velocities[i]));
      }
      return l;
    }

    DynamicsVerdict verdict(PerformanceLog l) => DynamicsJudge.of(score).judge(l, all).marks[score.dynamics[1]]!;

    test('a change of level is judged against your own playing, not fixed velocities', () {
      expect(DynamicsJudge.of(score).judge(PerformanceLog(), all).marks[score.dynamics[1]], DynamicsVerdict.pending);
      expect(DynamicsJudge.of(score).judge(log([40, 42, 41, 40]), all).marks[score.dynamics[1]], DynamicsVerdict.pending);
      expect(verdict(log([40, 42, 41, 40, 70, 72, 71, 69])), DynamicsVerdict.followed);
      expect(verdict(log([40, 42, 41, 40, 41, 40, 42, 41])), DynamicsVerdict.notFollowed);
      expect(verdict(log([70, 72, 71, 69, 40, 42, 41, 40])), DynamicsVerdict.notFollowed); // softer: wrong way
      // A light touch on a soft keyboard still follows it when the change is clear.
      expect(verdict(log([18, 19, 18, 18, 26, 27, 26, 27])), DynamicsVerdict.followed);
      // The opening level has nothing to compare against.
      expect(DynamicsJudge.of(score).judge(log([40, 42, 41, 40, 70, 72, 71, 69]), all).marks.containsKey(score.dynamics[0]), isFalse);
    });

    test('hairpins rise or fall, accents stand out', () {
      final s = quarters(mid: {0: wedge('diminuendo'), 1: wedge('stop')}, directions: {1: dyn('sfz')});
      final notes = s.notes;
      PerformanceLog l(List<int> v) {
        final log = PerformanceLog();
        for (var i = 0; i < v.length; i++) {
          log.record(hit(notes[i], v[i]));
        }
        return log;
      }

      final judge = DynamicsJudge.of(s);
      // Hairpin covers notes 2..5 plus the arrival note 6.
      expect(judge.judge(l([80, 80, 80, 74, 66, 60, 55, 55]), all).hairpins.values.single, DynamicsVerdict.followed);
      expect(judge.judge(l([80, 80, 60, 66, 74, 80, 82, 80]), all).hairpins.values.single, DynamicsVerdict.notFollowed);
      final accent = s.dynamics.single;
      expect(judge.judge(l([60, 60, 60, 60, 90, 60, 60, 60]), all).marks[accent], DynamicsVerdict.followed);
      expect(judge.judge(l([60, 60, 60, 60, 61, 60, 60, 60]), all).marks[accent], DynamicsVerdict.notFollowed);
    });

    test('songs without marks: balance and evenness', () {
      final twinkle = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
      expect(DynamicsJudge.of(twinkle).hasMarks, isFalse);
      final playable = twinkle.notes.where((n) => n.playable).toList();
      final l = PerformanceLog();
      for (final (i, n) in playable.indexed) {
        l.record(hit(n, n.staff == 0 ? 80 + (i % 2) : 60));
      }
      final r = DynamicsJudge.of(twinkle).judge(l, (_) => true);
      expect(r.balance, greaterThan(r.step));
      expect(r.unevenness, lessThan(DynamicsReport.evenLimit));
      expect(r.lines, [
        'Balance: the right hand sings over the left',
        startsWith('Evenness: steady'),
      ]);

      final bumpy = PerformanceLog();
      for (final (i, n) in playable.indexed) {
        bumpy.record(hit(n, i.isEven ? 50 : 90));
      }
      final b = DynamicsJudge.of(twinkle).judge(bumpy, (_) => true);
      expect(b.unevenness, greaterThan(DynamicsReport.evenLimit));
      // One hand practised: no balance to speak of.
      expect(DynamicsJudge.of(twinkle).judge(l, (n) => n.staff == 0).balance, isNull);
    });
  });

  group('off means unchanged', () {
    Future<({PracticeSession session, ProgressStore store})> playRun(WidgetTester tester, FeedbackSettings fb, int velocity) async {
      final score = quarters(directions: {0: dyn('p'), 1: dyn('f')});
      final kb = KeyboardState();
      var us = 0;
      final s = PracticeSession(score: score, keyboard: kb, metronome: Metronome(), vsync: const TestVSync(), clockMicros: () => us);
      final store = ProgressStore();
      final rec = RunRecorder(s, songId: 'x', store: store, feedback: fb);
      s.play();
      kb.noteOn(60, velocity);
      kb.noteOff(60);
      final pressAt = {for (final n in score.notes.skip(1)) n.onset + 40: n.midi}; // a little late
      final skip = score.notes[5].midi; // miss one
      for (var i = 0; i < 300 && s.state != SessionState.finished; i++) {
        us += 16000;
        await tester.pump(const Duration(milliseconds: 16));
        for (final e in pressAt.entries.toList()) {
          if (s.tick.value >= e.key) {
            pressAt.remove(e.key);
            if (e.value == skip && e.key > score.notes[4].onset + 40) continue;
            kb.noteOn(e.value, velocity);
            kb.noteOff(e.value);
          }
        }
      }
      rec.dispose();
      await tester.pump();
      return (session: s, store: store);
    }

    FeedbackSettings settings(bool on, {int latency = 0}) => FeedbackSettings()
      ..setTiming(on)
      ..setDynamics(on)
      ..setLatency(latency);

    testWidgets('scoring, accuracy and the saved run match with feedback on or off', (tester) async {
      final off = await playRun(tester, settings(false), 90);
      final on = await playRun(tester, settings(true, latency: 120), 30);
      expect(off.session.state, SessionState.finished);
      expect(on.session.stats, off.session.stats);
      expect(on.session.accuracy, off.session.accuracy);
      expect(off.session.stats.missed, 1);
      final a = off.store.runsFor('x').single, b = on.store.runsFor('x').single;
      expect((b.hit, b.missed, b.wrong, b.total, b.accuracy), (a.hit, a.missed, a.wrong, a.total, a.accuracy));
      expect(a.timing, isNull); // off: nothing extra saved
      expect(a.toJson().containsKey('tm'), isFalse);
      expect(b.timing, isNotNull);
      expect(b.timing!.total, b.hit - 1); // all but the note that started the run

      expect(feedbackLines(off.session, settings(false)), isEmpty);
      expect(feedbackLines(on.session, settings(true)).map((l) => l.text), contains(startsWith('Timing: ')));
      off.session.dispose();
      on.session.dispose();
    });

    testWidgets('the score view draws no feedback with both switches off', (tester) async {
      final score = quarters(directions: {0: dyn('p'), 1: dyn('f')}, mid: {0: wedge('crescendo'), 1: wedge('stop')});
      final s = PracticeSession(score: score, keyboard: KeyboardState(), metronome: Metronome(), vsync: const TestVSync());
      const colors = NoteColors(
          ink: Colors.black, hit: Colors.green, missed: Colors.grey, wrong: Colors.red, cursor: Colors.blue, loop: Colors.purple);
      final fb = settings(false);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ScoreView(session: s, colors: colors, feedback: fb))));
      ScorePainter painter() => tester.widgetList<CustomPaint>(find.byType(CustomPaint)).map((c) => c.painter).whereType<ScorePainter>().single;
      expect((painter().timing, painter().dynamics), (null, null));

      fb.setTiming(true);
      fb.setDynamics(true);
      await tester.pump();
      expect(painter().timing, isNotNull);
      expect(painter().dynamics, isNotNull);
      expect(tester.takeException(), isNull); // marks and hairpins paint
      await tester.pumpWidget(const SizedBox());
      s.dispose();
    });

    testWidgets('scrolling to the next line slides the painted score instead of painting it again', (tester) async {
      final s = PracticeSession(score: quarters(bars: 40), keyboard: KeyboardState(), metronome: _SilentMetronome(), vsync: const TestVSync());
      const colors = NoteColors(
          ink: Colors.black, hit: Colors.green, missed: Colors.grey, wrong: Colors.red, cursor: Colors.blue, loop: Colors.purple);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ScoreView(session: s, colors: colors))));
      ScorePainter painter() => tester.widgetList<CustomPaint>(find.byType(CustomPaint)).map((c) => c.painter).whereType<ScorePainter>().single;
      double slid() => tester.getTopLeft(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ScorePainter)).dy;
      final top = slid();

      s.seekTo(painter().layout.lines[1].startTick.toDouble());
      s.play(); // armed: the view scrolls to the playhead's line
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      final at = slid();
      final layer = tester.renderObject<RenderRepaintBoundary>(
          find.ancestor(of: find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ScorePainter), matching: find.byType(RepaintBoundary)).first);
      layer.debugResetMetrics();
      await tester.pump(const Duration(milliseconds: 100));
      expect((painter().linePos, painter().below > 0), (0.0, true));
      // Moved by what is around it (counted as asymmetric), not painted again with it.
      expect((layer.debugSymmetricPaintCount, layer.debugAsymmetricPaintCount), (0, 1));
      expect(slid() < at && at < top, isTrue); // moving up

      await tester.pumpAndSettle();
      expect((painter().linePos, painter().below, slid()), (1.0, 0.0, top));
      await tester.pumpWidget(const SizedBox());
      s.dispose();
    });
  });
}
