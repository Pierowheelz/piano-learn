import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:piano_learn/app_services.dart';
import 'package:piano_learn/exercises/exercises.dart';
import 'package:piano_learn/exercises/keys.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/library/song_library.dart';
import 'package:piano_learn/midi/midi_connection.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/piano_synth.dart';
import 'package:piano_learn/ui/home_shell.dart';
import 'package:piano_learn/ui/library_page.dart';
import 'package:piano_learn/ui/play_page.dart';
import 'package:piano_learn/ui/practice_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const portrait = Size(600, 960);
const landscape = Size(1280, 800);

Future<AppServices> makeServices([Map<String, Object> prefs = const {}]) async {
  SharedPreferences.setMockInitialValues(prefs);
  final p = await SharedPreferences.getInstance();
  final keyboard = KeyboardState();
  return AppServices(
    keyboard: keyboard,
    midi: MidiConnection(keyboard, p),
    library: SongLibrary(),
    metronome: Metronome(),
    synth: PianoSynth(),
    prefs: p,
  );
}

Future<void> pump(WidgetTester tester, Widget home, Size size, Brightness brightness) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(colorSchemeSeed: const Color(0xFF0284C7), brightness: brightness),
    home: home,
  ));
  await tester.pump();
}

/// Some history, so best scores and the recent list are on screen.
Map<String, Object> history() {
  const scale = ExerciseSpec(kind: ExerciseKind.scale, key: MusicKey(0, 0, 0));
  final minor = ExerciseSpec(kind: ExerciseKind.scale, key: MusicKey.minorKeys[3], octaves: 2, minorForm: MinorForm.melodic);
  final cadence = ExerciseSpec(kind: ExerciseKind.cadence, key: MusicKey.major[9]);
  Map<String, Object?> record(double? best, int day) =>
      {'best': best, 'plays': 3, 'lastPlayed': DateTime(2026, 1, day).toIso8601String()};
  return {
    'exerciseProgress': jsonEncode({
      scale.id: record(0.95, 5),
      minor.id: record(0.62, 4),
      cadence.id: record(null, 3),
      'sight:C-major:L2': record(0.8, 2),
      'not:an-id:at-all': record(0.5, 1),
    }),
  };
}

void main() {
  for (final (name, size) in [('portrait', portrait), ('landscape', landscape)]) {
    for (final brightness in Brightness.values) {
      testWidgets('practice section lays out in $name, ${brightness.name}', (tester) async {
        final services = await makeServices(history());
        await pump(tester, PracticePage(services: services), size, brightness);
        expect(tester.takeException(), isNull);
        expect(find.text('Scale'), findsOneWidget);
        expect(find.text('95%'), findsWidgets); // best score for the C major scale

        // Every section, in a major and a minor key.
        for (final section in ['Warm-ups', 'Sight reading', 'Scales & arpeggios']) {
          await tester.ensureVisible(find.text(section).first);
          await tester.tap(find.text(section).first);
          await tester.pump();
          expect(tester.takeException(), isNull, reason: section);
          for (final mode in ['Minor', 'Major']) {
            await tester.ensureVisible(find.text(mode));
            await tester.tap(find.text(mode));
            await tester.pump();
            expect(tester.takeException(), isNull, reason: '$section $mode');
          }
        }
        expect(find.text('First steps'), findsNothing);

        // Minor keys offer the minor form for scales.
        await tester.tap(find.text('Minor'));
        await tester.pump();
        expect(find.text('Melodic'), findsOneWidget);
        expect(find.text('C harmonic minor scale'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('choices are remembered and Start opens the exercise', (tester) async {
    final services = await makeServices();
    await pump(tester, PracticePage(services: services), landscape, Brightness.light);
    await tester.tap(find.text('Arpeggio'));
    await tester.tap(find.text('G'));
    await tester.tap(find.text('2 octaves'));
    await tester.tap(find.text('Right hand'));
    await tester.pump();
    expect(find.text('G major arpeggio'), findsOneWidget);
    expect(find.text('Right hand · 2 octaves'), findsOneWidget);
    expect(services.prefs.getString('practice.key'), 'G-major');

    // A fresh page starts from the same choices.
    await tester.pumpWidget(const SizedBox());
    await pump(tester, PracticePage(services: services), landscape, Brightness.light);
    expect(find.text('G major arpeggio'), findsOneWidget);

    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(PlayPage), findsOneWidget);
    expect(services.exercises.recent.single.$1, 'arpeggio:G-major:right:2oct');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a recent exercise opens again from the list', (tester) async {
    final services = await makeServices(history());
    await pump(tester, PracticePage(services: services), landscape, Brightness.dark);
    expect(find.text('Sight reading in C major'), findsOneWidget);
    expect(find.byIcon(Icons.history), findsNothing); // sidebar tiles, unparseable id skipped
    expect(find.byType(ListTile), findsNWidgets(3 + 4));
    await tester.tap(find.text('F♯ melodic minor scale'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(PlayPage), findsOneWidget);
    expect(services.prefs.getString('practice.key'), 'F#-minor');
    expect(tester.takeException(), isNull);
  });

  for (final (name, size) in [('portrait', portrait), ('landscape', landscape)]) {
    testWidgets('library and practice are peer sections in $name', (tester) async {
      final services = await makeServices();
      await pump(tester, HomeShell(services: services), size, Brightness.light);
      expect(tester.takeException(), isNull);
      // Library first; no piano saved, so its connection panel opens.
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(LibraryPage), findsOneWidget);
      expect(find.byType(NavigationRail), size == landscape ? findsOneWidget : findsNothing);
      expect(find.byType(NavigationBar), size == portrait ? findsOneWidget : findsNothing);

      await tester.tap(find.text('Practice').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Scales & arpeggios').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (name, size) in [('portrait', portrait), ('landscape', landscape)]) {
    testWidgets('the settings cog holds dark mode, export and import in $name', (tester) async {
      final services = await makeServices();
      await pump(tester, HomeShell(services: services), size, Brightness.light);
      await tester.pump(const Duration(milliseconds: 500));
      // Bottom left: at the foot of the rail, or the left end of the bottom bar.
      final cog = tester.getRect(find.byTooltip('Settings'));
      expect(cog.left, lessThan(80));
      expect(cog.bottom, greaterThan(size.height - 80));
      await tester.tap(find.byTooltip('Settings'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500)); // the dialog opens
      expect(find.text('Export library'), findsOneWidget);
      expect(find.text('Import library'), findsOneWidget);
      await tester.tap(find.text('Dark mode'));
      await tester.pump();
      expect(services.themeMode.value, ThemeMode.dark);
      expect(tester.takeException(), isNull);
    });
  }
}
