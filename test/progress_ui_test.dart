import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/practice_session.dart';
import 'package:piano_learn/progress/progress_store.dart';
import 'package:piano_learn/progress/run_record.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/ui/practice_stats.dart';
import 'package:piano_learn/ui/song_progress.dart';
import 'package:piano_learn/ui/trouble_bar_strip.dart';

void main() {
  RunRecord run({double speed = 1, int missed = 2, int? loopStart, int? loopEnd, int total = 42}) => RunRecord(
      at: DateTime(2026, 12, 1, 10),
      mode: PracticeMode.tempo,
      speed: speed,
      hands: Hands.both,
      loopStart: loopStart,
      loopEnd: loopEnd,
      hit: 40,
      missed: missed,
      wrong: 1,
      total: total,
      seconds: 75);

  for (final brightness in Brightness.values) {
    testWidgets('progress views lay out in ${brightness.name} mode', (tester) async {
      final score = parseScoreBytes(File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync());
      final session = PracticeSession(score: score, keyboard: KeyboardState(), metronome: Metronome(), vsync: const TestVSync());
      final bars = score.measures.length;
      final store = ProgressStore();
      store.addRun('s', run(), barErrors: [for (var i = 0; i < bars; i++) i == 2 ? 3 : i == 3 ? 2 : 0], barsPlayed: List.filled(bars, true));
      store.addRun('s', run(speed: 0.5, missed: 0, total: 40));
      store.addRun('s', run(loopStart: 2, loopEnd: 3, total: 90)); // stopped early
      store.legacyBest['s'] = 0.8;
      store.addPracticeTime(DateTime.now(), const Duration(minutes: 12));

      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: Scaffold(
          appBar: AppBar(actions: [PracticeTimeButton(progress: store)]),
          body: Builder(
            builder: (context) => Column(children: [
              TextButton(
                onPressed: () => showSongProgress(context, progress: store, songId: 's', title: 'Twinkle'),
                child: const Text('open progress'),
              ),
              SizedBox(height: 36, child: TroubleBarStrip(session: session, progress: store, songId: 's')),
            ]),
          ),
        ),
      ));

      // The weakest section is bars 3-4 (indexes 2-3).
      await tester.tap(find.text('Loop weakest bars'));
      expect((session.loopOn, session.loopStart, session.loopEnd), (true, 2, 3));

      await tester.tap(find.text('open progress'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Best before run history was kept: 80%'), findsOneWidget);
      expect(find.textContaining('Bars 3–4 · stopped early'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget); // best-per-speed row
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Today 12 min'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Last 7 days · 12 min'), findsOneWidget);
      expect(find.text('1 day in a row'), findsOneWidget);
      session.dispose();
    });
  }
}
