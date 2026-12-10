/// Timing feedback maths: early / on time / late, and a run summary.
///
/// What "on time" means: within ±10% of a beat at the speed you're playing,
/// but never tighter than ±50 ms (Bluetooth MIDI jitters by a couple of
/// connection intervals, 7.5–30 ms, and a press within ~50 ms of the beat
/// sounds together to most ears) and never looser than ±120 ms. So it scales
/// with tempo and with the speed setting: at 100 bpm it is ±60 ms, at 60 bpm
/// or at 50% speed of 100 bpm it is ±100–120 ms, at 120 bpm and up ±50 ms.
library;

import 'performance.dart';

enum TimingVerdict { early, onTime, late }

/// Half-width of "on time", in seconds, for a beat lasting [beatSeconds].
double onTimeWindow(double beatSeconds) => (beatSeconds * 0.10).clamp(0.05, 0.12);

/// [offset] in seconds (after latency correction): negative is early.
TimingVerdict judgeTiming(double offset, double window) =>
    offset < -window ? TimingVerdict.early : (offset > window ? TimingVerdict.late : TimingVerdict.onTime);

/// Median of [xs] (which it sorts). Null when empty.
double? median(List<double> xs) {
  if (xs.isEmpty) return null;
  xs.sort();
  final m = xs.length ~/ 2;
  return xs.length.isOdd ? xs[m] : (xs[m - 1] + xs[m]) / 2;
}

/// Early / on time / late counts for a run, and its typical offset.
class TimingSummary {
  const TimingSummary({required this.early, required this.onTime, required this.late, required this.typicalMs});

  final int early, onTime, late;

  /// Median offset in ms after latency correction, rounded to 5 ms (the
  /// transport isn't more precise than that). Negative = early.
  final int typicalMs;

  int get total => early + onTime + late;

  /// e.g. "typically 20 ms late", "typically on the beat".
  String get typicalText => typicalMs.abs() < 10
      ? 'typically on the beat'
      : 'typically ${typicalMs.abs()} ms ${typicalMs < 0 ? 'early' : 'late'}';

  /// e.g. "3 early · 40 on time · 5 late".
  String get countsText => '$early early · $onTime on time · $late late';

  List<int> toJson() => [early, onTime, late, typicalMs];

  static TimingSummary? fromJson(Object? j) {
    if (j is! List || j.length < 4) return null;
    final n = j.cast<num>();
    return TimingSummary(early: n[0].toInt(), onTime: n[1].toInt(), late: n[2].toInt(), typicalMs: n[3].toInt());
  }
}

/// Summary of the timed hits in [hits], with [latency] seconds subtracted
/// from every offset (see [NoteHit.offsetAfter] for the exception). Null when
/// none of them has timing (e.g. Wait mode).
TimingSummary? summarizeTiming(Iterable<NoteHit> hits, {double latency = 0}) {
  var early = 0, onTime = 0, late = 0;
  final offsets = <double>[];
  for (final h in hits) {
    final o = h.offsetAfter(latency);
    if (o == null) continue;
    offsets.add(o);
    switch (judgeTiming(o, h.window)) {
      case TimingVerdict.early:
        early++;
      case TimingVerdict.onTime:
        onTime++;
      case TimingVerdict.late:
        late++;
    }
  }
  final m = median(offsets);
  if (m == null) return null;
  return TimingSummary(early: early, onTime: onTime, late: late, typicalMs: (m * 1000 / 5).round() * 5);
}

/// Latency from a tap-along calibration: the median of the tap offsets
/// (seconds after each click), ignoring taps more than 250 ms from a click.
/// Null with fewer than 4 usable taps.
double? latencyFromTaps(List<double> offsets) {
  final usable = offsets.where((o) => o.abs() <= 0.25).toList();
  return usable.length < 4 ? null : median(usable);
}
