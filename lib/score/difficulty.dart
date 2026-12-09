/// Measured playing features of a score, and the 1–5 difficulty estimate
/// built from them. The rubric the levels follow is in docs/DIFFICULTY.md;
/// bundled songs carry hand grades in their catalogue.json instead.
library;

import 'dart:math' as math;

import 'musicxml_parser.dart' show keyAlterations;
import 'score.dart';

/// Per-hand measurements. Staff 0 is the right hand, staff 1 the left.
class HandFeatures {
  HandFeatures({
    required this.notes,
    required this.onsets,
    required this.fastSeconds,
    required this.maxChord,
    required this.bigChords,
    required this.maxSpan,
    required this.leaps,
    required this.bigLeaps,
    required this.shifts,
    required this.range,
  });

  /// Key presses (tied continuations excluded).
  final int notes;

  /// Distinct attack times.
  final int onsets;

  /// Time between attacks that only the quickest 10% of this hand's notes beat, in seconds at the marked tempo.
  final double fastSeconds;

  /// Most notes struck at once.
  final int maxChord;

  /// Share of attacks with 3 or more notes.
  final double bigChords;

  /// Widest chord, in semitones.
  final int maxSpan;

  /// Share of moves (outer note to outer note) wider than a fifth (7 semitones), and wider than an octave.
  final double leaps, bigLeaps;

  /// Hand-position changes per 10 attacks: times the hand has to leave a five-finger (perfect fifth) span.
  final double shifts;

  /// Lowest to highest note, in semitones.
  final int range;
}

class DifficultyFeatures {
  DifficultyFeatures._({
    required this.bars,
    required this.seconds,
    required this.bpm,
    required this.notes,
    required this.onsetsPerSecond,
    required this.peakOnsetsPerSecond,
    required this.right,
    required this.left,
    required this.leftShare,
    required this.together,
    required this.independent,
    required this.dotted,
    required this.tuplets,
    required this.syncopated,
    required this.sixteenths,
    required this.fifths,
    required this.outOfKey,
  });

  final int bars;

  /// Playing time at the marked tempo (repeats unrolled).
  final double seconds;

  /// Average quarter notes per minute over the piece.
  final double bpm;

  /// Key presses in both hands.
  final int notes;

  /// Attack times per second, whole piece, and in the busiest 10% of bars.
  final double onsetsPerSecond, peakOnsetsPerSecond;

  final HandFeatures right;
  final HandFeatures? left; // null when the left hand never plays

  /// Share of key presses that are in the left hand.
  final double leftShare;

  /// Share of beats where both hands play.
  final double together;

  /// Share of beats where both hands play with different rhythms (both attack, at different times).
  final double independent;

  /// Share of notes that are dotted, in tuplets, syncopated (start off the beat and sound across the next
  /// one), and that are a sixteenth or shorter.
  final double dotted, tuplets, syncopated, sixteenths;

  /// Sharps (+) or flats (−) in the opening key signature.
  final int fifths;

  /// Share of notes outside the key signature.
  final double outOfKey;

  static DifficultyFeatures of(Score s) {
    final playable = s.notes.where((n) => n.playable).toList();
    final seconds = math.max(s.secondsAt(s.length.toDouble()), 0.001);
    final bpm = s.length == 0 ? 0.0 : s.length / ticksPerQuarter / seconds * 60;
    final onsets = playable.map((n) => n.onset).toSet().length;

    // Busiest bars: attacks per second in each bar, 90th percentile.
    final perBar = <double>[];
    final barOnsets = <int, Set<int>>{};
    for (final n in playable) {
      (barOnsets[n.measure] ??= {}).add(n.onset);
    }
    for (final m in s.measures) {
      final secs = s.secondsAt(m.end.toDouble()) - s.secondsAt(m.start.toDouble());
      if (secs > 0) perBar.add((barOnsets[m.index]?.length ?? 0) / secs);
    }

    HandFeatures? hand(int staff) {
      final ns = playable.where((n) => n.staff == staff).toList();
      if (ns.isEmpty) return null;
      final byOnset = <int, List<ScoreNote>>{};
      for (final n in ns) {
        (byOnset[n.onset] ??= []).add(n);
      }
      final times = byOnset.keys.toList()..sort();
      final gaps = <double>[];
      for (var i = 1; i < times.length; i++) {
        gaps.add(s.secondsAt(times[i].toDouble()) - s.secondsAt(times[i - 1].toDouble()));
      }
      var maxChord = 1, maxSpan = 0, big = 0, leaps = 0, bigLeaps = 0, shifts = 0;
      int? prev;
      int? lo, hi;
      for (final t in times) {
        final midis = byOnset[t]!.map((n) => n.midi).toSet().toList()..sort();
        maxChord = math.max(maxChord, midis.length);
        final span = midis.last - midis.first;
        maxSpan = math.max(maxSpan, span);
        if (midis.length >= 3) big++;
        // The note the hand leads with: top for the right hand, bottom for the left.
        final lead = staff == 0 ? midis.last : midis.first;
        if (prev != null) {
          final d = (lead - prev).abs();
          if (d > 7) leaps++;
          if (d > 12) bigLeaps++;
        }
        prev = lead;
        // A position covers a fifth, or the chord's own span if wider.
        final nlo = math.min(lo ?? midis.first, midis.first), nhi = math.max(hi ?? midis.last, midis.last);
        if (lo == null || nhi - nlo <= math.max(7, span)) {
          lo = nlo;
          hi = nhi;
        } else {
          shifts++;
          lo = midis.first;
          hi = midis.last;
        }
      }
      final all = ns.map((n) => n.midi);
      return HandFeatures(
        notes: ns.length,
        onsets: times.length,
        fastSeconds: gaps.isEmpty ? 4 : _percentile(gaps, 0.1),
        maxChord: maxChord,
        bigChords: big / times.length,
        maxSpan: maxSpan,
        leaps: times.length < 2 ? 0 : leaps / (times.length - 1),
        bigLeaps: times.length < 2 ? 0 : bigLeaps / (times.length - 1),
        shifts: shifts / times.length * 10,
        range: all.reduce(math.max) - all.reduce(math.min),
      );
    }

    // Hands together / independent, per beat.
    var beats = 0, together = 0, independent = 0;
    final attacks = <int, List<Set<int>>>{}; // beat start -> attack times per hand
    for (final m in s.measures) {
      final step = m.beatTicks;
      for (var t = m.start; t < m.end; t += step) {
        attacks[t] = [{}, {}];
      }
    }
    final beatStarts = attacks.keys.toList()..sort();
    int beatOf(int tick) {
      var lo = 0, hi = beatStarts.length - 1;
      while (lo < hi) {
        final mid = (lo + hi + 1) >> 1;
        if (beatStarts[mid] <= tick) {
          lo = mid;
        } else {
          hi = mid - 1;
        }
      }
      return beatStarts[lo];
    }

    if (beatStarts.isNotEmpty) {
      for (final n in playable) {
        attacks[beatOf(n.onset)]![n.staff.clamp(0, 1)].add(n.onset);
      }
      for (final a in attacks.values) {
        if (a[0].isEmpty && a[1].isEmpty) continue;
        beats++;
        if (a[0].isNotEmpty && a[1].isNotEmpty) {
          together++;
          if (a[0].length != a[1].length || !a[0].containsAll(a[1])) independent++;
        }
      }
    }

    // Where each tie chain stops sounding, keyed by its first note.
    final chainEnd = <ScoreNote, int>{};
    for (final n in s.notes) {
      final root = n.tieRoot;
      chainEnd[root] = math.max(chainEnd[root] ?? root.end, n.end);
    }
    var dotted = 0, tuplets = 0, syncopated = 0, sixteenths = 0, outOfKey = 0;
    for (final n in playable) {
      final m = s.measures[n.measure];
      if (n.dots > 0) dotted++;
      final nominal = (n.value.quarters * ticksPerQuarter * (2 - math.pow(0.5, n.dots))).round();
      if (n.tieStart || n.tieStop) {
        // Tied notes' durations don't say much about tuplets.
      } else if (nominal > 0 && (n.duration - nominal).abs() > 2) {
        tuplets++;
      }
      if (n.value.quarters <= 0.25 && n.duration < ticksPerQuarter ~/ 3) sixteenths++;
      final beat = m.beatTicks;
      final pos = (n.onset - s.barOrigin(n.measure)) % beat;
      final end = chainEnd[n] ?? n.end;
      if (pos != 0 && end - n.onset > beat - pos) syncopated++;
      if (n.pitch.alter != keyAlterations(m.fifths)[n.pitch.step]) outOfKey++;
    }
    final total = math.max(playable.length, 1);
    final right = hand(0) ?? hand(1)!;
    final left = hand(0) == null ? null : hand(1);
    return DifficultyFeatures._(
      bars: s.measures.length,
      seconds: seconds,
      bpm: bpm,
      notes: playable.length,
      onsetsPerSecond: onsets / seconds,
      peakOnsetsPerSecond: perBar.isEmpty ? 0 : _percentile(perBar, 0.9),
      right: right,
      left: left,
      leftShare: playable.where((n) => n.staff == 1).length / total,
      together: beats == 0 ? 0 : together / beats,
      independent: beats == 0 ? 0 : independent / beats,
      dotted: dotted / total,
      tuplets: tuplets / total,
      syncopated: syncopated / total,
      sixteenths: sixteenths / total,
      fifths: s.measures.isEmpty ? 0 : s.measures.first.fifths,
      outOfKey: outOfKey / total,
    );
  }
}

double _percentile(List<double> xs, double p) {
  final sorted = [...xs]..sort();
  return sorted[((sorted.length - 1) * p).round()];
}

/// 1–5 difficulty estimated from the notes, for songs without a hand grade.
///
/// A linear fit to the hand grades of the 203 bundled songs (see docs/DIFFICULTY.md for the agreement), plus a
/// rule for level 1, which a straight line never reaches: a short, plain piece with no syncopation, sixteenths,
/// tuplets or right-hand chords, little hand independence, in an easy key, that stays in one position.
int estimateDifficulty(DifficultyFeatures f) {
  final left = f.left;
  final score = 0.97 +
      0.12 * (f.right.shifts + (left?.shifts ?? 0)) +
      1.29 * f.right.bigChords -
      0.46 * (left?.bigChords ?? 0) + // the block-chord left hands of lead sheets make songs look harder than they are
      2.09 * f.syncopated +
      0.12 * f.fifths.abs() +
      0.34 * f.sixteenths +
      0.25 * f.peakOnsetsPerSecond +
      0.71 * f.independent;
  final level = score.round().clamp(1, 5);
  final plain = f.seconds <= 80 &&
      f.syncopated < 0.02 &&
      f.sixteenths < 0.02 &&
      f.tuplets < 0.01 &&
      f.right.bigChords < 0.05 &&
      f.fifths.abs() <= 2 &&
      f.independent < 0.25 &&
      f.right.shifts <= 1.5;
  return plain && level <= 2 ? 1 : level;
}
