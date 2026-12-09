/// Dynamics feedback: how loudly you played against what's written.
///
/// Velocity curves differ between pianos and players, so nothing here uses a
/// fixed velocity for "p" or "f". Everything is relative to your own playing:
///
/// * A change of written level (p → f) is followed when the notes after the
///   mark are louder (or softer) than the notes just before it.
/// * A hairpin is followed when its last notes are louder (crescendo) or
///   softer (diminuendo) than its first ones.
/// * An accent (sf, sfz, fz) is followed when it's louder than the notes
///   just before it.
///
/// "Louder" means by at least [DynamicsReport.step]: 6% of your own median
/// velocity this run, and at least 3 (MIDI velocity is 1–127).
///
/// For every song, marked or not, it also reports **balance** (right hand vs
/// left hand, when you play both: the tune usually wants to sing over the
/// accompaniment) and **evenness** (how much each note's loudness jumps about
/// against its neighbours).
library;

import 'dart:math' as math;

import '../score/score.dart';
import 'performance.dart';
import 'timing.dart' show median;

enum DynamicsVerdict { pending, followed, notFollowed }

/// One thing that can be judged: a change of level, an accent, or a hairpin.
class _Cue {
  _Cue({this.mark, this.hairpin, required this.louder, required this.before, required this.after});
  final DynamicMark? mark;
  final Hairpin? hairpin;
  final bool louder; // the expected direction
  final List<ScoreNote> before; // candidates, in time order
  final List<ScoreNote> after; // candidates, in time order (a hairpin's notes: all of them)
}

/// Works out once per score which notes each mark and hairpin is judged on.
class DynamicsJudge {
  DynamicsJudge._(this.score) {
    _build();
  }

  static final _cache = Expando<DynamicsJudge>();

  /// The judge for [score], built once and reused.
  factory DynamicsJudge.of(Score score) => _cache[score] ??= DynamicsJudge._(score);

  final Score score;
  final List<_Cue> _cues = [];

  late final Map<int, ScoreNote> _byId = {for (final n in score.notes) n.id: n};

  /// Notes compared on each side of a level change.
  static const window = 6;

  /// Whether the score has anything written to follow.
  bool get hasMarks => _cues.isNotEmpty;

  /// The staves a mark on [staff] applies to: its own, plus the other one if
  /// that has no marks of its own (piano marks between the staves usually
  /// mean both hands).
  late final List<Set<int>> _governed = () {
    final own = List.generate(2, (s) => score.dynamics.any((d) => d.staff == s) || score.hairpins.any((h) => h.staff == s));
    return [
      for (var s = 0; s < 2; s++) {s, if (score.staffCount == 2 && !own[1 - s]) 1 - s},
    ];
  }();

  void _build() {
    final playable = score.notes.where((n) => n.playable).toList();
    List<ScoreNote> on(Set<int> staves, int from, int to) =>
        [for (final n in playable) if (n.onset >= from && n.onset < to && staves.contains(n.staff)) n];

    final beat = ticksPerQuarter;
    final levels = <int, int>{}; // staff -> current written level
    final levelMarks = score.dynamics.where((d) => d.level != null).toList();
    for (var i = 0; i < score.dynamics.length; i++) {
      final d = score.dynamics[i];
      final staves = _governed[d.staff];
      if (d.accent) {
        final at = on(staves, d.tick, d.tick + beat ~/ 4);
        if (at.isEmpty) continue;
        final onset = at.first.onset;
        _cues.add(_Cue(
          mark: d,
          louder: true,
          before: on(staves, 0, onset),
          after: [for (final n in at) if (n.onset == onset) n],
        ));
        continue;
      }
      final level = d.level;
      if (level == null) continue;
      final prev = staves.map((s) => levels[s]).nonNulls.firstOrNull;
      for (final s in staves) {
        levels[s] = level;
      }
      if (prev == null || prev == level) continue; // the opening level, or no change
      // Before: since the previous level mark, but not a hairpin leading into
      // this one (that's judged on its own and would blur the step).
      final prevTick = levelMarks.lastWhere((m) => m.tick < d.tick && staves.contains(m.staff), orElse: () => d).tick;
      var beforeEnd = d.tick;
      for (final h in score.hairpins) {
        if (staves.contains(h.staff) && h.start < d.tick && h.end >= d.tick - beat && h.start >= prevTick) {
          beforeEnd = math.min(beforeEnd, h.start);
        }
      }
      final next = levelMarks.where((m) => m.tick > d.tick && staves.contains(m.staff)).firstOrNull?.tick ?? score.length;
      _cues.add(_Cue(
        mark: d,
        louder: level > prev,
        before: on(staves, prevTick == d.tick ? 0 : prevTick, beforeEnd),
        after: on(staves, d.tick, next),
      ));
    }
    for (final h in score.hairpins) {
      // Its notes, plus the one it leads to (the arrival is part of the swell).
      final staves = _governed[h.staff];
      final inside = on(staves, h.start, h.end);
      final arrival = on(staves, h.end, score.length);
      _cues.add(_Cue(
        hairpin: h,
        louder: h.crescendo,
        before: const [],
        after: [...inside, ...arrival.where((n) => n.onset == arrival.firstOrNull?.onset)],
      ));
    }
  }

  /// Judges what has been played so far. [counts] says which notes are being
  /// practised (one hand or both).
  DynamicsReport judge(PerformanceLog log, bool Function(ScoreNote) counts) {
    final all = [for (final h in log.values) if (counts(_byId[h.id]!)) h.velocity.toDouble()];
    final typical = median([...all]) ?? 64;
    final step = math.max(3.0, typical * 0.06);

    List<double> vel(Iterable<ScoreNote> notes) =>
        [for (final n in notes) if (counts(n)) ?log[n.id]?.velocity.toDouble()];

    final marks = <DynamicMark, DynamicsVerdict>{};
    final hairpins = <Hairpin, DynamicsVerdict>{};
    for (final c in _cues) {
      var verdict = DynamicsVerdict.pending;
      double? diff;
      if (c.hairpin != null) {
        // One value per onset (its loudest note): a chord's own notes aren't a swell.
        final byOnset = <int, double>{};
        for (final n in c.after) {
          final h = counts(n) ? log[n.id] : null;
          if (h != null) byOnset[n.onset] = math.max(byOnset[n.onset] ?? 0, h.velocity.toDouble());
        }
        final v = (byOnset.entries.toList()..sort((a, b) => a.key - b.key)).map((e) => e.value).toList();
        if (v.length >= 2) {
          final k = math.max(1, v.length ~/ 3);
          diff = median(v.sublist(v.length - k))! - median(v.sublist(0, k))!;
        }
      } else if (c.mark!.accent) {
        final at = vel(c.after);
        final before = vel(c.before);
        if (at.isNotEmpty && before.length >= 2) {
          diff = at.reduce(math.max) - median(before.sublist(math.max(0, before.length - 4)))!;
        }
      } else {
        final before = vel(c.before), after = vel(c.after);
        final enough = math.min(3, c.after.where(counts).length);
        if (before.length >= 2 && after.length >= math.max(1, enough)) {
          diff = median(after.take(window).toList())! - median(before.sublist(math.max(0, before.length - window)))!;
        }
      }
      if (diff != null) {
        final signed = c.louder ? diff : -diff;
        verdict = signed >= step ? DynamicsVerdict.followed : DynamicsVerdict.notFollowed;
      }
      if (c.hairpin != null) {
        hairpins[c.hairpin!] = verdict;
      } else {
        marks[c.mark!] = verdict;
      }
    }

    // Balance: right hand (usually the tune) against left hand.
    double? balance;
    final rh = vel(score.notes.where((n) => n.staff == 0 && log[n.id] != null));
    final lh = vel(score.notes.where((n) => n.staff == 1 && log[n.id] != null));
    if (score.staffCount == 2 && rh.length >= 8 && lh.length >= 8) balance = median(rh)! - median(lh)!;

    // Evenness: how far each onset's loudest note strays from the median of
    // its neighbours (so a gradual swell doesn't count), per hand.
    final devs = <double>[];
    final accents = {for (final c in _cues) if (c.mark?.accent ?? false) for (final n in c.after) n.id};
    for (var s = 0; s < score.staffCount; s++) {
      final byOnset = <int, double>{};
      for (final h in log.values) {
        if (h.staff != s || accents.contains(h.id) || !counts(_byId[h.id]!)) continue;
        byOnset[h.onset] = math.max(byOnset[h.onset] ?? 0, h.velocity.toDouble());
      }
      final seq = (byOnset.entries.toList()..sort((a, b) => a.key - b.key)).map((e) => e.value).toList();
      if (seq.length < 8) continue;
      for (var i = 0; i < seq.length; i++) {
        final local = median(seq.sublist(math.max(0, i - 2), math.min(seq.length, i + 3)))!;
        devs.add((seq[i] - local).abs());
      }
    }
    final unevenness = devs.isEmpty ? null : devs.reduce((a, b) => a + b) / devs.length / typical;

    return DynamicsReport(marks: marks, hairpins: hairpins, balance: balance, unevenness: unevenness, step: step);
  }
}

class DynamicsReport {
  const DynamicsReport({
    required this.marks,
    required this.hairpins,
    required this.balance,
    required this.unevenness,
    required this.step,
  });

  final Map<DynamicMark, DynamicsVerdict> marks; // changes of level and accents (not the opening level)
  final Map<Hairpin, DynamicsVerdict> hairpins;

  /// Median right-hand velocity minus left-hand; null unless both hands played enough.
  final double? balance;

  /// Mean jump of a note's loudness from its neighbours, as a fraction of
  /// your median velocity. Null with too few notes.
  final double? unevenness;

  /// The smallest difference that counts as louder or softer.
  final double step;

  Iterable<DynamicsVerdict> get _all => [...marks.values, ...hairpins.values];
  int get followed => _all.where((v) => v == DynamicsVerdict.followed).length;
  int get judged => _all.where((v) => v != DynamicsVerdict.pending).length;

  /// Below this, notes are "even".
  static const evenLimit = 0.10;

  /// Short lines for the result card.
  List<String> get lines => [
        if (judged > 0) 'Dynamics marks: followed $followed of $judged',
        if (balance case final b?)
          b >= step
              ? 'Balance: the right hand sings over the left'
              : b <= -step
                  ? 'Balance: the left hand is louder than the right; let the tune come through'
                  : 'Balance: both hands about as loud; try the tune a little louder',
        if (unevenness case final u?)
          u <= evenLimit
              ? 'Evenness: steady (notes within about ${(u * 100).round()}% of their neighbours)'
              : 'Evenness: uneven (notes jump about ${(u * 100).round()}% from their neighbours)',
      ];
}
