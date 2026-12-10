import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/midi/midi_connection.dart';
import 'package:piano_learn/midi/midi_out.dart';
import 'package:piano_learn/practice/note_output.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('with no keyboard connected the app sounds fall back to the synth, even with the setting on', () async {
    SharedPreferences.setMockInitialValues({'playOnPiano': true});
    final midi = MidiConnection(KeyboardState(), await SharedPreferences.getInstance());
    expect(midi.playOnPiano, isTrue);
    final synth = _Recorder();
    final out = MidiOut(midi, fallback: synth);

    await out.prepare([60]);
    expect(synth.prepared, [60]);
    final voice = out.noteOn(60, velocity: 0.75);
    out.noteOff(voice!);
    out.allOff();
    expect(synth.events, ['on 60 0.75', 'off 60', 'allOff']);
  });
}

class _Recorder implements NoteOutput {
  final List<String> events = [];
  final List<int> prepared = [];

  @override
  Future<void> prepare(Iterable<int> midis) async => prepared.addAll(midis);

  @override
  Object? noteOn(int midi, {double velocity = 1, double delay = 0}) {
    events.add('on $midi $velocity');
    return midi;
  }

  @override
  void noteOff(Object voice) => events.add('off $voice');

  @override
  void allOff() => events.add('allOff');
}
