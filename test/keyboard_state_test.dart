import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/notation/pitch.dart';

void main() {
  test('chord of ten keys is held, released keys drop out', () {
    final kb = KeyboardState();
    for (var n = 60; n < 70; n++) {
      kb.noteOn(n, 80);
    }
    expect(kb.sounding.length, 10);
    kb.noteOff(60);
    kb.noteOn(61, 0); // velocity 0 = note off
    expect(kb.sounding, [62, 63, 64, 65, 66, 67, 68, 69]);
  });

  test('sustain pedal keeps released notes until the pedal lifts', () {
    final kb = KeyboardState()
      ..noteOn(60, 80)
      ..pedal(true)
      ..noteOff(60)
      ..noteOn(64, 80);
    expect(kb.held.keys, [64]);
    expect(kb.sustained, {60});
    kb.noteOn(60, 80); // re-struck under the pedal: held again
    expect(kb.sustained, isEmpty);
    kb
      ..noteOff(60)
      ..pedal(false);
    expect(kb.sounding, [64]);
  });

  test('pitch helpers', () {
    expect(noteName(60), 'C4');
    expect(noteName(21), 'A0');
    expect(diatonicStep(64), 37); // E4: treble bottom line
    expect(diatonicStep(61), diatonicStep(60)); // C#4 shares C4's step
    expect(keyCount(21, 108), 88);
  });
}
