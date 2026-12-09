import 'dart:math' as math;

import '../score/score.dart';

/// Horizontal layout in staff spaces. Breaks the score into system lines that
/// fit [lineWidth] and maps ticks to x positions for the cursor.
class ScoreLayout {
  ScoreLayout(this.score, this.lineWidth) : top = topFor(score) {
    _build();
  }

  final Score score;
  final double lineWidth; // in staff spaces
  final List<SystemLine> lines = [];

  /// Room left of the notehead column at a tick, in staff spaces (unstretched),
  /// from left to right: a mid-measure clef, grace notes, an arpeggio and
  /// accidentals.
  final Map<int, ({double clef, double grace, double arp, double acc})> pads = {};

  /// Vertical metrics (staff spaces).
  static const double topMargin = 3.0; // without chord symbols
  static const double staffGap = 5.0; // between bottom of upper and top of lower staff
  static const double bottomMargin = 2.5;
  static const double headWidth = 1.18;
  static const double leadIn = 10.0; // empty bar before the first measure for the count-in sweep
  static const double graceScale = 0.62; // grace notes relative to normal notes
  static const double graceStep = 0.95; // x distance between grace notes

  /// Space above the top staff: [topMargin], or more to fit chord symbols.
  final double top;

  double get systemHeight =>
      top + 4 + (score.staffCount == 2 ? staffGap + 4 : 0) + bottomMargin;

  /// Y of the top line of [staff] within a system.
  double staffTop(int staff) => top + staff * (4 + staffGap);

  /// Chord symbols: text height, and the lowest their bottom edge may sit
  /// (staff spaces above the top line).
  static const double chordTextHeight = 2.0, chordLift = 1.4;

  /// Space above the top staff for [score]: enough for its chord symbols to
  /// clear the top staff's high notes and up-stems nearby (capped, so one
  /// stray high note doesn't push every line apart).
  static double topFor(Score score) {
    if (score.chords.isEmpty) return topMargin;
    var lowest = -chordLift; // lowest bottom edge any chord needs (y, 0 = top line)
    for (final c in score.chords) {
      final top = highestNear(score, c.tick - ticksPerQuarter ~/ 4, c.tick + ticksPerQuarter);
      if (top - 0.5 < lowest) lowest = top - 0.5;
    }
    return (-lowest + chordTextHeight + 0.3).clamp(topMargin, 8.0);
  }

  /// Highest point (y, 0 = top line, up is negative) of the top staff's notes
  /// with onsets in [from, to): noteheads, and stems that point up.
  static double highestNear(Score score, int from, int to) {
    var top = 0.0;
    for (final n in score.notes) {
      if (n.onset >= to) break;
      if (n.staff != 0 || n.onset < from) continue;
      final y = (score.clefAt(0, n.onset).bottomLine + 8 - n.written.diatonic) / 2;
      final stemUp = n.stem != StemDir.down && n.value.quarters < 4;
      final t = stemUp ? y - 3.5 : y - 0.6;
      if (t < top) top = t;
    }
    return top;
  }

  /// Y (within a system) of a diatonic step on [staff] at [tick].
  double yFor(int diatonic, int staff, int tick) =>
      staffTop(staff) + (score.clefAt(staff, tick).bottomLine + 8 - diatonic) / 2;

  int lineForTick(double tick) {
    for (var i = lines.length - 1; i >= 0; i--) {
      if (lines[i].startTick <= tick) return i;
    }
    return 0;
  }

  void _build() {
    final ms = score.measures;
    if (ms.isEmpty) return;

    // Onsets per measure (notes and rests, both staves).
    final onsets = List.generate(ms.length, (_) => <int>{});
    final accCols = <int, int>{}; // tick -> accidental columns needed
    final dotted = <int>{};
    final seconds = <int>{}; // onsets with a displaced (second) notehead
    for (final n in score.notes) {
      onsets[n.measure].add(n.onset);
      if (n.dots > 0) dotted.add(n.onset);
    }
    for (final r in score.rests) {
      if (!r.wholeMeasure) onsets[r.measure].add(r.onset);
      if (r.dots > 0) dotted.add(r.onset);
    }
    final chords = <(int, int, int), List<ScoreNote>>{};
    for (final n in score.notes) {
      (chords[(n.staff, n.voice, n.onset)] ??= []).add(n);
    }
    for (final c in chords.values) {
      final acc = c.where((n) => n.accidental != null).length;
      final cols = acc == 0 ? 0 : (acc > 2 ? 2 : 1);
      accCols[c.first.onset] = math.max(accCols[c.first.onset] ?? 0, cols);
      final steps = c.map((n) => n.written.diatonic).toList()..sort();
      for (var i = 1; i < steps.length; i++) {
        if (steps[i] - steps[i - 1] <= 1) seconds.add(c.first.onset);
      }
    }

    // Grace notes, arpeggios and mid-measure clef changes need room too.
    final graceCols = <(int, int, int), ({int count, bool acc})>{};
    for (final g in score.graceNotes) {
      final k = (g.onset, g.staff, g.voice);
      final c = graceCols[k];
      graceCols[k] = (
        count: math.max(c?.count ?? 0, g.order + 1),
        acc: (c?.acc ?? false) || g.accidental != null,
      );
    }
    final graceW = <int, double>{};
    for (final MapEntry(:key, :value) in graceCols.entries) {
      final w = value.count * graceStep + (value.acc ? 0.8 : 0) + 0.4;
      graceW[key.$1] = math.max(graceW[key.$1] ?? 0, w);
      onsets[score.measureAt(key.$1)].add(key.$1); // a grace at the very end of a bar
    }
    final arp = {for (final n in score.notes) if (n.marks.contains(NoteMark.arpeggio)) n.onset};
    final clefW = <int, double>{};
    for (final c in score.clefChanges) {
      final mi = score.measureAt(c.tick);
      if (c.tick <= ms[mi].start) continue;
      final next = onsets[mi].where((t) => t >= c.tick).fold<int?>(null, (a, t) => a == null || t < a ? t : a);
      if (next != null) clefW[next] = 2.4;
    }
    for (final t in {...accCols.keys, ...graceW.keys, ...arp, ...clefW.keys}) {
      pads[t] = (clef: clefW[t] ?? 0, grace: graceW[t] ?? 0, arp: arp.contains(t) ? 0.9 : 0, acc: (accCols[t] ?? 0) * 1.1);
    }

    // Natural (unstretched) measure layouts.
    final natural = <_MeasureSpacing>[];
    for (var i = 0; i < ms.length; i++) {
      final m = ms[i];
      final ticks = onsets[i].toList()..sort();
      if (ticks.isEmpty || ticks.first > m.start) ticks.insert(0, m.start);
      var x = 1.2; // after the barline
      if (i == 0 && score.pickupGap > 0) x += _spaceFor(score.pickupGap); // pickup drawn as a full bar
      final xs = <int, double>{};
      for (var j = 0; j < ticks.length; j++) {
        final t = ticks[j];
        final next = j + 1 < ticks.length ? ticks[j + 1] : m.end;
        final pad = pads[t];
        if (pad != null) x += pad.clef + pad.grace + pad.arp + pad.acc;
        xs[t] = x;
        x += _spaceFor(next - t) + (dotted.contains(t) ? 0.6 : 0) + (seconds.contains(t) ? 1.1 : 0);
      }
      natural.add(_MeasureSpacing(i, xs, math.max(x + 0.4, 5)));
    }

    // Line breaking (greedy), then stretch each line to the full width.
    var i = 0;
    while (i < ms.length) {
      final first = i;
      final header = _headerWidth(ms[first], first == 0 || ms[first].showTime) + (first == 0 ? leadIn : 0);
      final available = lineWidth - header;
      var used = 0.0;
      final members = <_MeasureSpacing>[];
      while (i < ms.length) {
        final extra = i == first ? 0.0 : _changeWidth(ms[i - 1], ms[i]);
        final w = natural[i].width + extra;
        if (members.isNotEmpty && used + w > available) break;
        members.add(natural[i].withPrefix(extra));
        used += w;
        i++;
      }
      final isLast = i >= ms.length;
      var stretch = available / used;
      if (isLast && stretch > 1.3) stretch = 1.3;
      lines.add(SystemLine._(score, first, i - 1, header, first == 0 || ms[first].showTime, members, stretch));
    }
  }

  static double _spaceFor(int ticks) {
    final q = ticks / ticksPerQuarter;
    if (q <= 0) return 2.2;
    return math.max(2.2, 3.6 + 1.4 * math.log(q) / math.ln2);
  }

  static double _keyWidth(int fifths) => fifths == 0 ? 0 : fifths.abs() * 1.0 + 0.6;

  static double _headerWidth(Measure m, bool showTime) =>
      0.8 + 3.2 + _keyWidth(m.fifths) + (showTime ? 2.4 : 0) + 0.4;

  /// Extra width at the start of a measure for clef/key/time changes.
  double _changeWidth(Measure prev, Measure m) =>
      (clefChangesAt(score, m).isNotEmpty ? 2.4 : 0) +
      (m.fifths != prev.fifths ? _keyWidth(m.fifths == 0 ? prev.fifths : m.fifths) + 0.6 : 0) +
      (m.showTime ? 2.6 : 0);

  /// Staves whose clef changes at the start of [m] (not counting the first measure).
  static List<int> clefChangesAt(Score score, Measure m) => [
        if (m.start > 0)
          for (var s = 0; s < score.staffCount; s++)
            if (score.clefAt(s, m.start) != score.clefAt(s, m.start - 1)) s,
      ];
}

class _MeasureSpacing {
  _MeasureSpacing(this.index, this.onsetX, this.width, [this.prefix = 0]);
  final int index;
  final Map<int, double> onsetX;
  final double width;
  final double prefix; // room for key/time change glyphs

  _MeasureSpacing withPrefix(double p) => p == 0
      ? this
      : _MeasureSpacing(index, {for (final e in onsetX.entries) e.key: e.value + p}, width + p, p);
}

class LaidOutMeasure {
  LaidOutMeasure(this.measure, this.x, this.width, this.onsetX, this.prefix);
  final Measure measure;
  final double x; // left barline, relative to line start
  final double width;
  final Map<int, double> onsetX; // absolute x (line-relative) of the notehead column
  final double prefix; // width reserved at the start for key/time changes
  double get right => x + width;
}

class SystemLine {
  SystemLine._(Score score, this.first, this.last, this.headerWidth, this.showTime,
      List<_MeasureSpacing> spacing, double stretch) {
    var x = headerWidth;
    for (final s in spacing) {
      final m = score.measures[s.index];
      final w = s.width * stretch;
      measures.add(LaidOutMeasure(
        m,
        x,
        w,
        {for (final e in s.onsetX.entries) e.key: x + s.prefix + (e.value - s.prefix) * stretch},
        s.prefix,
      ));
      x += w;
    }
    width = x;
    for (final lm in measures) {
      final ts = lm.onsetX.keys.toList()..sort();
      for (final t in ts) {
        _anchors.add((t.toDouble(), lm.onsetX[t]! + ScoreLayout.headWidth / 2));
      }
    }
    _anchors.add((measures.last.measure.end.toDouble(), width));
    if (first == 0) {
      final gap = score.pickupGap;
      _anchors.insertAll(0, [
        (-(score.measures.first.countInTicks + gap).toDouble(), headerWidth - ScoreLayout.leadIn),
        if (gap > 0) (-gap.toDouble(), headerWidth), // empty start of a pickup bar
      ]);
    }
  }

  final int first, last; // measure indices
  final double headerWidth;
  final bool showTime;
  final List<LaidOutMeasure> measures = [];
  late final double width;
  final List<(double tick, double x)> _anchors = [];

  int get startTick => measures.first.measure.start;
  int get endTick => measures.last.measure.end;

  LaidOutMeasure measureAt(int index) => measures[index - first];

  /// The onset in this line whose column is nearest [x] (for dragging the cursor).
  int tickNearX(double x) {
    var best = startTick;
    var bestD = double.infinity;
    for (final (t, ax) in _anchors) {
      if (t < startTick || t >= endTick) continue;
      final d = (ax - x).abs();
      if (d < bestD) {
        bestD = d;
        best = t.toInt();
      }
    }
    return best;
  }

  /// Notehead column x for a tick in this line (falls back to interpolation).
  double xForTick(double tick) {
    if (tick <= _anchors.first.$1) return _anchors.first.$2;
    for (var i = 1; i < _anchors.length; i++) {
      final (t1, x1) = _anchors[i];
      if (tick <= t1) {
        final (t0, x0) = _anchors[i - 1];
        return x0 + (x1 - x0) * (tick - t0) / (t1 - t0);
      }
    }
    return _anchors.last.$2;
  }
}
