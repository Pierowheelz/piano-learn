import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/practice_session.dart';
import 'package:piano_learn/progress/practice_time.dart';
import 'package:piano_learn/progress/progress_store.dart';
import 'package:piano_learn/progress/run_record.dart';
import 'package:piano_learn/progress/run_recorder.dart';
import 'package:piano_learn/progress/trouble.dart';
import 'package:piano_learn/score/musicxml_parser.dart';

import 'press_clock.dart';

RunRecord run({
  int minute = 0,
  DateTime? at,
  PracticeMode mode = PracticeMode.tempo,
  double speed = 1,
  Hands hands = Hands.both,
  int? loopStart,
  int? loopEnd,
  int hit = 10,
  int missed = 0,
  int wrong = 0,
  int total = 10,
}) =>
    RunRecord(
      at: at ?? DateTime(2026, 12, 1, 10, minute),
      mode: mode,
      speed: speed,
      hands: hands,
      loopStart: loopStart,
      loopEnd: loopEnd,
      hit: hit,
      missed: missed,
      wrong: wrong,
      total: total,
      seconds: 30,
    );

void main() {
  group('run records', () {
    test('survive a JSON round trip, with and without a loop section', () {
      for (final r in [run(wrong: 2, missed: 1, hit: 9), run(mode: PracticeMode.wait, speed: 0.75, hands: Hands.left, loopStart: 4, loopEnd: 7)]) {
        final back = RunRecord.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
        expect(back.toJson(), r.toJson());
        expect(back.at, r.at);
        expect(back.wholeSong, r.wholeSong);
      }
    });

    test('accuracy counts wrong notes; a stopped run is scored on what was played', () {
      expect(run(hit: 8, missed: 2).accuracy, 0.8);
      expect(run(hit: 8, missed: 0, wrong: 2, total: 8).accuracy, 0.8);
      final stopped = run(hit: 4, missed: 1, total: 40);
      expect(stopped.complete, isFalse);
      expect(stopped.accuracy, 0.8);
    });

    test('best per setting: complete whole-song runs only, fastest first', () {
      final bests = bestBySetting([
        run(minute: 1, speed: 0.5, mode: PracticeMode.wait),
        run(minute: 2, hit: 7, missed: 3),
        run(minute: 3, hit: 9, missed: 1),
        run(minute: 4, hit: 8, missed: 2),
        run(minute: 5, hit: 10, loopStart: 0, loopEnd: 3), // a section: ignored
        run(minute: 6, hit: 5, missed: 0, total: 40), // stopped early: ignored
        run(minute: 7, hands: Hands.right, hit: 6, missed: 4),
      ]);
      expect(bests.map((b) => (b.best.speed, b.best.mode, b.best.hands, b.best.accuracy, b.runs)), [
        (1.0, PracticeMode.tempo, Hands.both, 0.9, 3),
        (1.0, PracticeMode.tempo, Hands.right, 0.6, 1),
        (0.5, PracticeMode.wait, Hands.both, 1.0, 1),
      ]);
    });

    test('compacting keeps the newest runs and every personal best', () {
      final runs = [
        run(minute: 0, hit: 10), // the best at 100%: kept though old
        for (var i = 1; i <= 20; i++) run(minute: i, hit: 5, missed: 5),
      ];
      final kept = compactRuns(runs, keep: 5);
      expect(kept.length, 6);
      expect(kept.first, runs.first);
      expect(kept.sublist(1), runs.sublist(16));
      expect(compactRuns(runs, keep: 50), runs);
    });
  });

  group('progress store', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('progress_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('first load carries the library\'s best scores over; later loads keep the file', () async {
      final store = ProgressStore();
      await store.load(dir: dir, legacyBests: {'a': 0.92});
      expect(store.legacyBest, {'a': 0.92});
      await store.addRun('a', run(hit: 9, missed: 1));

      final again = ProgressStore();
      await again.load(dir: dir, legacyBests: {'a': 0.99, 'b': 0.5}); // not a first load: ignored
      expect(again.legacyBest, {'a': 0.92});
      expect(again.runsFor('a').single.accuracy, 0.9);
      expect(again.runsFor('b'), isEmpty);
      expect(again.troubleFor('a'), isNull);

      await again.addRun('a', run(), barErrors: [0, 2], barsPlayed: [true, true]);
      final third = ProgressStore();
      await third.load(dir: dir);
      expect(third.troubleFor('a'), [0, 2]);

      third.addPracticeTime(DateTime(2026, 12, 9, 12), const Duration(minutes: 3));
      await third.savePracticeTime();
      final fourth = ProgressStore();
      await fourth.load(dir: dir);
      expect(fourth.practiceDays, {'2026-12-09': 180000});
    });

    test('changes made together are saved by one write, later ones by another', () async {
      final store = ProgressStore();
      await store.load(dir: dir);
      final a = store.addRun('a', run()), b = store.addRun('b', run());
      expect(identical(a, b), isTrue);
      await a;
      expect(File('${dir.path}/progress.json').readAsStringSync(), allOf(contains('"a"'), contains('"b"')));
      final c = store.addRun('c', run());
      expect(identical(a, c), isFalse);
      await c;
      final again = ProgressStore();
      await again.load(dir: dir);
      expect([for (final id in ['a', 'b', 'c']) again.runsFor(id).length], [1, 1, 1]);
    });

    test('migration skips songs that were never finished', () {
      expect(migrateLegacyBests({'a': 0.8, 'b': null}), {'a': 0.8});
    });

    test('an unreadable file is set aside, not overwritten', () async {
      File('${dir.path}/progress.json').writeAsStringSync('{not json');
      final store = ProgressStore();
      await store.load(dir: dir, legacyBests: {'a': 0.7});
      expect(store.legacyBest, {'a': 0.7});
      expect(File('${dir.path}/progress.json.bad').readAsStringSync(), '{not json');
    });

    test('forgetting a song drops its runs and legacy best', () async {
      final store = ProgressStore();
      await store.load(dir: dir, legacyBests: {'a': 0.7});
      await store.addRun('a', run());
      await store.forget('a');
      expect(store.runsFor('a'), isEmpty);
      expect(store.legacyBest, isEmpty);
    });
  });

  group('bar trouble', () {
    test('errors add up on the bars a run played; other bars are left alone', () {
      var t = addRunTrouble(null, errors: [2, 0, 1, 0], played: [true, true, true, false]);
      expect(t, [2, 0, 1, 0]);
      t = addRunTrouble(t, errors: [1, 0, 0, 3], played: [true, true, false, true]);
      expect(t[0], closeTo(2 * troubleDecay + 1, 1e-9));
      expect(t.sublist(1), [0, 1, 3]); // bar 3 wasn't played again: unchanged
    });

    test('a bar played cleanly cools down until it no longer counts', () {
      var t = addRunTrouble(null, errors: [2], played: [true]);
      var passes = 0;
      while (troubleLevels(t)[0] > 0) {
        t = addRunTrouble(t, errors: [0], played: [true]);
        passes++;
      }
      expect(passes, 5);
      expect(weakestBars(t), isNull);
    });

    test('a tally for a different bar count starts again', () {
      expect(addRunTrouble([5, 5], errors: [0, 1, 0], played: [true, true, true]), [0, 1, 0]);
    });

    test('levels are relative to the worst bar, and a single slip stays faint', () {
      expect(troubleLevels([0, 3, 6, 0.1]), [0, 0.5, 1, 0]);
      expect(troubleLevels([0, 1, 0])[1], closeTo(1 / 3, 1e-9));
    });

    test('weakest bars: the worst bar plus bad neighbours, at most four', () {
      expect(weakestBars([0, 0, 0]), isNull);
      expect(weakestBars([]), isNull);
      expect(weakestBars([0, 0, 4, 0, 0]), (start: 2, end: 2));
      expect(weakestBars([0, 2, 4, 3, 0, 0]), (start: 1, end: 3));
      expect(weakestBars([0, 1, 4, 3, 0, 0]), (start: 2, end: 3)); // bar 1 is under 40% of the worst
      expect(weakestBars([3, 3, 3, 5, 3, 3, 3]), (start: 1, end: 4)); // capped at four, worst bar kept central
      expect(weakestBars([5, 4, 0, 0, 9]), (start: 4, end: 4)); // the single worst bar wins over a pair
      expect(weakestBars([0, 0, 2, 2], maxBars: 1), (start: 2, end: 2));
    });
  });

  group('practice time', () {
    test('adds up within a day', () {
      final days = <String, int>{};
      addPlayedTime(days, DateTime(2026, 12, 9, 18, 30), const Duration(minutes: 10));
      addPlayedTime(days, DateTime(2026, 12, 9, 21), const Duration(seconds: 90));
      expect(days, {'2026-12-09': 690000});
    });

    test('a stretch across midnight is split between the two days', () {
      final days = <String, int>{};
      addPlayedTime(days, DateTime(2026, 1, 1, 0, 10), const Duration(minutes: 25));
      expect(days, {'2026-01-01': 10 * 60000, '2025-12-31': 15 * 60000});
      addPlayedTime(days, DateTime(2026, 1, 2), const Duration(minutes: 5)); // ending exactly at midnight
      expect(days['2026-01-01'], 15 * 60000);
      expect(days.containsKey('2026-01-02'), isFalse);
    });

    test('last days are listed oldest first, with gaps as zero', () {
      final days = {'2026-12-09': 5, '2026-12-07': 3, '2026-11-30': 9};
      final week = lastDays(days, DateTime(2026, 12, 9, 23, 59), 7);
      expect(week.map((d) => d.ms), [0, 0, 0, 0, 3, 0, 5]);
      expect(week.first.day, DateTime(2026, 12, 3));
      expect(lastDays(days, DateTime(2026, 12, 9), 30).map((d) => d.ms).reduce((a, b) => a + b), 17);
    });

    test('streak counts days in a row, and today not yet practised does not break it', () {
      const m = 60000;
      final today = DateTime(2026, 3, 2, 8);
      expect(practiceStreak({}, today), 0);
      expect(practiceStreak({'2026-03-02': m, '2026-03-01': m, '2026-02-28': m, '2026-02-26': m}, today), 3);
      expect(practiceStreak({'2026-03-01': m, '2026-02-28': m}, today), 2);
      expect(practiceStreak({'2026-03-02': 5000, '2026-03-01': m}, today), 1); // a few seconds today don't count yet
      expect(practiceStreak({'2026-02-28': m}, today), 0);
    });

    test('old days are pruned; times are formatted', () {
      final days = {for (var d = 1; d <= 9; d++) '2026-01-0$d': d};
      pruneDays(days, keep: 3);
      expect(days.keys, ['2026-01-07', '2026-01-08', '2026-01-09']);
      expect([0, 20000, 25 * 60000, 65 * 60000].map(formatPracticeTime), ['0 min', '<1 min', '25 min', '1 h 05 min']);
    });
  });

  group('run recorder', () {
    // Twinkle, right hand: C C G G A A G ...
    const opening = [60, 60, 67, 67, 69, 69, 67];

    ({PracticeSession session, KeyboardState kb, ProgressStore store, RunRecorder recorder, void Function(int) wait}) setUpRun() {
      final kb = KeyboardState();
      final score = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
      final session = PracticeSession(score: score, keyboard: kb, metronome: Metronome(), vsync: const TestVSync(), clockMicros: pressClock(kb))
        ..setMode(PracticeMode.wait)
        ..setHands(Hands.right);
      var now = DateTime(2026, 12, 9, 18);
      final store = ProgressStore();
      final recorder = RunRecorder(session, songId: 'twinkle', store: store, now: () => now);
      return (session: session, kb: kb, store: store, recorder: recorder, wait: (s) => now = now.add(Duration(seconds: s)));
    }

    void press(KeyboardState kb, int midi) {
      kb.noteOn(midi, 80);
      kb.noteOff(midi);
    }

    testWidgets('a stopped run is saved once, with its settings and playing time', (tester) async {
      final t = setUpRun();
      t.session.setSpeed(0.5);
      for (final midi in opening) {
        press(t.kb, midi);
        t.wait(2);
      }
      press(t.kb, 61); // a wrong note
      t.session.pause();
      expect(t.store.runsFor('twinkle'), isEmpty); // paused: the run may carry on
      t.wait(600); // away from the piano: not counted
      t.session.restart();

      final r = t.store.runsFor('twinkle').single;
      expect((r.mode, r.speed, r.hands, r.wholeSong), (PracticeMode.wait, 0.5, Hands.right, true));
      expect((r.hit, r.missed, r.wrong), (7, 0, 1));
      expect(r.complete, isFalse);
      expect(r.seconds, 14);
      expect(t.store.practiceDays, {'2026-12-09': 14000});
      // The wrong note is the trouble, in the bar the playhead was waiting in.
      final wrongBar = t.session.score.measureAt(t.session.score.notes.where((n) => n.staff == 0).elementAt(6).onset);
      final trouble = t.store.troubleFor('twinkle')!;
      expect(trouble[wrongBar], 1);
      expect(trouble.reduce((a, b) => a + b), 1);
      t.recorder.dispose();
      await tester.idle();
      expect(t.store.runsFor('twinkle').length, 1);
      t.session.dispose();
    });

    testWidgets('after seeking back, a run holds only its own notes, and a long silence is not practice', (tester) async {
      final t = setUpRun();
      for (final midi in opening) {
        press(t.kb, midi);
      }
      t.session.seekMeasure(1); // saves the first run; bar 1 (A A G) is cleared
      expect(t.store.runsFor('twinkle').single.hit, 7);
      press(t.kb, 69);
      t.wait(100); // app in the background, or away from the piano
      for (final midi in [69, 67, 65]) {
        press(t.kb, midi);
      }
      t.recorder.dispose();
      await tester.idle();
      final second = t.store.runsFor('twinkle').last;
      expect((second.hit, second.complete), (4, false)); // not 8: bar 0 belongs to the first run
      expect(second.seconds, RunRecorder.idleCap.inSeconds);
      t.session.dispose();
    });

    testWidgets('a run of only a few notes is not saved', (tester) async {
      final t = setUpRun();
      press(t.kb, 60);
      press(t.kb, 60);
      t.session.restart();
      t.recorder.dispose();
      await tester.idle();
      expect(t.store.runsFor('twinkle'), isEmpty);
      expect(t.store.troubleFor('twinkle'), isNotNull); // but it still counts for the heatmap: a looped bar can be this short
      t.session.dispose();
    });

    testWidgets('a looped section is recorded with its bars, and closing the page saves the open run', (tester) async {
      final t = setUpRun();
      t.session.setLoop(on: true, start: 0, end: 1);
      for (final midi in opening) {
        press(t.kb, midi);
      }
      t.recorder.dispose();
      await tester.idle();
      final r = t.store.runsFor('twinkle').single;
      expect((r.loopStart, r.loopEnd, r.hit, r.total), (0, 1, 7, 7));
      expect(r.complete, isTrue);
      t.session.dispose();
    });

    testWidgets('listen mode records nothing', (tester) async {
      final t = setUpRun();
      t.session.setMode(PracticeMode.listen);
      t.session.play();
      for (final midi in opening) {
        press(t.kb, midi);
      }
      t.session.pause();
      t.recorder.dispose();
      await tester.idle();
      expect(t.store.runsFor('twinkle'), isEmpty);
      t.session.dispose();
    });
  });
}
