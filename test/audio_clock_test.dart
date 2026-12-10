import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/practice/audio_engine.dart';

const _buffer = 512 / 44100; // seconds: how often the engine's clock moves

/// What the engine's clock reads at [now], when it runs [ahead] of the app's.
double _reading(double now, double ahead) => ((now + ahead) / _buffer).floorToDouble() * _buffer;

void main() {
  test('sounds are placed on the engine clock itself, though it is only read in steps', () {
    final clock = AudioClock();
    final leads = <double>[]; // what each reading alone would say
    for (var now = 0.0; now < 1; now += 0.007) {
      clock.read(now, _reading(now, 3.21));
      leads.add(_reading(now, 3.21) - now);
    }
    expect(leads.reduce((a, b) => a < b ? a : b), lessThan(3.21 - 0.9 * _buffer)); // up to a buffer out
    expect(clock.engineTimeAt(1.5), closeTo(1.5 + 3.21, 0.0005));
    expect(clock.engineTimeAt(2.0) - clock.engineTimeAt(1.5), 0.5);
  });

  test('a clock that stood still while the output was off is read afresh once it runs', () {
    final clock = AudioClock();
    for (var now = 0.0; now < 1; now += 0.007) {
      clock.read(now, _reading(now, 3.21));
    }
    // Silence: the output went off with its clock at 34.2. The next sound, at
    // 60, starts it again; it is running by 60.04.
    clock.read(60, 34.2);
    expect(clock.engineTimeAt(60.05), closeTo(34.25, 1e-9)); // 50 ms after it starts
    for (var now = 60.007; now < 60.5; now += 0.007) {
      clock.read(now, now < 60.04 ? 34.2 : 34.2 + _reading(now - 60.04, 0));
    }
    expect(clock.engineTimeAt(61), closeTo(34.2 + 61 - 60.04, 0.0005));
  });
}
