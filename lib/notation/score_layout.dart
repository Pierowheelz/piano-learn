import 'dart:math' as math;

import '../score/score.dart';

/// Horizontal layout in staff spaces. Breaks the score into system lines that
/// fit [lineWidth] and maps ticks to x positions for the cursor.
class ScoreLayout {
  ScoreLayout(this.score, this.lineWidth) {
    _build();
  }

  final Score score;
  final double lineWidth; // in staff spaces
  final List<SystemLine> lines = [];

  /// Room left of the notehead column at a tick, in staff spaces (unstretched),
  /// from left to right: a mid-measure clef, grace notes, an arpeggio and
  /// accidentals.
  final Map<int, ({double clef, double grace, double arp, double acc})> pads = {};

  /// Vertical metrics (staff spaces). The margins are minimums: each line
  /// grows to fit what sticks out of its staves (see [_reach]).
  static const double topMargin = 3.0; // above the top staff
  static const double staffGap = 5.0; // between bottom of upper and top of lower staff
  static const double bottomMargin = 2.5;
  static const double lineGap = 1.0; // between systems
  static const double headWidth = 1.18;
  static const double leadIn = 10.0; // empty bar before the first measure for the count-in sweep
  static const double graceScale = 0.62; // grace notes relative to normal notes
  static const double graceStep = 0.95; // x distance between grace notes

  /// Y (within [line]'s system) of a diatonic step on [staff] at [tick].
  double yFor(SystemLine line, int diatonic, int staff, int tick) =>
      line.staffTop(staff) + (score.clefAt(staff, tick).bottomLine + 8 - diatonic) / 2;

  /// Chord symbols: text height, and the lowest their bottom edge may sit
  /// (staff spaces above the top line).
  static const double chordTextHeight = 2.0, chordLift = 1.4;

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

  /// Distance in staff spaces from the top of the score to line position
  /// [pos] (line index, fractions in between).
  double offsetOf(double pos) {
    if (lines.isEmpty) return 0;
    final i = pos.floor().clamp(0, lines.length - 1);
    final l = lines[i];
    return l.y + (pos - i) * l.step;
  }

  /// The line position at [offset] staff spaces from the top of the score.
  double posAt(double offset) {
    if (lines.isEmpty) return 0;
    var i = 0;
    while (i + 1 < lines.length && lines[i + 1].y <= offset) {
      i++;
    }
    return i + (offset - lines[i].y) / lines[i].step;
  }

  /// Height of the whole score, every line and gap.
  double get totalHeight => lines.isEmpty ? 0 : lines.last.y + lines.last.step;

  /// A typical system's height plus [lineGap], for sizing the view before the
  /// score is broken into lines.
  static double typicalStep(Score score) {
    final heights = [for (final r in _reachOf(score)) _Reach.combine(score, [r]).height]..sort();
    return (heights.isEmpty ? topMargin + 4 + (score.staffCount == 2 ? staffGap + 4 : 0) + bottomMargin : heights[(heights.length * 3) ~/ 4]) + lineGap;
  }

  static final _reaches = Expando<List<_Reach>>();
  static List<_Reach> _reachOf(Score score) => _reaches[score] ??= _reach(score);

  /// How far each measure's notes and markings stick out of the staves.
  /// Mirrors where the painter puts things, roughly and on the generous side.
  static List<_Reach> _reach(Score score) {
    final r = List.generate(score.measures.length, (_) => _Reach(score.staffCount));
    double local(int diatonic, int staff, int tick) => (score.clefAt(staff, tick).bottomLine + 8 - diatonic) / 2;

    // Notes: heads, stems and beams, ties, marks and 8va lines.
    final tiedOn = {for (final n in score.notes) if (n.tiedFrom != null) n.tiedFrom!.id};
    final ext = <int, (double, double)>{}; // note id -> (top, bottom)
    for (final n in score.notes) {
      final y = local(n.written.diatonic, n.staff, n.onset);
      var t = y - 0.6, b = y + 0.6;
      final up = (n.stem ?? StemDir.up) == StemDir.up;
      if (n.value.quarters < 4) {
        final len = _stemLength(n);
        if (up) t = math.min(t, math.min(y - len, 2.0));
        if (!up) b = math.max(b, math.max(y + len, 2.0));
      }
      if (n.tiedFrom != null || tiedOn.contains(n.id)) {
        if (up) b = math.max(b, y + 1.8);
        if (!up) t = math.min(t, y - 1.8);
      }
      final marks = n.marks;
      if (marks.isNotEmpty) {
        final below = n.value.quarters < 4 ? up : n.staff == 1;
        if (marks.any(_articulations.contains)) {
          if (below) b = math.max(b, y + 2.2);
          if (!below) t = math.min(t, y - 2.2);
        }
        if (marks.any(_ornaments.contains)) t = math.min(-1.0, t - 1.0) - 1.8;
        if (marks.contains(NoteMark.fermataBelow)) b = math.max(5.0, b + 1.0) + 1.5;
      }
      if (n.octaveShift > 0) t = math.min(-2.2, t - 1.4) - 1.3;
      if (n.octaveShift < 0) b = math.max(6.2, b + 1.4) + 1.3;
      ext[n.id] = (t, b);
      r[n.measure].add(n.staff, t, b);
    }

    // Slurs: over (or under) their end notes, bulging to clear the notes between.
    if (score.slurs.isNotEmpty) {
      final byId = {for (final n in score.notes) n.id: n};
      final chordExt = <(int, int, int), (double, double)>{};
      for (final n in score.notes) {
        final k = (n.staff, n.voice, n.onset), e = ext[n.id]!, c = chordExt[k];
        chordExt[k] = c == null ? e : (math.min(c.$1, e.$1), math.max(c.$2, e.$2));
      }
      for (final s in score.slurs) {
        final a = byId[s.from], z = byId[s.to];
        if (a == null || z == null || z.onset <= a.onset) continue;
        // The painter picks the side from the ends shown on each line, so a
        // slur split over two lines can take a different side on each.
        bool overOnly(Iterable<ScoreNote> ends) {
          final ups = {for (final n in ends) if (n.value.quarters < 4) (n.stem ?? StemDir.up) == StemDir.up};
          return !(ups.length == 1 && ups.single);
        }
        final sides = s.above != null
            ? {s.above!}
            : {
                overOnly([a, z]),
                if (a.measure != z.measure) ...{overOnly([a]), overOnly([z])},
                if (z.measure - a.measure > 1) true, // a middle line shows neither end: over
              };
        // The curve leaves from the outer note of each end's chord. A cross-staff
        // end is in the other staff's coordinates, so it's left out.
        final ends = [for (final n in [a, z]) if (n.staff == a.staff) chordExt[(n.staff, n.voice, n.onset)]!];
        final tilt = ends.length < 2 ? (0.0, 0.0) : ((ends[0].$1 - ends[1].$1).abs() / 2, (ends[0].$2 - ends[1].$2).abs() / 2);
        var t = ends.map((e) => e.$1).reduce(math.min) - 2.2;
        var b = ends.map((e) => e.$2).reduce(math.max) + 2.2;
        for (final n in score.notes) {
          if (n.onset >= z.onset) break;
          if (n.onset <= a.onset || n.staff != a.staff || n.voice != a.voice) continue;
          // The painter's bulge clears these from a chord between ends at
          // different heights, so it can rise past them by half the difference.
          t = math.min(t, ext[n.id]!.$1 - 1.0 - tilt.$1);
          b = math.max(b, ext[n.id]!.$2 + 1.0 + tilt.$2);
        }
        for (var m = a.measure; m <= z.measure; m++) {
          r[m].add(a.staff, sides.contains(true) ? t : 0, sides.contains(false) ? b : 4);
        }
      }
    }

    // Rests moved off the middle of the staff.
    for (final rest in score.rests) {
      final d = rest.displayStep;
      if (d != null) {
        final y = local(d, rest.staff, rest.onset);
        r[rest.measure].add(rest.staff, y - 1.6, y + 1.6);
      }
    }

    // Grace notes: small, stems up.
    for (final g in score.graceNotes) {
      final y = local(g.written.diatonic, g.staff, g.onset);
      r[score.measureAt(g.onset)].add(g.staff, y - 3.0, y + 0.5);
    }

    // Tuplet numbers and brackets, on the stem side.
    for (final tu in score.tuplets) {
      final members = [
        for (final n in score.notes)
          if (n.staff == tu.staff && n.voice == tu.voice && n.onset >= tu.start && n.onset <= tu.end) n
      ];
      if (members.isEmpty) continue;
      final stemmed = members.where((n) => n.value.quarters < 4);
      final above = stemmed.isEmpty ? tu.staff == 0 : stemmed.where((n) => (n.stem ?? StemDir.up) == StemDir.up).length * 2 >= stemmed.length;
      final t = members.map((n) => ext[n.id]!.$1).reduce(math.min), b = members.map((n) => ext[n.id]!.$2).reduce(math.max);
      r[tu.measure].add(tu.staff, above ? math.min(-1.2, t - 1.0) - 1.2 : 0, above ? 4 : math.max(5.2, b + 1.0) + 1.0);
    }

    // Dynamics, hairpins and markers each sit clear of the notes only, not of
    // one another: measure from what the notes take.
    final hi = [for (final x in r) List.of(x.hi)], lo = [for (final x in r) List.of(x.lo)];

    // Dynamics and hairpins: outside the staves, or a flag for the gap.
    void dynamic(int staff, bool below, int from, int to) {
      final inGap = score.staffCount == 2 && (staff == 0) == below;
      for (var m = from; m <= to; m++) {
        if (inGap) {
          r[m].gapDynamic = true;
        } else if (below) {
          r[m].add(staff, 0, math.max(5.9, lo[m][staff] + 1.4) + 0.9);
        } else {
          r[m].add(staff, math.min(-1.9, hi[m][staff] - 1.4) - 0.9, 4);
        }
      }
    }

    for (final d in score.dynamics) {
      final m = score.measureAt(d.tick);
      dynamic(d.staff, d.below, m, m);
    }
    for (final h in score.hairpins) {
      dynamic(h.staff, h.below, score.measureAt(h.start), score.measureAt(math.max(h.start, h.end - 1)));
    }

    // Chord symbols over the top staff, lifted over the notes under them.
    for (final c in score.chords) {
      final top = highestNear(score, c.tick - ticksPerQuarter ~/ 4, c.tick + ticksPerQuarter);
      r[c.measure].add(0, math.min(-chordLift, top - 0.5) - chordTextHeight - 0.3, 4);
    }

    // Segno, coda and D.C. text over the top staff.
    for (final mk in score.markers) {
      r[mk.measure].add(0, math.min(-1.6, hi[mk.measure][0] - 0.8) - 2.0, 4);
    }

    // Pedal marks: placed per line, see [_Reach.combine].
    for (final p in score.pedals) {
      for (var m = score.measureAt(p.start); m <= score.measureAt(math.max(p.start, p.end - 1)); m++) {
        r[m].pedal = true;
      }
    }
    return r;
  }

  static const _articulations = {NoteMark.staccato, NoteMark.staccatissimo, NoteMark.tenuto, NoteMark.accent, NoteMark.strongAccent};
  static const _ornaments = {NoteMark.trill, NoteMark.mordent, NoteMark.invertedMordent, NoteMark.turn, NoteMark.fermata};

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

    // Each line tall enough for what sticks out of its staves.
    final reach = _reachOf(score);
    var y = 0.0;
    for (final l in lines) {
      final beyond = <(int, int, bool), double>{};
      final beams = _beamReach(l, beyond);
      final staves = List.generate(score.staffCount, (s) => s);
      final v = _Reach.combine(score, [
        for (var m = l.first; m <= l.last; m++)
          reach[m].shifted([for (final s in staves) beyond[(m, s, true)] ?? 0], [for (final s in staves) beyond[(m, s, false)] ?? 0]),
        beams,
      ]);
      l
        ..y = y
        ..above = v.above
        ..gap = v.gap
        ..height = v.height;
      y += l.step;
    }
  }

  /// Beams in [line] where the painter puts them: each group's beam moves as
  /// a whole until every stem is long enough, so it can reach well past one
  /// stem's length.
  /// Also notes in [beyond], per (measure, staff, beam above), how much
  /// further than [_reach]'s estimate a beam reaches.
  _Reach _beamReach(SystemLine line, Map<(int, int, bool), double> beyond) {
    final r = _Reach(score.staffCount);
    double local(ScoreNote n) => (score.clefAt(n.staff, n.onset).bottomLine + 8 - n.written.diatonic) / 2;
    final chords = <(int, int, int), List<ScoreNote>>{};
    for (final n in score.notes) {
      if (n.measure > line.last) break;
      if (n.measure >= line.first) (chords[(n.staff, n.voice, n.onset)] ??= []).add(n);
    }
    final lanes = <(int, int), List<List<ScoreNote>>>{};
    for (final c in chords.values) {
      c.sort((a, b) => a.written.diatonic - b.written.diatonic);
      if (c.first.beams.isNotEmpty && c.first.value.beams > 0) (lanes[(c.first.staff, c.first.voice)] ??= []).add(c);
    }
    void place(List<List<ScoreNote>> g) {
      final up = (g.first.first.stem ?? StemDir.up) == StemDir.up;
      final near = [for (final c in g) up ? local(c.last) : local(c.first)];
      final xs = [
        for (final c in g) line.measureAt(c.first.measure).onsetX[c.first.onset]! + (up ? headWidth - 0.06 : 0.06)
      ];
      final (slope, offset) = beamLine(near, xs, up);
      final staff = g.first.first.staff;
      for (var i = 0; i < g.length; i++) {
        final y = near.first + offset + slope * (xs[i] - xs.first);
        r.add(staff, up ? y - 0.3 : 0, up ? 4 : y + 0.3);
        // Past the stem length [_reach] assumed: what it placed from the stem
        // tips (slurs, 8va lines, dynamics) moves out as far.
        final n = g[i].first, len = _stemLength(n);
        final past = up ? math.min(near[i] - len, 2.0) - y : y - math.max(near[i] + len, 2.0);
        if (past > 0) {
          final k = (n.measure, staff, up);
          beyond[k] = math.max(beyond[k] ?? 0, past);
        }
      }
    }

    for (final lane in lanes.values) {
      var group = <List<ScoreNote>>[];
      for (final c in lane) {
        final t = c.first.beams.first;
        if (t == BeamType.begin) group = [c];
        if (t == BeamType.continued || t == BeamType.end) group.add(c);
        if (t == BeamType.end && group.length >= 2 && group.first.first.beams.first == BeamType.begin) {
          place(group);
          group = [];
        }
      }
    }
    return r;
  }

  /// A beam group's line, from the notes nearest the stem tips and the stems'
  /// x: its slope, and its offset from the first note so every stem is at
  /// least 3 spaces long.
  static (double slope, double offset) beamLine(List<double> near, List<double> xs, bool up) {
    final slope = (xs.last == xs.first ? 0.0 : (near.last - near.first) / (xs.last - xs.first)).clamp(-0.18, 0.18);
    var offset = up ? -3.5 : 3.5;
    for (var i = 0; i < near.length; i++) {
      final y = near.first + offset + slope * (xs[i] - xs.first);
      if (up && y > near[i] - 3.0) offset -= y - (near[i] - 3.0);
      if (!up && y < near[i] + 3.0) offset += (near[i] + 3.0) - y;
    }
    return (slope, offset);
  }

  static double _stemLength(ScoreNote n) =>
      3.5 + (n.value.beams > 2 ? (n.value.beams - 2) * 0.75 : 0) + (n.beams.isNotEmpty ? 0.6 : 0);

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

  /// Vertical placement in staff spaces, set by [ScoreLayout]: the top of this
  /// system from the top of the score, the room above the top staff, between
  /// the staves, and the system's height.
  late final double y, above, gap, height;
  double get step => height + ScoreLayout.lineGap; // to the next line's top

  /// Y of the top line of [staff] within this system.
  double staffTop(int staff) => above + staff * (4 + gap);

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

/// What sticks out of the staves in a measure: staff-local y (0 = the
/// staff's top line, 4 = its bottom line, up is negative) per staff.
class _Reach {
  _Reach(int staves)
      : hi = List.filled(staves, 0.0),
        lo = List.filled(staves, 4.0);
  final List<double> hi, lo;
  bool gapDynamic = false, pedal = false;

  /// A copy with each staff's reach moved further up by [up] and down by [down].
  _Reach shifted(List<double> up, List<double> down) {
    if ([...up, ...down].every((d) => d == 0)) return this;
    return _Reach(hi.length)
      ..gapDynamic = gapDynamic
      ..pedal = pedal
      ..hi.setAll(0, [for (var s = 0; s < hi.length; s++) hi[s] - up[s]])
      ..lo.setAll(0, [for (var s = 0; s < lo.length; s++) lo[s] + down[s]]);
  }

  void add(int staff, double top, double bottom) {
    if (top < hi[staff]) hi[staff] = top;
    if (bottom > lo[staff]) lo[staff] = bottom;
  }

  /// The room a line of [measures] needs: above the top staff, between the
  /// staves (0 for one staff) and in all.
  static ({double above, double gap, double height}) combine(Score score, List<_Reach> measures) {
    final n = score.staffCount, last = n - 1;
    final hi = List.filled(n, 0.0), lo = List.filled(n, 4.0);
    var gapDynamic = false, pedal = false;
    for (final r in measures) {
      for (var s = 0; s < n; s++) {
        hi[s] = math.min(hi[s], r.hi[s]);
        lo[s] = math.max(lo[s], r.lo[s]);
      }
      gapDynamic |= r.gapDynamic;
      pedal |= r.pedal;
    }
    var below = lo[last] - 4 + 0.4;
    if (pedal) below = math.max(below, math.max(6.3, lo[last] + 1.8) - 4 + 0.5);
    final above = math.max(ScoreLayout.topMargin, -hi[0] + 0.4);
    final gap = n == 2 ? math.max(ScoreLayout.staffGap, lo[0] - 4 - hi[1] + (gapDynamic ? 3.2 : 0.6)) : 0.0;
    below = math.max(ScoreLayout.bottomMargin, below);
    return (above: above, gap: gap, height: above + 4 + (n == 2 ? gap + 4 : 0) + below);
  }
}
