import 'dart:math' as math;

/// Per-bar "trouble": a running tally of missed and wrong notes for each bar
/// of a song, where every later pass over a bar fades what was there before.

/// How much of a bar's old trouble survives each new pass over it. A bar
/// played cleanly drops to 60%, 36%, 22%... so fixed bars cool down.
const troubleDecay = 0.6;

/// Below this a bar counts as fine (one slip, three clean passes ago).
const troubleFloor = 0.25;

/// Folds one run into a song's trouble. [errors] is the missed plus wrong
/// notes per bar; only bars the run actually [played] change. A tally for a
/// different number of bars (the song file changed) starts again.
List<double> addRunTrouble(
  List<double>? trouble, {
  required List<int> errors,
  required List<bool> played,
  double decay = troubleDecay,
}) {
  final bars = errors.length;
  final old = trouble != null && trouble.length == bars ? trouble : List.filled(bars, 0.0);
  return [
    for (var i = 0; i < bars; i++) played[i] ? old[i] * decay + errors[i] : old[i],
  ];
}

/// Shading strength 0..1 per bar. Relative to the song's worst bar, but a
/// lone slip in an otherwise clean song stays faint rather than full strength.
List<double> troubleLevels(List<double> trouble) {
  final worst = trouble.fold(3.0, math.max);
  return [for (final t in trouble) t < troubleFloor ? 0.0 : (t / worst).clamp(0.0, 1.0)];
}

/// The section most worth looping: the worst bar, widened to neighbours that
/// are at least [share] as bad, up to [maxBars] bars. Null when no bar is in
/// trouble. The worse neighbour is taken first; equal ones keep the worst bar
/// in the middle.
({int start, int end})? weakestBars(List<double> trouble, {int maxBars = 4, double share = 0.4}) {
  var peak = -1;
  for (var i = 0; i < trouble.length; i++) {
    if (trouble[i] >= troubleFloor && (peak < 0 || trouble[i] > trouble[peak])) peak = i;
  }
  if (peak < 0) return null;
  final enough = math.max(trouble[peak] * share, troubleFloor);
  var start = peak, end = peak;
  while (end - start + 1 < maxBars) {
    final before = start > 0 ? trouble[start - 1] : -1.0;
    final after = end < trouble.length - 1 ? trouble[end + 1] : -1.0;
    if (math.max(before, after) < enough) break;
    if (before > after || (before == after && peak - start <= end - peak)) {
      start--;
    } else {
      end++;
    }
  }
  return (start: start, end: end);
}
