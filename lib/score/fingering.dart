import 'dart:math' as math;

import 'score.dart';

/// Suggested finger (1 = thumb … 5 = little finger) for every note that is
/// struck, keyed by note id. Tie continuations get no entry.
///
/// Upper staff = right hand, lower staff = left hand. Each hand is fingered by
/// a shortest-path (Viterbi) search over a Parncutt-style cost model: how far
/// each pair of fingers can comfortably stretch, thumb crossings, weak fingers
/// and thumb/little finger on black keys. The left hand uses the same tables
/// on mirrored pitches. Keys still held from earlier keep their finger.
/// Fingering marks in the file win and also steer the search around them.
Map<int, int> suggestFingering(Score score) {
  // When each struck note's key is let go, following ties.
  final release = <int, int>{};
  for (final n in score.notes) {
    final root = n.tieRoot;
    release[root.id] = math.max(release[root.id] ?? 0, n.end);
  }
  final out = <int, int>{};
  for (var staff = 0; staff < score.staffCount; staff++) {
    final notes = score.notes.where((n) => n.staff == staff && n.tiedFrom == null).toList()..sort((a, b) => a.onset - b.onset);
    _fingerHand(notes, release, leftHand: staff == 1, out: out);
  }
  for (final n in score.notes) {
    final f = n.fingering;
    if (n.tiedFrom == null && f != null && f >= 1 && f <= 5) out[n.id] = f;
  }
  return out;
}

class _Event {
  _Event(this.onset);
  final int onset;
  int end = 0;
  final pitches = <int>[]; // hand space, ascending; one per distinct key
  final black = <bool>[];
  final fixed = <int?>[]; // finger from the file, if any
  final held = <bool>[]; // still down from an earlier event, not struck now
  final ids = <List<int>>[]; // notes struck on this key now
  List<List<int>> candidates = const [];
  bool conflict = false; // the file's marks can't all be kept in pitch order
}

void _fingerHand(List<ScoreNote> notes, Map<int, int> release, {required bool leftHand, required Map<int, int> out}) {
  final active = <ScoreNote>[]; // struck earlier and not yet let go
  var next = 0;
  var run = <_Event>[];
  while (next < notes.length) {
    final t = notes[next].onset;
    active.removeWhere((n) => release[n.id]! <= t);
    // Merge the same key struck in several voices.
    final keys = <int, List<ScoreNote>>{};
    for (; next < notes.length && notes[next].onset == t; next++) {
      (keys[notes[next].midi] ??= []).add(notes[next]);
    }
    // A held key only binds the hand while it's within an octave of every key
    // struck now; further off it's pedalled or let go, for good.
    active.removeWhere((n) => keys.keys.any((m) => (m - n.midi).abs() > 12));
    final held = {for (final n in active) if (!keys.containsKey(n.midi)) n.midi: n};
    for (final group in keys.values) {
      active.addAll(group);
    }
    if (keys.length + held.length > 5) {
      // More keys than fingers (e.g. a cluster split across staves wrongly):
      // leave unfingered and start a fresh run after it.
      _solve(run, out);
      run = [];
      continue;
    }
    final e = _Event(t);
    // In hand space the little finger's side is always the low end, so the
    // left hand is mirrored.
    final midis = [...keys.keys, ...held.keys]..sort((a, b) => leftHand ? b - a : a - b);
    for (final m in midis) {
      final struck = keys[m];
      final group = struck ?? [held[m]!];
      e.pitches.add(leftHand ? -m : m);
      e.black.add(const [1, 3, 6, 8, 10].contains(m % 12));
      final f = group.map((n) => n.fingering).firstWhere((f) => f != null && f >= 1 && f <= 5, orElse: () => null);
      e.fixed.add(f);
      e.held.add(struck == null);
      e.ids.add([for (final n in struck ?? const <ScoreNote>[]) n.id]);
      e.end = math.max(e.end, group.map((n) => release[n.id]!).reduce(math.max));
    }
    e.candidates = _candidates(e);
    run.add(e);
  }
  _solve(run, out);
}

/// Finger sets that fit the event: one finger per key, rising with pitch.
List<List<int>> _candidates(_Event e) {
  final all = <List<int>>[];
  void build(List<int> acc, int from) {
    if (acc.length == e.pitches.length) {
      all.add(List.of(acc));
      return;
    }
    for (var f = from; f <= 5; f++) {
      build([...acc, f], f + 1);
    }
  }

  build([], 1);
  final ok = all.where((c) => [for (var i = 0; i < c.length; i++) e.fixed[i] == null || e.fixed[i] == c[i]].every((b) => b)).toList();
  e.conflict = ok.isEmpty; // e.g. a key marked for the other hand
  return ok.isEmpty ? all : ok;
}

void _solve(List<_Event> events, Map<int, int> out) {
  if (events.isEmpty) return;
  var cost = [for (final c in events.first.candidates) _unary(events.first, c)];
  final back = <List<int>>[];
  for (var i = 1; i < events.length; i++) {
    final a = events[i - 1], b = events[i];
    // The hand can lift and move during a rest, so any move then is cheap;
    // staying in place is still slightly preferred.
    final rest = b.onset > a.end;
    final next = <double>[];
    final from = <int>[];
    for (final cb in b.candidates) {
      var best = double.infinity;
      var arg = 0;
      for (var j = 0; j < a.candidates.length; j++) {
        var t = _transition(a, a.candidates[j], b, cb);
        if (rest) t = math.min(t * 0.5, 1);
        final total = cost[j] + t;
        if (total < best) {
          best = total;
          arg = j;
        }
      }
      next.add(best + _unary(b, cb));
      from.add(arg);
    }
    cost = next;
    back.add(from);
  }
  var k = 0;
  for (var j = 1; j < cost.length; j++) {
    if (cost[j] < cost[k]) k = j;
  }
  for (var i = events.length - 1; i >= 0; i--) {
    final e = events[i], c = e.candidates[k];
    for (var p = 0; p < c.length; p++) {
      if (e.conflict && e.fixed[p] == null) continue; // guesses beside clashing marks would mislead
      for (final id in e.ids[p]) {
        out[id] = c[p];
      }
    }
    if (i > 0) k = back[i - 1][k];
  }
}

// --- Cost model -------------------------------------------------------------

/// Right-hand spans in semitones from the lower-numbered finger's key to the
/// higher one's (Parncutt et al. 1997): MinPrac, MinComf, MinRel, MaxRel,
/// MaxComf, MaxPrac.
const _spans = <(int, int), List<int>>{
  (1, 2): [-5, -3, 1, 5, 8, 10],
  (1, 3): [-4, -2, 3, 7, 10, 12],
  (1, 4): [-3, -1, 5, 9, 12, 14],
  (1, 5): [-1, 1, 7, 10, 13, 15],
  (2, 3): [1, 1, 1, 2, 3, 5],
  (2, 4): [1, 1, 3, 4, 5, 7],
  (2, 5): [2, 2, 5, 6, 8, 10],
  (3, 4): [1, 1, 1, 2, 2, 4],
  (3, 5): [1, 1, 3, 4, 5, 7],
  (4, 5): [1, 1, 1, 2, 3, 5],
};

/// Wider than the hand can reach with any fingers: treat it as a jump.
const _leap = 15;

/// Cost of two fingers on two keys, whether sounded together or in turn.
double _span(int fa, int pa, int fb, int pb) {
  final (lo, hi, d) = fa < fb ? (fa, fb, pb - pa) : (fb, fa, pa - pb);
  final s = _spans[(lo, hi)]!;
  var c = 0.0;
  if (d < s[1]) c += 2 * (s[1] - d); // stretch
  if (d > s[4]) c += 2 * (d - s[4]);
  if (d < s[0]) c += 10 * (s[0] - d); // beyond what the hand can do
  if (d > s[5]) c += 10 * (d - s[5]);
  final w = lo == 1 ? 1 : 2; // spans without the thumb are less flexible
  if (d < s[2]) c += w * (s[2] - d);
  if (d > s[3]) c += w * (d - s[3]);
  return c;
}

/// Cost of one finger choice for one event on its own.
double _unary(_Event e, List<int> c) {
  var cost = 0.0;
  for (var i = 0; i < c.length; i++) {
    if (c[i] >= 4) cost += 0.5; // weak fingers
    if (c[i] == 4 && c.length > 1) cost += 0.5; // chords sit better on 1-3-5
    if (c[i] == 1 && e.black[i]) cost += 1; // thumb on a black key
  }
  for (var i = 0; i < c.length; i++) {
    for (var j = i + 1; j < c.length; j++) {
      cost += _span(c[i], e.pitches[i], c[j], e.pitches[j]);
    }
  }
  return cost;
}

/// Cost of moving from finger set [ca] on [a] to [cb] on [b]: the average over
/// every finger pair, so a single note to a single note is one pair. A held
/// key can't change finger.
double _transition(_Event a, List<int> ca, _Event b, List<int> cb) {
  var sum = 0.0, swap = 0.0;
  for (var i = 0; i < ca.length; i++) {
    for (var j = 0; j < cb.length; j++) {
      sum += _step(ca[i], a.pitches[i], a.black[i], cb[j], b.pitches[j], b.black[j]);
      if (b.held[j] && a.pitches[i] == b.pitches[j] && ca[i] != cb[j]) swap += 1e6; // only if nothing else fits
    }
  }
  return sum / (ca.length * cb.length) + swap;
}

double _step(int fa, int pa, bool ba, int fb, int pb, bool bb) {
  final d = pb - pa;
  if (d.abs() > _leap) return 4; // the hand moves anyway; any fingers will do
  if (fa == fb) return d == 0 ? 0 : 6 + d.abs().toDouble(); // same finger to another key
  if (d == 0) return 2; // finger change on a repeated key
  // Thumb passing under, or a finger crossing over the thumb.
  if ((fa == 1 && d < 0) || (fb == 1 && d > 0)) {
    final (thumbBlack, otherBlack) = fa == 1 ? (ba, bb) : (bb, ba);
    return _crossing(fa == 1 ? fb : fa, d.abs(), thumbBlack, otherBlack);
  }
  var c = _span(fa, pa, fb, pb);
  if (fa == 3 && fb == 4) c += 0.5; // 3 then 4 is the weakest pair
  if ((fa == 3 && fb == 4 && !ba && bb) || (fa == 4 && fb == 3 && ba && !bb)) c += 0.5; // 3 on white, 4 on black
  if (fb == 1 && bb && !ba) c += 2; // thumb onto black from white
  if (fa == 1 && ba && !bb) c += 2;
  if (fb == 5 && bb && !ba) c += 2; // little finger onto black from white
  if (fa == 5 && ba && !bb) c += 2;
  return c;
}

/// A crossing between the thumb and finger [f] over [dist] semitones. Priced
/// directly rather than through the span table (which makes a 4-over-1 on a
/// black key, as in F major, far too dear), and a hand position change, so it
/// costs more than Parncutt's 1 point: this model only looks one note back.
double _crossing(int f, int dist, bool thumbBlack, bool otherBlack) {
  if (f == 5) return 50.0 + dist;
  const comfortable = {2: 3, 3: 4, 4: 3}, practical = {2: 5, 3: 5, 4: 4};
  var c = f == 2 ? 4.0 : 3.0;
  if (f == 4 && !otherBlack) c += 1; // 4 over the thumb is natural from a black key (F major), not a white one
  c += dist - 1; // a semitone crossing is easiest
  if (dist > comfortable[f]!) c += 2 * (dist - comfortable[f]!);
  if (dist > practical[f]!) c += 10 * (dist - practical[f]!);
  if (thumbBlack && !otherBlack) c += 3;
  return c;
}
