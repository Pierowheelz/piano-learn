import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import '../practice/dynamics_judge.dart' show DynamicsReport, DynamicsVerdict;
import '../practice/performance.dart';
import '../practice/timing.dart' show TimingVerdict, judgeTiming;
import '../score/musicxml_parser.dart' show chordsOf;
import '../score/score.dart';
import 'glyphs.dart';
import 'pitch.dart' as pitch;
import 'score_layout.dart';

part 'feedback_paint.dart';

/// A key the player pressed that wasn't expected: drawn as a red dot.
class WrongNote {
  const WrongNote(this.tick, this.midi);
  final double tick;
  final int midi;
}

/// Visual style and practice state the painter needs.
class ScoreStyle {
  const ScoreStyle({
    required this.ink,
    required this.wrong,
    required this.loopTint,
    required this.loopMarker,
    required this.labelBg,
    required this.labelInk,
    required this.labelAccent,
  });
  final Color ink, wrong, loopTint, loopMarker, labelBg, labelInk;
  final Color labelAccent; // finger numbers in the tap label
}

/// Paints a run of system lines starting at [linePos] (fractional while
/// scrolling) for the score view.
class ScorePainter extends CustomPainter {
  ScorePainter({
    required this.layout,
    required this.sp,
    required this.linePos,
    required this.style,
    required this.colorFor,
    required this.wrongNotes,
    required this.loop,
    required this.version,
    required this.glyphs,
    this.labelled = const {},
    this.labelsVersion = 0,
    this.fingers = const {},
    this.showFingering = false,
    this.fingerVisible = _always,
    this.timing,
    this.dynamics,
    this.feedbackVersion = 0,
    this.chordColor,
  });

  static bool _always(ScoreNote _) => true;

  final ScoreLayout layout;
  final double sp;
  final double linePos;
  final ScoreStyle style;
  final Color Function(ScoreNote) colorFor;
  final List<WrongNote> wrongNotes;
  final (int, int)? loop; // first and last measure of the loop region
  final int version; // bump to repaint when note states change
  final GlyphCache glyphs;
  final Set<int> labelled; // ids of notes showing their names
  final int labelsVersion; // bump when [labelled] changes
  final Map<int, int> fingers; // note id -> suggested finger, 1 = thumb
  final bool showFingering; // finger numbers on every note
  final bool Function(ScoreNote) fingerVisible; // false for the hand not being practised
  final TimingOverlay? timing; // null: timing feedback off
  final DynamicsOverlay? dynamics; // null: dynamics feedback off (marks not drawn)
  final int feedbackVersion; // bump when the feedback settings change

  /// Colour of chord symbol [index] in Score.chords (chord practice marks
  /// played and missed changes); null = ink.
  final Color? Function(int index)? chordColor;

  static const double leftMargin = 1.8; // spaces, room for the brace
  static const double lineGap = 1.0; // spaces between systems

  double get lineStep => (layout.systemHeight + lineGap) * sp;

  @override
  void paint(Canvas canvas, Size size) {
    final first = linePos.floor();
    final systems = <_SystemPainter>[];
    for (var li = math.max(0, first); li < layout.lines.length; li++) {
      final y = (li - linePos) * lineStep;
      if (y > size.height) break;
      systems.add(_SystemPainter(this, canvas, layout.lines[li], Offset(leftMargin * sp, y))..paint());
    }
    // Fingering and labels last so a neighbouring system can't paint over them.
    if (showFingering) {
      for (final s in systems) {
        s.paintFingering();
      }
    }
    if (labelled.isNotEmpty) {
      for (final s in systems) {
        s.paintLabels(size.height);
      }
    }
  }

  @override
  bool shouldRepaint(ScorePainter old) =>
      old.version != version ||
      old.linePos != linePos ||
      old.layout != layout ||
      old.sp != sp ||
      old.loop != loop ||
      old.labelsVersion != labelsVersion ||
      old.showFingering != showFingering ||
      old.feedbackVersion != feedbackVersion ||
      old.chordColor != chordColor ||
      !identical(old.fingers, fingers) ||
      old.style.ink != style.ink ||
      old.style.labelAccent != style.labelAccent;
}

class _Chord {
  _Chord(this.notes);
  final List<ScoreNote> notes; // sorted low to high
  late double stemX, tipY, nearY, farY;
  late bool up;
  late Color color;
  bool beamed = false;
  ScoreNote get n => notes.first;
}

class _SystemPainter {
  _SystemPainter(this.p, this.canvas, this.line, this.origin);

  final ScorePainter p;
  final Canvas canvas;
  final SystemLine line;
  final Offset origin;

  double get sp => p.sp;
  Score get score => p.layout.score;
  Color get ink => p.style.ink;
  double get fs => 4 * sp; // music font size

  double X(double x) => origin.dx + x * sp;
  double Y(double y) => origin.dy + y * sp;

  late final Paint thin = Paint()
    ..color = ink
    ..strokeWidth = math.max(1, sp * 0.11);

  double staffTopY(int staff) => p.layout.staffTop(staff);
  double get systemTop => staffTopY(0);
  double get systemBottom => staffTopY(score.staffCount - 1) + 4;

  /// Staff-space y of a diatonic step on [staff] at [tick].
  double yFor(int diatonic, int staff, int tick) => p.layout.yFor(diatonic, staff, tick);

  List<_Chord> chords = const []; // set by [paint], with stems and beams resolved

  void paint() {
    _loopShading();
    _staves();
    _header();
    for (final lm in line.measures) {
      _measureFurniture(lm);
    }
    final notes = score.notes.where((n) => n.measure >= line.first && n.measure <= line.last);
    chords = chordsOf(notes).values.map((ns) => _Chord(ns..sort((a, b) => a.pitch.diatonic - b.pitch.diatonic))).toList()
      ..sort((a, b) => a.n.onset - b.n.onset);
    for (final c in chords) {
      _prepareChord(c);
    }
    _beams(chords);
    for (final c in chords) {
      _drawChord(c);
    }
    _rests();
    _ties(notes);
    _wrongNotes();
    if (p.timing != null || p.dynamics != null) paintFeedback();
    _chordSymbols();
  }

  /// Chord symbols above the top staff, clear of the notes and stems below
  /// them (the layout reserves the room) and of each other.
  void _chordSymbols() {
    final all = score.chords;
    if (all.isEmpty) return;
    final top = staffTopY(0);
    final upper = chords.where((c) => c.n.staff == 0).toList();
    var prevRight = -double.infinity;
    for (var i = 0; i < all.length; i++) {
      final c = all[i];
      if (c.measure < line.first) continue;
      if (c.measure > line.last) break;
      final color = p.chordColor?.call(i) ?? ink;
      final tp = _chordText(c, color);
      final w = tp.width / sp;
      final lm = line.measureAt(c.measure);
      var x = math.max(lm.onsetX[c.tick] ?? line.xForTick(c.tick.toDouble()), lm.x + 0.4);
      if (x < prevRight + 0.6) x = prevRight + 0.6; // never on top of the previous symbol
      prevRight = x + w;
      // Lift it over any notehead or up-stem underneath.
      var bottom = top - ScoreLayout.chordLift;
      for (final ch in upper) {
        final hx = line.measureAt(ch.n.measure).onsetX[ch.n.onset]!;
        if (hx + ScoreLayout.headWidth < x - 0.2 || hx > x + w + 0.2) continue;
        final stemTop = ch.n.value.quarters < 4 && ch.up ? ch.tipY : double.infinity;
        final headTop = ch.notes.map((n) => yFor(n.pitch.diatonic, 0, n.onset)).reduce(math.min) - 0.6;
        bottom = math.min(bottom, math.min(stemTop, headTop) - 0.4);
      }
      bottom = math.max(bottom, ScoreLayout.chordTextHeight); // stay inside this system
      tp.paint(canvas, Offset(X(x), Y(bottom) - tp.height));
    }
  }

  static final _chordTexts = <(String, double, Color), TextPainter>{};

  TextPainter _chordText(ChordSymbol c, Color color) {
    if (_chordTexts.length > 400) {
      for (final tp in _chordTexts.values) {
        tp.dispose();
      }
      _chordTexts.clear();
    }
    return _chordTexts.putIfAbsent((c.label, sp, color), () {
      final big = TextStyle(color: color, fontSize: sp * 1.75, fontWeight: FontWeight.w600, height: 1.0);
      final small = big.copyWith(fontSize: sp * 1.35, fontWeight: FontWeight.w500);
      return TextPainter(
        text: TextSpan(children: [
          if (c.noChord)
            TextSpan(text: 'N.C.', style: small)
          else ...[
            TextSpan(text: c.root!.name, style: big),
            if (c.suffix.isNotEmpty) TextSpan(text: c.suffix, style: small),
            if (c.bass != null) TextSpan(text: '/${c.bass!.name}', style: big),
          ],
        ]),
        textDirection: TextDirection.ltr,
      )..layout();
    });
  }

  void _loopShading() {
    final loop = p.loop;
    if (loop == null) return;
    final (a, b) = loop;
    if (b < line.first || a > line.last) return;
    final from = a <= line.first ? line.headerWidth : line.measureAt(a).x;
    final to = b >= line.last ? line.width : line.measureAt(b).right;
    final rect = Rect.fromLTRB(X(from), Y(systemTop - 1.5), X(to), Y(systemBottom + 1.5));
    canvas.drawRect(rect, Paint()..color = p.style.loopTint);
    final marker = Paint()
      ..color = p.style.loopMarker
      ..strokeWidth = sp * 0.4;
    if (a >= line.first) canvas.drawLine(Offset(X(from), rect.top), Offset(X(from), rect.bottom), marker);
    if (b <= line.last) canvas.drawLine(Offset(X(to), rect.top), Offset(X(to), rect.bottom), marker);
  }

  void _staves() {
    for (var s = 0; s < score.staffCount; s++) {
      for (var i = 0; i < 5; i++) {
        final y = Y(staffTopY(s) + i);
        canvas.drawLine(Offset(X(0), y), Offset(X(line.width), y), thin);
      }
    }
    canvas.drawLine(Offset(X(0), Y(systemTop)), Offset(X(0), Y(systemBottom)), thin);
    if (line.first == 0) {
      final x = X(line.headerWidth); // end of the empty lead-in bar
      canvas.drawLine(Offset(x, Y(systemTop)), Offset(x, Y(systemBottom)), thin);
    }
    if (score.staffCount == 2) {
      p.glyphs.paint(canvas, G.brace, Offset(X(-1.3), Y(systemBottom)), (systemBottom - systemTop) * sp, ink);
    }
  }

  void _header() {
    final m = line.measures.first.measure;
    for (var s = 0; s < score.staffCount; s++) {
      _clef(s, score.clefAt(s, m.start), 0.8, 1.0);
    }
    var x = 4.0;
    x += _keySig(m.fifths, x, m.start);
    if (line.showTime) _timeSig(m, x + 0.3);
    // Measure number above the first bar (not for bar 1).
    if (line.first > 0) {
      final tp = TextPainter(
        text: TextSpan(text: m.number, style: TextStyle(color: ink.withValues(alpha: 0.6), fontSize: sp * 1.3)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(X(0), Y(systemTop - 2.6)));
    }
  }

  void _clef(int staff, Clef clef, double x, double scale) {
    final glyph = switch (clef.sign) { ClefSign.g => G.gClef, ClefSign.f => G.fClef, ClefSign.c => G.cClef };
    p.glyphs.paint(canvas, glyph, Offset(X(x), Y(staffTopY(staff) + 5 - clef.line)), fs * scale, ink);
  }

  /// Draws a key signature on every staff; returns its width.
  double _keySig(int fifths, double x, int tick, {bool cancel = false}) {
    if (fifths == 0) return 0;
    const sharpsTreble = [45, 42, 46, 43, 40, 44, 41]; // F5 C5 G5 D5 A4 E5 B4
    const flatsTreble = [41, 44, 40, 43, 39, 42, 38]; // B4 E5 A4 D5 G4 C5 F4
    for (var s = 0; s < score.staffCount; s++) {
      final clef = score.clefAt(s, tick);
      final shift = switch (clef.sign) {
        ClefSign.g => clef.bottomLine - 37,
        ClefSign.f => clef.bottomLine - 25 - 14,
        ClefSign.c => clef.bottomLine - 31 - 7,
      };
      final positions = fifths > 0 ? sharpsTreble : flatsTreble;
      for (var i = 0; i < fifths.abs() && i < 7; i++) {
        final y = yFor(positions[i] + shift, s, tick);
        p.glyphs.paint(canvas, cancel ? G.natural : fifths > 0 ? G.sharp : G.flat, Offset(X(x + i * 1.0), Y(y)), fs, ink);
      }
    }
    return fifths.abs() * 1.0 + 0.6;
  }

  void _timeSig(Measure m, double x) {
    for (var s = 0; s < score.staffCount; s++) {
      final top = staffTopY(s);
      final beats = G.timeSigDigits(m.beats), type = G.timeSigDigits(m.beatType);
      final w = math.max(p.glyphs.get(beats, fs, ink).width, p.glyphs.get(type, fs, ink).width) / sp;
      p.glyphs.paint(canvas, beats, Offset(X(x + w / 2), Y(top + 1)), fs, ink, center: true);
      p.glyphs.paint(canvas, type, Offset(X(x + w / 2), Y(top + 3)), fs, ink, center: true);
    }
  }

  void _measureFurniture(LaidOutMeasure lm) {
    final m = lm.measure;
    final isFinal = m.index == score.measures.length - 1;
    final xr = X(lm.right);
    if (isFinal) {
      canvas.drawLine(Offset(xr - sp * 0.7, Y(systemTop)), Offset(xr - sp * 0.7, Y(systemBottom)), thin);
      canvas.drawRect(Rect.fromLTRB(xr - sp * 0.4, Y(systemTop), xr, Y(systemBottom)), Paint()..color = ink);
    } else {
      canvas.drawLine(Offset(xr, Y(systemTop)), Offset(xr, Y(systemBottom)), thin);
    }
    if (m.index == line.first || m.index == 0) return;
    // Clef / key / time changes at the start of a measure within the line.
    final prev = score.measures[m.index - 1];
    var x = lm.x + 0.4;
    final clefStaves = ScoreLayout.clefChangesAt(score, m);
    for (final s in clefStaves) {
      _clef(s, score.clefAt(s, m.start), lm.x - 0.2, 0.75);
    }
    if (clefStaves.isNotEmpty) x += 2.4;
    if (m.fifths != prev.fifths) {
      // Cancel old accidentals with naturals if the new key has none.
      x += (m.fifths == 0 ? _keySig(prev.fifths, x, m.start, cancel: true) : _keySig(m.fifths, x, m.start)) + 0.6;
    }
    if (m.showTime) _timeSig(m, x);
  }

  // --- Notes ---------------------------------------------------------------

  void _prepareChord(_Chord c) {
    final n = c.n;
    final headX = line.measureAt(n.measure).onsetX[n.onset]!;
    c.up = (n.stem ?? StemDir.up) == StemDir.up;
    final ys = c.notes.map((x) => yFor(x.pitch.diatonic, x.staff, x.onset)).toList();
    final top = ys.reduce(math.min), bottom = ys.reduce(math.max);
    c.nearY = c.up ? top : bottom; // note closest to the stem tip
    c.farY = c.up ? bottom : top;
    const stemW = 0.12;
    c.stemX = c.up ? headX + ScoreLayout.headWidth - stemW / 2 : headX + stemW / 2;
    final len = 3.5 + (n.value.beams > 2 ? (n.value.beams - 2) * 0.75 : 0);
    c.tipY = c.up ? math.min(c.nearY - len, systemCenterFor(n.staff)) : math.max(c.nearY + len, systemCenterFor(n.staff));
    final colors = c.notes.map(p.colorFor).toSet();
    c.color = colors.length == 1 ? colors.first : ink;
  }

  /// Stems reach at least the middle line when notes are far outside the staff.
  double systemCenterFor(int staff) => staffTopY(staff) + 2;

  void _beams(List<_Chord> chords) {
    final lanes = <(int, int), List<_Chord>>{};
    for (final c in chords) {
      if (c.n.beams.isNotEmpty && c.n.value.beams > 0) (lanes[(c.n.staff, c.n.voice)] ??= []).add(c);
    }
    for (final lane in lanes.values) {
      var group = <_Chord>[];
      for (final c in lane) {
        final t = c.n.beams.first;
        if (t == BeamType.begin) group = [c];
        if (t == BeamType.continued || t == BeamType.end) group.add(c);
        if (t == BeamType.end && group.length >= 2 && group.first.n.beams.first == BeamType.begin) {
          _drawBeamGroup(group);
          group = [];
        }
      }
    }
  }

  void _drawBeamGroup(List<_Chord> g) {
    final up = g.first.up;
    for (final c in g) {
      c.beamed = true;
      if (c.up != up) {
        c.up = up;
        final ys = c.notes.map((x) => yFor(x.pitch.diatonic, x.staff, x.onset));
        c.nearY = up ? ys.reduce(math.min) : ys.reduce(math.max);
        c.farY = up ? ys.reduce(math.max) : ys.reduce(math.min);
        final headX = line.measureAt(c.n.measure).onsetX[c.n.onset]!;
        c.stemX = up ? headX + ScoreLayout.headWidth - 0.06 : headX + 0.06;
      }
    }
    final x1 = g.first.stemX, x2 = g.last.stemX;
    var slope = x2 == x1 ? 0.0 : (g.last.nearY - g.first.nearY) / (x2 - x1);
    slope = slope.clamp(-0.18, 0.18);
    double beamY(double x, double offset) => g.first.nearY + offset + slope * (x - x1);
    // Shift the beam so every stem is at least 3 spaces long.
    var offset = up ? -3.5 : 3.5;
    for (final c in g) {
      final y = beamY(c.stemX, offset);
      if (up && y > c.nearY - 3.0) offset -= y - (c.nearY - 3.0);
      if (!up && y < c.nearY + 3.0) offset += (c.nearY + 3.0) - y;
    }
    for (final c in g) {
      c.tipY = beamY(c.stemX, offset);
    }
    final paint = Paint()..color = g.every((c) => c.color == g.first.color) ? g.first.color : ink;
    const thick = 0.5, gap = 0.75;
    void bar(double xa, double xb, int level) {
      final d = (up ? 1 : -1) * level * gap;
      final ya = beamY(xa, offset) + d, yb = beamY(xb, offset) + d;
      final t = up ? thick : -thick;
      canvas.drawPath(
        Path()
          ..moveTo(X(xa), Y(ya))
          ..lineTo(X(xb), Y(yb))
          ..lineTo(X(xb), Y(yb + t))
          ..lineTo(X(xa), Y(ya + t))
          ..close(),
        paint,
      );
    }

    bar(x1, x2, 0);
    final maxLevel = g.map((c) => c.n.beams.length).reduce(math.max);
    for (var level = 1; level < maxLevel; level++) {
      double? start;
      for (var i = 0; i < g.length; i++) {
        final c = g[i];
        if (c.n.beams.length <= level) {
          start = null;
          continue;
        }
        switch (c.n.beams[level]) {
          case BeamType.begin:
            start = c.stemX;
          case BeamType.continued:
            start ??= c.stemX;
          case BeamType.end:
            if (start != null) bar(start, c.stemX, level);
            start = null;
          case BeamType.forwardHook:
            bar(c.stemX, c.stemX + 1.1, level);
          case BeamType.backwardHook:
            bar(c.stemX - 1.1, c.stemX, level);
        }
      }
    }
  }

  void _drawChord(_Chord c) {
    final n = c.n;
    final headX0 = line.measureAt(n.measure).onsetX[n.onset]!;
    const headW = ScoreLayout.headWidth;
    final head = switch (n.value) {
      NoteValue.breve => G.noteheadDoubleWhole,
      NoteValue.whole => G.noteheadWhole,
      NoteValue.half => G.noteheadHalf,
      _ => G.noteheadBlack,
    };

    // Notehead columns: seconds are displaced away from the stem side.
    final ordered = c.up ? c.notes : c.notes.reversed.toList();
    final tops = <int>[];
    final col = <ScoreNote, int>{};
    for (final x in ordered) {
      final d = x.pitch.diatonic;
      var k = tops.indexWhere((t) => (d - t).abs() >= 2);
      if (k < 0) {
        tops.add(d);
        k = tops.length - 1;
      } else {
        tops[k] = d;
      }
      col[x] = k;
    }
    double headXOf(ScoreNote x) => headX0 + (c.up ? 1 : -1) * col[x]! * headW;

    // Ledger lines.
    final clef = score.clefAt(n.staff, n.onset);
    final bottomLine = clef.bottomLine, topLine = bottomLine + 8;
    final minX = c.notes.map(headXOf).reduce(math.min) - 0.35;
    final maxX = c.notes.map(headXOf).reduce(math.max) + headW + 0.35;
    final hi = c.notes.last.pitch.diatonic, lo = c.notes.first.pitch.diatonic;
    for (var d = topLine + 2; d <= hi; d += 2) {
      final y = Y(yFor(d, n.staff, n.onset));
      canvas.drawLine(Offset(X(minX), y), Offset(X(maxX), y), thin);
    }
    for (var d = bottomLine - 2; d >= lo; d -= 2) {
      final y = Y(yFor(d, n.staff, n.onset));
      canvas.drawLine(Offset(X(minX), y), Offset(X(maxX), y), thin);
    }

    // Stem and flag.
    if (n.value.quarters < 4) {
      final stem = Paint()
        ..color = c.color
        ..strokeWidth = sp * 0.12;
      canvas.drawLine(Offset(X(c.stemX), Y(c.farY)), Offset(X(c.stemX), Y(c.tipY)), stem);
      if (!c.beamed && n.value.beams > 0) {
        final flags = c.up ? G.flagsUp : G.flagsDown;
        p.glyphs.paint(canvas, flags[math.min(n.value.beams, 4) - 1], Offset(X(c.stemX - 0.06), Y(c.tipY)), fs, c.color);
      }
    }

    // Heads, accidentals, dots.
    final accCols = <List<int>>[];
    final leftEdge = c.notes.map(headXOf).reduce(math.min);
    final rightEdge = c.notes.map(headXOf).reduce(math.max) + headW;
    for (final x in c.notes.reversed) {
      final y = yFor(x.pitch.diatonic, x.staff, x.onset);
      final color = p.colorFor(x);
      p.glyphs.paint(canvas, head, Offset(X(headXOf(x)), Y(y)), fs, color);
      final acc = x.accidental;
      if (acc != null) {
        final d = x.pitch.diatonic;
        var k = accCols.indexWhere((cl) => cl.every((o) => (o - d).abs() >= 6));
        if (k < 0) {
          accCols.add([]);
          k = accCols.length - 1;
        }
        accCols[k].add(d);
        final glyph = switch (acc) {
          Accidental.sharp => G.sharp,
          Accidental.flat => G.flat,
          Accidental.natural => G.natural,
          Accidental.doubleSharp => G.doubleSharp,
          Accidental.doubleFlat => G.doubleFlat,
        };
        p.glyphs.paint(canvas, glyph, Offset(X(leftEdge - 1.15 - k * 1.1), Y(y)), fs, color);
      }
      for (var dot = 0; dot < x.dots; dot++) {
        final onLine = (x.pitch.diatonic - bottomLine).isEven;
        p.glyphs.paint(canvas, G.augmentationDot, Offset(X(rightEdge + 0.35 + dot * 0.6), Y(y - (onLine ? 0.5 : 0))), fs, color);
      }
    }
  }

  void _rests() {
    final voicesPerStaff = <(int, int), Set<int>>{};
    for (final n in score.notes) {
      if (n.measure >= line.first && n.measure <= line.last) (voicesPerStaff[(n.measure, n.staff)] ??= {}).add(n.voice);
    }
    for (final r in score.rests) {
      if (r.measure < line.first || r.measure > line.last) continue;
      final lm = line.measureAt(r.measure);
      final voices = {...?voicesPerStaff[(r.measure, r.staff)], r.voice}.toList()..sort();
      final shift = voices.length > 1 ? (r.voice == voices.first ? -2.0 : 2.0) : 0.0;
      final top = staffTopY(r.staff);
      final glyph = r.wholeMeasure
          ? G.restWhole
          : switch (r.value) {
              NoteValue.breve || NoteValue.whole => G.restWhole,
              NoteValue.half => G.restHalf,
              NoteValue.quarter => G.restQuarter,
              NoteValue.eighth => G.rest8th,
              NoteValue.sixteenth => G.rest16th,
              NoteValue.thirtySecond => G.rest32nd,
              NoteValue.sixtyFourth => G.rest64th,
            };
      var y = (glyph == G.restWhole ? top + 1 : top + 2) + shift;
      if (r.displayStep != null) {
        y = yFor(r.displayStep!, r.staff, r.onset) + (glyph == G.restWhole ? -1 : 0);
      }
      final x = r.wholeMeasure ? lm.x + lm.width / 2 - 0.7 : lm.onsetX[r.onset] ?? lm.x + 1;
      final color = ink.withValues(alpha: 0.85);
      final w = p.glyphs.paint(canvas, glyph, Offset(X(x), Y(y)), fs, color) / sp;
      for (var dot = 0; dot < r.dots; dot++) {
        p.glyphs.paint(canvas, G.augmentationDot, Offset(X(x + w + 0.3 + dot * 0.6), Y(top + 1.5 + shift)), fs, color);
      }
    }
  }

  void _ties(Iterable<ScoreNote> notes) {
    final tieTo = <int, ScoreNote>{};
    for (final n in score.notes) {
      final from = n.tiedFrom;
      if (from != null) tieTo[from.id] = n;
    }
    for (final n in notes) {
      final to = tieTo[n.id];
      final up = (n.stem ?? StemDir.up) == StemDir.down; // curve away from the stem
      final y = yFor(n.pitch.diatonic, n.staff, n.onset) + (up ? -0.6 : 0.6);
      final x0 = line.measureAt(n.measure).onsetX[n.onset]! + ScoreLayout.headWidth + 0.15;
      final x1 = to == null
          ? null
          : to.measure <= line.last
              ? line.measureAt(to.measure).onsetX[to.onset]! - 0.15
              : line.width;
      if (x1 != null) _tieArc(x0, x1, y, up, p.colorFor(n));
      // Continuation arriving from the previous line.
      final from = n.tiedFrom;
      if (from != null && from.measure < line.first) {
        _tieArc(line.headerWidth, line.measureAt(n.measure).onsetX[n.onset]! - 0.15, y, up, p.colorFor(n));
      }
    }
  }

  void _tieArc(double x0, double x1, double y, bool up, Color color) {
    final dir = up ? -1.0 : 1.0;
    final h = math.min(1.0, 0.25 + (x1 - x0) * 0.08);
    final mid = (x0 + x1) / 2;
    canvas.drawPath(
      Path()
        ..moveTo(X(x0), Y(y))
        ..quadraticBezierTo(X(mid), Y(y + dir * h * 2), X(x1), Y(y))
        ..quadraticBezierTo(X(mid), Y(y + dir * (h * 2 - 0.35)), X(x0), Y(y))
        ..close(),
      Paint()..color = color,
    );
  }

  /// Note names for tapped notes: above the upper staff, below the lower one.
  void paintLabels(double viewHeight) {
    final groups = <(int, int), List<ScoreNote>>{};
    for (final n in score.notes) {
      if (n.measure < line.first || n.measure > line.last || !p.labelled.contains(n.id)) continue;
      (groups[(n.staff, n.onset)] ??= []).add(n);
    }
    for (final MapEntry(key: (staff, onset), value: ns) in groups.entries) {
      // High to low; on a shared key the struck note (which has the finger) first.
      ns.sort((a, b) => a.midi != b.midi ? b.midi - a.midi : (a.tiedFrom == null ? 0 : 1) - (b.tiedFrom == null ? 0 : 1));
      final seen = <int>{};
      final rows = [for (final n in ns) if (seen.add(n.midi)) n];
      TextPainter column(String text, Color color, FontWeight weight) => TextPainter(
            text: TextSpan(text: text, style: TextStyle(color: color, fontSize: sp * 1.25, fontWeight: weight, height: 1.1)),
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
          )..layout();
      final tp = column(rows.map((n) => n.pitch.name).join('\n'), p.style.labelInk, FontWeight.w600);
      // Finger beside each name; blank for a tie continuation.
      final fingers = [for (final n in rows) p.fingers[n.id]?.toString() ?? ''];
      final fp = fingers.every((f) => f.isEmpty) ? null : column(fingers.join('\n'), p.style.labelAccent, FontWeight.w700);
      final gap = fp == null ? 0.0 : sp * 0.5;
      final pad = sp * 0.3;
      final w = tp.width + gap + (fp?.width ?? 0) + 2 * pad, h = tp.height + 2 * pad;
      final cx = X(line.measureAt(ns.first.measure).onsetX[onset]! + ScoreLayout.headWidth / 2);
      final ys = ns.map((n) => yFor(n.pitch.diatonic, staff, onset));
      final below = score.staffCount == 2 && staff == 1;
      final under = Y(math.max(ys.reduce(math.max), staffTopY(staff) + 4) + 1.2);
      final over = Y(math.min(ys.reduce(math.min), staffTopY(staff)) - 1.2) - h;
      // Use the other side if the preferred one is cut off.
      final top = below ? (under + h > viewHeight ? over : under) : (over < 0 ? under : over);
      final rect = Rect.fromLTWH(cx - w / 2, top, w, h);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(sp * 0.4)), Paint()..color = p.style.labelBg);
      tp.paint(canvas, Offset(rect.left + pad, rect.top + pad));
      fp?.paint(canvas, Offset(rect.left + pad + tp.width + gap, rect.top + pad));
    }
  }

  static final _digits = <(int, double, Color), TextPainter>{}; // finger, font size, colour

  TextPainter _digit(int finger, double size, Color color) {
    if (_digits.length > 40) {
      // Sizes and colours change rarely.
      for (final tp in _digits.values) {
        tp.dispose();
      }
      _digits.clear();
    }
    return _digits.putIfAbsent(
      (finger, size, color),
      () => TextPainter(
        text: TextSpan(text: '$finger', style: TextStyle(color: color, fontSize: size, fontWeight: FontWeight.w700, height: 1.0)),
        textDirection: TextDirection.ltr,
      )..layout(),
    );
  }

  /// Suggested finger numbers: above the upper staff's notes, below the lower
  /// staff's, one per key with the highest key's finger on top.
  void paintFingering() {
    final groups = <(int, int), List<ScoreNote>>{};
    for (final n in score.notes) {
      if (n.measure < line.first || n.measure > line.last) continue;
      if (n.tiedFrom != null || !p.fingers.containsKey(n.id) || p.labelled.contains(n.id) || !p.fingerVisible(n)) continue;
      (groups[(n.staff, n.onset)] ??= []).add(n);
    }
    if (groups.isEmpty) return;
    final chordsAt = <(int, int), List<_Chord>>{};
    for (final c in chords) {
      (chordsAt[(c.n.staff, c.n.onset)] ??= []).add(c);
    }
    final color = ink.withValues(alpha: 0.85);
    for (final MapEntry(key: (staff, onset), value: ns) in groups.entries) {
      ns.sort((a, b) => b.midi - a.midi);
      final seen = <int>{};
      final digits = [for (final n in ns) if (seen.add(n.midi)) p.fingers[n.id]!];
      final k = digits.length;
      // Digit spacing and half height in spaces; smaller for big chords.
      final (pitch, half, size) = k >= 3 ? (0.95, 0.5, sp * 1.05) : (1.15, 0.6, sp * 1.3);
      final below = score.staffCount == 2 && staff == 1;
      final dir = below ? 1.0 : -1.0; // away from the staff
      final ys = ns.map((n) => yFor(n.pitch.diatonic, staff, onset));
      final top = staffTopY(staff);
      final headSide = below ? ys.reduce(math.max) + 1.2 : ys.reduce(math.min) - 1.2;
      // Nearest digit's centre: clear of the head and off the staff lines.
      var near = below ? math.max(headSide, top + 4 + 1.0) : math.min(headSide, top - 1.0);
      // Stems on the digits' side, and beams the stack would run into.
      final stemmed = (chordsAt[(staff, onset)] ?? const <_Chord>[]).where((c) => c.n.value.quarters < 4 && c.up != below);
      for (final c in stemmed.where((c) => c.beamed)) {
        final inner = c.tipY - dir * (0.5 + (c.n.beams.length - 1) * 0.75); // beam edge nearest the notes
        final stackNear = near - dir * half, stackFar = near + dir * ((k - 1) * pitch + half);
        final overlaps = below ? stackFar > inner - 0.2 && stackNear < c.tipY + 0.2 : stackFar < inner + 0.2 && stackNear > c.tipY - 0.2;
        if (overlaps) near = c.tipY + dir * 0.9;
      }
      // Keep the stack inside this system's margin, even if it then sits on the
      // staff or the beam: the playing line is at the very top of the view,
      // and the neighbouring system's fingers are just past the margin.
      final reach = (k - 1) * pitch + half;
      near = below ? math.min(near, p.layout.systemHeight - reach) : math.max(near, reach);
      final nudge = stemmed.isEmpty ? 0.0 : (below ? 0.15 : -0.15);
      final cx = X(line.measureAt(ns.first.measure).onsetX[onset]! + ScoreLayout.headWidth / 2 + nudge);
      for (var i = 0; i < k; i++) {
        // Highest key on top: above the staff it is the farthest digit.
        final y = below ? near + i * pitch : near - (k - 1 - i) * pitch;
        final tp = _digit(digits[i], size, color);
        tp.paint(canvas, Offset(cx - tp.width / 2, Y(y) - tp.height / 2));
      }
    }
  }

  void _wrongNotes() {
    final paint = Paint()..color = p.style.wrong;
    for (final w in p.wrongNotes) {
      if (w.tick < line.startTick || w.tick >= line.endTick) continue;
      final staff = score.staffCount == 2 && w.midi < pitch.middleC ? 1 : 0;
      final d = pitch.diatonicStep(w.midi);
      final x = line.xForTick(w.tick);
      final y = yFor(d, staff, w.tick.floor());
      canvas.drawCircle(Offset(X(x), Y(y)), sp * 0.6, paint);
      if (pitch.isBlackKey(w.midi)) {
        p.glyphs.paint(canvas, G.sharp, Offset(X(x - 1.9), Y(y)), fs * 0.8, p.style.wrong);
      }
    }
  }
}

/// Draws the moving playhead over the score.
class CursorPainter extends CustomPainter {
  CursorPainter({required this.layout, required this.sp, required this.tick, required this.linePos, required this.color, required this.repaint})
      : super(repaint: repaint);

  final ScoreLayout layout;
  final double sp;
  final double Function() tick;
  final double Function() linePos;
  final Color color;
  final Listenable repaint;

  /// Where the cursor for [t] sits on screen.
  static Rect rectFor(ScoreLayout layout, double sp, double t, double linePos) {
    final li = layout.lineForTick(math.max(0, t));
    final line = layout.lines[li];
    final step = (layout.systemHeight + ScorePainter.lineGap) * sp;
    final y0 = (li - linePos) * step;
    final x = (ScorePainter.leftMargin + line.xForTick(t)) * sp;
    final top = y0 + (layout.staffTop(0) - 1.5) * sp;
    final bottom = y0 + (layout.staffTop(layout.score.staffCount - 1) + 5.5) * sp;
    return Rect.fromLTRB(x - sp * 0.3, top, x + sp * 0.3, bottom);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (layout.lines.isEmpty) return;
    final rect = RRect.fromRectAndRadius(rectFor(layout, sp, tick(), linePos()), Radius.circular(sp * 0.3));
    canvas.drawRRect(rect, Paint()..color = color);
  }

  @override
  bool shouldRepaint(CursorPainter old) => old.layout != layout || old.sp != sp || old.color != color;
}
