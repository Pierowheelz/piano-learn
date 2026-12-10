import 'dart:async';

import '../practice/note_output.dart';
import 'midi_connection.dart';

/// Where the app's own notes go (Listen mode, play along): the connected piano
/// over MIDI when "Play app sounds on the piano" is on, otherwise [fallback]
/// (the tablet's synth). The session just sees a [NoteOutput].
class MidiOut implements NoteOutput {
  MidiOut(this.midi, {required this.fallback});

  final MidiConnection midi;
  final NoteOutput fallback;
  final Map<int, int> _held = {}; // note -> voices holding it on the piano
  bool _sentSinceAllOff = false;

  /// MIDI velocity for velocity 1.0 (the melody); the other staff gets 75% of it.
  static const fullVelocity = 80;

  bool get _usePiano => midi.playOnPiano && midi.state == LinkState.connected;

  @override
  Future<void> prepare(Iterable<int> midis) {
    // Always warm up the synth: it's the fallback if the piano drops out.
    final synthReady = fallback.prepare(midis);
    return _usePiano ? Future.value() : synthReady;
  }

  @override
  Object? noteOn(int note, {double velocity = 1, double delay = 0}) {
    if (!_usePiano) return fallback.noteOn(note, velocity: velocity, delay: delay);
    final voice = _PianoVoice(note);
    void send() {
      midi.sendNote(note, (velocity * fullVelocity).round().clamp(1, 127));
      _held.update(note, (n) => n + 1, ifAbsent: () => 1);
      _sentSinceAllOff = true;
    }

    if (delay > 0) {
      voice.pending = Timer(Duration(microseconds: (delay * 1e6).round()), send);
    } else {
      send();
    }
    return voice;
  }

  /// Each voice remembers where it went, so flipping the setting (or losing
  /// the connection) mid-song never strands a note.
  @override
  void noteOff(Object voice) {
    if (voice is! _PianoVoice) return fallback.noteOff(voice);
    if (voice.pending?.isActive ?? false) return voice.pending!.cancel(); // let go before it was sent
    final left = (_held[voice.note] ?? 1) - 1;
    if (left > 0) {
      _held[voice.note] = left; // two voices share this key; wait for the last
      return;
    }
    _held.remove(voice.note);
    midi.sendNote(voice.note, 0);
  }

  @override
  void allOff() {
    fallback.allOff();
    if (!_sentSinceAllOff) return;
    for (final note in _held.keys) {
      midi.sendNote(note, 0);
    }
    _held.clear();
    midi.sendAllNotesOff(); // CC123, in case a note-off went missing
    _sentSinceAllOff = false;
  }
}

class _PianoVoice {
  _PianoVoice(this.note);
  final int note;
  Timer? pending; // a delayed note-on still to be sent
}
