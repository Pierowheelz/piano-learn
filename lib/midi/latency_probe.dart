import 'dart:async';

import '../practice/timing.dart' show median;

/// Measures the MIDI round trip: plays a very quiet note on the piano and
/// times how long the piano takes to send it back. Works only with a piano
/// that echoes the notes it receives (MIDI thru); otherwise nothing comes
/// back and the result is null.
///
/// Half the round trip is roughly the one-way delay of a key press reaching
/// the app (Bluetooth is about symmetric). It leaves out the speakers and
/// your own reaction, which the tap-along calibration includes.
///
/// [send] plays (velocity > 0) or releases (0) a note; [returns] are notes
/// arriving from the piano. Returns the median round trip in seconds, or
/// null with fewer than 3 replies out of [count].
Future<double?> measureMidiRoundTrip({
  required void Function(int note, int velocity) send,
  required Iterable<Stream<int>> returns,
  int note = 108, // top C: out of the way, and quiet at velocity 1
  int count = 8,
  Duration timeout = const Duration(milliseconds: 400),
  Duration gap = const Duration(milliseconds: 120),
  bool Function()? cancelled, // e.g. the dialog was closed: stop sending
}) async {
  final clock = Stopwatch()..start();
  final trips = <double>[];
  Completer<void>? waiting;
  final subs = [
    for (final s in returns)
      s.listen((n) {
        if (n == note && waiting != null && !waiting.isCompleted) waiting.complete();
      }),
  ];
  try {
    for (var i = 0; i < count && !(cancelled?.call() ?? false); i++) {
      final reply = waiting = Completer<void>();
      final sentAt = clock.elapsedMicroseconds;
      send(note, 1);
      final ok = await reply.future.then((_) => true).timeout(timeout, onTimeout: () => false);
      if (ok) trips.add((clock.elapsedMicroseconds - sentAt) / 1e6);
      send(note, 0);
      await Future<void>.delayed(gap);
    }
  } finally {
    for (final s in subs) {
      await s.cancel();
    }
  }
  return trips.length < 3 ? null : median(trips);
}
