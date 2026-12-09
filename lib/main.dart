import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_services.dart';
import 'input/keyboard_state.dart';
import 'library/song_library.dart';
import 'midi/midi_connection.dart';
import 'practice/metronome.dart';
import 'practice/piano_synth.dart';
import 'ui/home_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final keyboard = KeyboardState();
  final prefs = await SharedPreferences.getInstance();
  final services = AppServices(
    keyboard: keyboard,
    midi: MidiConnection(keyboard, prefs),
    library: SongLibrary(),
    metronome: Metronome(),
    synth: PianoSynth(),
    prefs: prefs,
  );
  runApp(PianoLearnApp(services: services));
  await Future.wait([
    services.midi.init(),
    // After the library: the first run carries its best scores into the history.
    services.library.load().then((_) => services.progress.load(legacyBests: {
          for (final s in services.library.songs) s.id: ?s.best,
          for (final (id, r) in services.exercises.recent) id: ?r.best,
        })),
  ]);
}

class PianoLearnApp extends StatelessWidget {
  const PianoLearnApp({super.key, required this.services});
  final AppServices services;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF0284C7);
    return ValueListenableBuilder(
      valueListenable: services.themeMode,
      builder: (context, mode, _) => MaterialApp(
        title: 'Piano Learn',
        debugShowCheckedModeBanner: false,
        themeMode: mode,
        // Light: plain white paper with black notation.
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: seed).copyWith(surface: Colors.white, onSurface: Colors.black),
        ),
        darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark),
        home: HomeShell(services: services),
      ),
    );
  }
}
