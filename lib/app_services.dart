import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'exercises/exercise_progress.dart';
import 'input/keyboard_state.dart';
import 'library/song_library.dart';
import 'midi/midi_connection.dart';
import 'midi/midi_out.dart';
import 'practice/feedback_settings.dart';
import 'practice/metronome.dart';
import 'practice/note_output.dart';
import 'practice/piano_synth.dart';
import 'progress/progress_store.dart';

/// Long-lived app objects shared by every page.
class AppServices {
  AppServices({required this.keyboard, required this.midi, required this.library, required this.metronome, required this.synth, required this.prefs})
      : themeMode = ValueNotifier(ThemeMode.values.asNameMap()[prefs.getString('themeMode')] ?? ThemeMode.system),
        showFingering = ValueNotifier(prefs.getBool('showFingering') ?? false),
        exercises = ExerciseProgress(prefs);

  final KeyboardState keyboard;
  final MidiConnection midi;
  final SongLibrary library;

  /// Run history and practice stats.
  final ProgressStore progress = ProgressStore();
  final Metronome metronome;
  final PianoSynth synth;

  /// The app's own notes: on the piano over MIDI if that's switched on in the
  /// connection panel and a keyboard is connected, otherwise on [synth].
  late final NoteOutput sound = MidiOut(midi, fallback: synth);
  final SharedPreferences prefs;

  /// Best scores and history for scales, warm-ups and sight reading.
  final ExerciseProgress exercises;

  /// Light / dark choice, remembered. System default until first toggled.
  final ValueNotifier<ThemeMode> themeMode;

  void setThemeMode(ThemeMode mode) {
    themeMode.value = mode;
    prefs.setString('themeMode', mode.name);
  }

  /// Suggested finger numbers on every note, remembered across songs.
  final ValueNotifier<bool> showFingering;

  void setShowFingering(bool on) {
    showFingering.value = on;
    prefs.setBool('showFingering', on);
  }

  /// Timing and dynamics feedback switches and the MIDI latency offset.
  late final FeedbackSettings feedback = FeedbackSettings(prefs);

  /// Hands-separate practice: the app plays the other hand. On by default.
  bool get playAlong => prefs.getBool('playAlong') ?? true;
  set playAlong(bool on) => prefs.setBool('playAlong', on);

  /// Chord practice (left hand plays any voicing of the chord symbols) for
  /// songs that have chord symbols. Off by default.
  bool get chordMode => prefs.getBool('chordMode') ?? false;
  set chordMode(bool on) => prefs.setBool('chordMode', on);
}

/// App-bar button that switches between light and dark.
class ThemeToggle extends StatelessWidget {
  const ThemeToggle(this.services, {super.key});
  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return IconButton(
      tooltip: dark ? 'Light mode' : 'Dark mode',
      icon: Icon(dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
      onPressed: () => services.setThemeMode(dark ? ThemeMode.light : ThemeMode.dark),
    );
  }
}
