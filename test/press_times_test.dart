import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/midi/press_times.dart';

void main() {
  test('presses held up on the way are traced back to when the keys went down', () {
    final times = PressTimes();
    final rnd = Random(1);
    // The keyboard's clock reads 5.0 s when the app's reads 0. A press takes
    // 4 ms to arrive at the least, and up to 15 ms more.
    var worst = 0, last = 0;
    for (var pressed = 0; pressed < 60000000; pressed += 100000 + rnd.nextInt(900000)) {
      final heldUp = rnd.nextInt(15000);
      last = times.agoMicros(pressed + 4000 + heldUp, (5000 + pressed ~/ 1000) % 8192);
      if (pressed > 5000000) worst = max(worst, (last - heldUp).abs());
    }
    expect(worst, lessThan(1500)); // the stamps are whole milliseconds
  });

  test('a pause longer than the 13-bit stamp runs is not a hold-up', () {
    final times = PressTimes();
    int ago(int pressed, int heldUp) => times.agoMicros(pressed + 4000 + heldUp, pressed ~/ 1000 % 8192);
    for (var i = 0; i < 12; i++) {
      ago(i * 250000, i.isEven ? 0 : 6000);
    }
    expect(ago(12500000, 9000), 9000); // 9.5 s on: the stamp has wrapped once and more
    expect(ago(120000000, 9000), 0); // minutes on, the clocks may have drifted: nothing to go by yet
  });

  test('stamps further on in a packet, read 128 ms back by the plugin, are put right', () {
    final times = PressTimes();
    for (var i = 0; i < 12; i++) {
      times.agoMicros(i * 250000 + 4000, i * 250 % 8192); // ends at 2750 ms
    }
    // Two notes of a chord, pressed at 2815 and 2819 ms, in one packet that
    // took 10 ms more than it might have. 2815 = 21 * 128 + 127 and 2819 =
    // 22 * 128 + 3, but the second comes through with the first one's 21.
    expect(times.agoMicros(2829000, 2815), 10000);
    expect(times.agoMicros(2829000, 21 * 128 + 3), 6000);
    expect(times.agoMicros(3011000, 3000), 7000); // and the next packet is unharmed
  });

  test('a stream of messages close together (a MIDI clock) shows the stamps keep time too', () {
    final times = PressTimes();
    for (var pressed = 0; pressed < 1000000; pressed += 20000) {
      times.agoMicros(pressed + 4000, pressed ~/ 1000);
    }
    expect(times.agoMicros(1000000 + 4000 + 9000, 1000), 9000);
  });

  test('stamps that say nothing are left out of it', () {
    for (final stamp in [(int arrived) => 0, (int arrived) => arrived * 1000 + 123456789]) {
      // Chords 0.37 s apart, and a whole turn of the stamp (8.192 s) apart.
      for (final apart in [370000, 8192000]) {
        final times = PressTimes();
        for (var arrived = 0; arrived < 60000000; arrived += apart) {
          // Three notes, 30 and 49 ms apart in arriving.
          for (final after in [0, 30000, 49000]) {
            expect(times.agoMicros(arrived + after, stamp(arrived + after)), 0);
          }
        }
      }
    }
  });
}
