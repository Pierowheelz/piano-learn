import 'input/keyboard_state.dart';
import 'library/song_library.dart';
import 'midi/midi_connection.dart';
import 'practice/metronome.dart';

/// Long-lived app objects shared by every page.
class AppServices {
  AppServices({required this.keyboard, required this.midi, required this.library, required this.metronome});

  final KeyboardState keyboard;
  final MidiConnection midi;
  final SongLibrary library;
  final Metronome metronome;
}
