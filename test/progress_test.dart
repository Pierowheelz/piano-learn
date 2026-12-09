import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/practice_session.dart';
import 'package:piano_learn/progress/progress_store.dart';
import 'package:piano_learn/progress/run_record.dart';
import 'package:piano_learn/progress/run_recorder.dart';
import 'package:piano_learn/score/musicxml_parser.dart';

RunRecord run({
  int minute = 0,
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
      at: DateTime(2026, 12, 1, 10, minute),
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

  group('run recorder', () {
    // Twinkle, right hand: C C G G A A G ...
    const opening = [60, 60, 67, 67, 69, 69, 67];

    ({PracticeSession session, KeyboardState kb, ProgressStore store, RunRecorder recorder, void Function(int) wait}) setUpRun() {
      final kb = KeyboardState();
      final score = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
      final session = PracticeSession(score: score, keyboard: kb, metronome: Metronome(), vsync: const TestVSync())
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
      t.recorder.dispose();
      expect(t.store.runsFor('twinkle').length, 1);
      t.session.dispose();
    });

    testWidgets('a run of only a few notes is not saved', (tester) async {
      final t = setUpRun();
      press(t.kb, 60);
      press(t.kb, 60);
      t.session.restart();
      t.recorder.dispose();
      expect(t.store.runsFor('twinkle'), isEmpty);
      t.session.dispose();
    });

    testWidgets('a looped section is recorded with its bars, and closing the page saves the open run', (tester) async {
      final t = setUpRun();
      t.session.setLoop(on: true, start: 0, end: 1);
      for (final midi in opening) {
        press(t.kb, midi);
      }
      t.recorder.dispose();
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
      expect(t.store.runsFor('twinkle'), isEmpty);
      t.session.dispose();
    });
  });
}
