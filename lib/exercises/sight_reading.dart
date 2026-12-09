import 'dart:math';

import '../score/score.dart';
import 'keys.dart';
import 'score_builder.dart';

/// One step on the sight-reading ladder.
class SightReadingLevel {
  const SightReadingLevel(this.level, this.label, this.description);
  final int level; // 1..5
  final String label, description;

  static const all = [
    SightReadingLevel(1, 'First steps', 'Right hand in a five-finger position. Quarter, half and whole notes.'),
    SightReadingLevel(2, 'Both hands', 'Melody within an octave, steps and thirds, eighth notes. Bass notes in the left hand.'),
    SightReadingLevel(3, 'Moving on', 'Skips up to a fifth, dotted rhythms and rests. Half-note bass.'),
    SightReadingLevel(4, 'Intermediate', 'Wider leaps, chromatic notes and 2/4 time. Broken-chord bass.'),
    SightReadingLevel(5, 'Advanced', 'Sixteenth notes and double notes over an Alberti bass.'),
  ];
}

/// A procedurally generated sight-reading piece. The same key, level, seed
/// and length always give the same piece.
class SightReadingSpec {
  const SightReadingSpec({required this.key, required this.level, required this.seed, this.bars = 8});

  final MusicKey key;
  final int level; // 1..5
  final int seed;
  final int bars;

  /// Progress is kept per key and level (every seed counts towards the same best).
  String get id => idFor(key, level);

  static String idFor(MusicKey key, int level) => 'sight:${key.id}:L$level';

  /// The key and level of an [id], or null if it isn't a sight-reading id.
  static (MusicKey, int)? parseId(String id) {
    final m = RegExp(r'^sight:([^:]+):L(\d+)$').firstMatch(id);
    final key = m == null ? null : MusicKey.byId(m.group(1)!);
    final level = int.tryParse(m?.group(2) ?? '');
    if (key == null || level == null || level < 1 || level > SightReadingLevel.all.length) return null;
    return (key, level);
  }

  String get title => 'Sight reading in ${key.name}';
  String get subtitle => 'Level $level · ${SightReadingLevel.all[level - 1].label} · #$seed';

  /// A spec for a fresh random piece.
  static SightReadingSpec random(MusicKey key, int level, {int bars = 8}) =>
      SightReadingSpec(key: key, level: level, seed: Random().nextInt(1 << 31), bars: bars);

  SightReadingSpec next() => random(key, level, bars: bars);

  Score build() => _Generator(this).build();
}

typedef _Item = ({int degree, int units, bool rest, bool strong, int chord, List<int> extra});

class _Generator {
  _Generator(this.spec) : rng = Random(spec.seed);
  final SightReadingSpec spec;
  final Random rng;

  int get level => spec.level;
  MusicKey get key => spec.key;

  // Note lengths in sixteenths; negative = rest. Each level adds to the last.
  static const _patterns = <int, List<List<List<int>>>>{
    16: [
      [[16], [8, 8], [4, 4, 8], [8, 4, 4], [4, 4, 4, 4], [12, 4]],
      [[2, 2, 4, 4, 4], [4, 4, 2, 2, 4], [4, 2, 2, 8], [8, 2, 2, 4]],
      [[6, 2, 4, 4], [4, 4, 6, 2], [6, 2, 8], [2, 2, 2, 2, 8], [4, -4, 4, 4]],
      [[4, 4, 4, -4], [8, -4, 4], [6, 2, 6, 2], [2, 2, 4, 2, 2, 4], [-4, 4, 8]],
      [[1, 1, 1, 1, 4, 4, 4], [4, 1, 1, 1, 1, 8], [2, 1, 1, 4, 8], [3, 1, 4, 2, 2, 4], [1, 1, 1, 1, 1, 1, 1, 1, 8]],
    ],
    12: [
      [[12], [8, 4], [4, 8], [4, 4, 4]],
      [[2, 2, 4, 4], [4, 2, 2, 4]],
      [[6, 2, 4], [2, 2, 2, 2, 4], [4, -4, 4]],
      [[8, -4], [6, 2, 2, 2], [-4, 4, 4]],
      [[1, 1, 1, 1, 4, 4], [4, 1, 1, 1, 1, 4], [3, 1, 8]],
    ],
    8: [
      [[8], [4, 4]],
      [[2, 2, 4], [4, 2, 2]],
      [[6, 2], [2, 2, 2, 2]],
      [[4, -4], [-4, 4]],
      [[1, 1, 1, 1, 4], [3, 1, 4]],
    ],
  };

  Score build() {
    final (beats, beatType) = _pick(switch (level) {
      1 => const [(4, 4)],
      2 || 3 => const [(4, 4), (3, 4)],
      4 => const [(4, 4), (3, 4), (2, 4)],
      _ => const [(4, 4), (3, 4)],
    });
    final barUnits = beats * 16 ~/ beatType;
    final b = ScoreBuilder(
      title: spec.title,
      subtitle: spec.subtitle,
      key: key,
      beats: beats,
      beatType: beatType,
      bpm: const [60.0, 66.0, 72.0, 80.0, 88.0][level - 1],
    );
    final chords = _progression();
    final melody = _melody(chords, barUnits);
    if (level >= 4) _chromaticApproaches(melody);

    final rh = _rhOctave;
    Pitch mp(int d, int chord) => key.degree(d, rh, raiseLeading: key.minor && chord == 4);
    for (final (i, m) in melody.indexed) {
      final t = m.units * sixteenth;
      final p = mp(m.degree, m.chord);
      final top = _raised.contains(i) ? Pitch(p.step, p.alter + 1, p.octave) : p;
      b.upper.add(m.rest ? Ev.rest(t) : Ev([for (final e in m.extra) mp(e, m.chord), top], t));
    }
    if (level >= 2) b.lower.addAll(_bass(chords, barUnits));
    return b.build();
  }

  T _pick<T>(List<T> xs) => xs[rng.nextInt(xs.length)];

  /// Chord root per bar (scale degree 0..6): starts on I, ends V–I.
  List<int> _progression() {
    final n = spec.bars;
    const next = {
      0: [3, 4, 5, 1, 3, 4],
      1: [4, 4, 3],
      3: [4, 0, 1, 4],
      4: [0, 0, 5],
      5: [3, 1],
    };
    final out = <int>[0];
    while (out.length < n - 2) {
      final options = level == 1 ? const [0, 4] : next[out.last]!;
      out.add(_pick(options));
    }
    if (n >= 2) out.add(4);
    out.add(0);
    return out.sublist(out.length - n);
  }

  (int, int) get _range => switch (level) { 1 => (0, 4), 2 => (0, 7), 3 || 4 => (-3, 9), _ => (-4, 9) };

  /// Octave of the melody's tonic: from middle C for the five-finger levels,
  /// a little higher once the melody also goes below the tonic.
  int get _rhOctave => key.octaveFrom(level <= 2 ? 60 : 62);
  int get _maxLeap => switch (level) { 1 || 2 => 2, 3 => 4, _ => 7 };

  /// Highest left-hand note in [bar], as a degree in the melody's octave.
  int _bassTop(List<int> chords, int bar, int barUnits) {
    final chord = chords[bar];
    final r = chord >= 4 ? chord - 7 : chord;
    final top = bar == chords.length - 1 || level == 2
        ? r
        : level == 4 && barUnits >= 12
            ? r + 7
            : r + 4;
    return top + 7 * (key.octaveFrom(43) - _rhOctave);
  }

  List<_Item> _melody(List<int> chords, int barUnits) {
    final (rangeLo, hi) = _range;
    const beatUnits = 4; // a quarter note
    final pool = _patterns[barUnits]!;
    final out = <_Item>[];
    var cur = level == 1 ? 0 : _pick(const [0, 2, 4]);
    var first = true;
    for (var bar = 0; bar < chords.length; bar++) {
      final chord = chords[bar];
      // Keep the melody above the bass so the hands never need the same key.
      final lo = level == 1 ? rangeLo : max(rangeLo, _bassTop(chords, bar, barUnits) + 1);
      final last = bar == chords.length - 1;
      final List<int> rhythm;
      if (last) {
        rhythm = [barUnits];
      } else {
        // Favour the patterns new at this level.
        final own = pool[level - 1];
        final all = [for (var l = 0; l < level; l++) ...pool[l]];
        rhythm = rng.nextDouble() < 0.4 && own.isNotEmpty ? _pick(own) : _pick(all);
      }
      var pos = 0;
      for (final (i, u) in rhythm.indexed) {
        final units = u.abs();
        final strong = pos % beatUnits == 0;
        if (u < 0) {
          out.add((degree: cur, units: units, rest: true, strong: strong, chord: chord, extra: const []));
          pos += units;
          continue;
        }
        final penultimate = bar == chords.length - 2 && i == rhythm.length - 1;
        final int d;
        if (first) {
          d = cur < lo ? const [0, 2, 4, 7].firstWhere((t) => t >= lo) : cur;
          first = false;
        } else if (last) {
          d = [0, 7].where((t) => t >= lo && t <= hi).reduce((a, b) => (a - cur).abs() <= (b - cur).abs() ? a : b);
        } else {
          d = _nextDegree(cur, chord, strong, penultimate, lo, hi);
        }
        // Double notes at level 5: a third or sixth below a longer note.
        final extra = <int>[];
        if (level == 5 && units >= 4 && strong && rng.nextDouble() < 0.4) {
          final below = rng.nextBool() ? d - 2 : d - 5;
          if (below >= lo) extra.add(below);
        }
        out.add((degree: d, units: units, rest: false, strong: strong, chord: chord, extra: extra));
        cur = d;
        pos += units;
      }
    }
    return out;
  }

  int _nextDegree(int cur, int chord, bool strong, bool penultimate, int lo, int hi) {
    final tones = {chord % 7, (chord + 2) % 7, (chord + 4) % 7};
    final candidates = <int>[], weights = <double>[];
    for (var d = lo; d <= hi; d++) {
      final leap = (d - cur).abs();
      if (leap > _maxLeap) continue;
      var w = switch (leap) { 0 => 0.6, 1 => 4.0, 2 => 2.0, _ => 1.5 / leap };
      if (strong) w *= tones.contains(d % 7) ? 4 : 0.25;
      // Lead into the final tonic by step.
      if (penultimate) w *= (d - 7).abs() == 1 || d.abs() == 1 || d == 6 || d == -1 ? 6 : 0.2;
      // Drift back towards the middle of the range.
      final mid = (lo + hi) / 2;
      if ((d - mid).abs() > (cur - mid).abs()) w *= 0.8;
      candidates.add(d);
      weights.add(w);
    }
    var r = rng.nextDouble() * weights.fold(0.0, (a, b) => a + b);
    for (var i = 0; i < candidates.length; i++) {
      r -= weights[i];
      if (r <= 0) return candidates[i];
    }
    return candidates.last;
  }

  /// Marks weak-beat notes that step up a whole tone onto a strong beat; they're
  /// raised a semitone to become chromatic leading notes.
  final _raised = <int>{};

  void _chromaticApproaches(List<_Item> melody) {
    final rh = _rhOctave;
    for (var i = 0; i + 1 < melody.length; i++) {
      final a = melody[i], b = melody[i + 1];
      if (a.rest || b.rest || a.strong || !b.strong || b.degree - a.degree != 1 || a.extra.isNotEmpty) continue;
      final pa = key.degree(a.degree, rh, raiseLeading: key.minor && a.chord == 4);
      final pb = key.degree(b.degree, rh, raiseLeading: key.minor && b.chord == 4);
      if (pb.midi - pa.midi == 2 && pa.alter <= 0 && !(pa.alter == 0 && (pa.step == 2 || pa.step == 6)) && rng.nextDouble() < (level == 4 ? 0.3 : 0.45)) _raised.add(i);
    }
  }

  List<Ev> _bass(List<int> chords, int barUnits) {
    final lh = key.octaveFrom(43);
    final out = <Ev>[];
    for (final (bar, chord) in chords.indexed) {
      final r = chord >= 4 ? chord - 7 : chord;
      Pitch p(int d) => key.degree(d, lh, raiseLeading: key.minor && chord == 4);
      final barTicks = barUnits * sixteenth;
      if (bar == chords.length - 1 || level == 2) {
        out.add(Ev.note(p(r), barTicks));
        continue;
      }
      switch (level) {
        case 3:
          // Root, then the fifth.
          final first = barUnits == 12 ? half : barTicks ~/ 2;
          out
            ..add(Ev.note(p(r), first))
            ..add(Ev.note(p(r + 4), barTicks - first));
        case 4:
          // Root, fifth, octave, fifth in quarter notes.
          const shape = [0, 4, 7, 4];
          for (var i = 0; i < barUnits ~/ 4; i++) {
            out.add(Ev.note(p(r + shape[i % 4]), quarter));
          }
        default:
          // Alberti bass: root, fifth, third, fifth in eighth notes.
          const shape = [0, 4, 2, 4];
          for (var i = 0; i < barUnits ~/ 2; i++) {
            out.add(Ev.note(p(r + shape[i % 4]), eighth));
          }
      }
    }
    return out;
  }
}
