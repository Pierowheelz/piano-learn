import 'dart:math' as math;

/// Works out how long ago a key was really pressed, from the time the
/// keyboard stamped on it.
///
/// Bluetooth hands presses over in bursts (every 7.5 to 15 ms, sometimes
/// more), so they arrive unevenly late. The keyboard's stamps, milliseconds
/// on its own clock (wrapping every 8.192 s), are even. The quickest trip
/// seen lately shows how the two clocks line up; a press that took longer was
/// held up on the way by the difference.
///
/// Nothing is taken off until the stamps have been seen to keep time, so a
/// keyboard that stamps nonsense is timed by arrival, as before.
class PressTimes {
  static const _wrap = 8192; // ms: a stamp is 13 bits
  static const _maxAgo = 50000; // µs: further out than this, the stamps are no guide
  static const _proof = 100; // ms the stamps must be seen to cover, in step with the app's clock, to be trusted
  static const _stretch = 10000000; // µs
  static const _none = 1 << 62;

  int? _stamp; // the last message's stamp, and when it came (µs):
  int _arrived = 0;
  int _stamped = 0; // the keyboard's clock, unwrapped (µs)
  int _least = _none, _lastLeast = _none; // shortest trip in this stretch and the last
  int _stretchAt = 0;
  int _proven = 0; // ms the stamps have kept time over (see [_proof])

  /// Microseconds before [arrivedMicros] (when it reached the app) that the
  /// message stamped [stamp] left the keyboard's keys. Feed it every message.
  int agoMicros(int arrivedMicros, int stamp) {
    if (stamp < 0 || stamp >= _wrap) return 0; // not a Bluetooth MIDI stamp
    final last = _stamp;
    var step = 0; // ms since the last stamp
    var turns = 0; // whole turns of the stamp taken on trust from the time gone by
    if (last != null) {
      // Stamps wrap: take the step that fits the time gone by.
      final gone = (arrivedMicros - _arrived) / 1000;
      step = (stamp - last) % _wrap;
      turns = ((gone - step) / _wrap).round();
      step += turns * _wrap;
      // The MIDI plugin reads a stamp's top bits once per packet, so one
      // further on in the packet comes out 128 ms back when its low bits
      // wrap. A keyboard's clock doesn't run backwards: put it right.
      if (step < 0 && step >= -128) step += 128;
      _stamped += step * 1000;
    }
    _stamp = ((last ?? stamp) + step) % _wrap;
    final trip = arrivedMicros - _stamped;
    // After a long silence the clocks may have drifted apart: start again.
    if (arrivedMicros - _arrived > _stretch) _least = _lastLeast = _none;
    _arrived = arrivedMicros;
    if (arrivedMicros - _stretchAt > _stretch) {
      _lastLeast = _least;
      _least = _none;
      _stretchAt = arrivedMicros;
    }
    final least = math.min(_least, _lastLeast);
    if (least == _none) {
      // Nothing to go by yet.
    } else if ((trip - least).abs() > _maxAgo) {
      // Far from the quickest: these aren't stamps to go by (or a clock
      // jumped). Start again from this one.
      _least = _lastLeast = _none;
      _proven = 0;
    } else if (turns == 0) {
      _proven += step; // the stamp itself moved on this far, as the app's clock did
    }
    _least = math.min(_least, trip);
    return _proven >= _proof ? trip - math.min(_least, _lastLeast) : 0;
  }
}
