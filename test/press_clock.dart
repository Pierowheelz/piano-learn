import 'package:piano_learn/input/keyboard_state.dart';

/// A session clock for tests in which every key press lands 50 ms after the
/// last one. Without it presses arrive in the same instant, and wait mode takes
/// the second for a finger catching two keys. Pass it as `clockMicros` in the
/// constructor call, so it hears each press before the session does.
int Function() pressClock(KeyboardState kb) {
  var us = 0;
  kb.presses.listen((_) => us += 50000);
  return () => us;
}
