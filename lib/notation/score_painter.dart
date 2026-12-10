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

/// A key the player pressed that wasn't expected: drawn as a red dot that
/// fades after a moment so it doesn't hide the music.
class WrongNote {
  const WrongNote(this.tick, this.midi, [this.at = 0]);
  final double tick;
  final int midi;
  final int at; // session clock (microseconds) when it was played

  static const holdMicros = 200000, fadeMicros = 300000;
  static const fadeTotal = Duration(microseconds: holdMicros + fadeMicros);

  /// Full strength for 0.2 s, then fades to 20% over 0.3 s.
  double opacityAt(int now) => 1 - 0.8 * ((now - at - holdMicros) / fadeMicros).clamp(0.0, 1.0);
}

/// Visual style and practice state the painter needs.
class ScoreStyle {
  const ScoreStyle({
    required this.ink,
    required this.loopTint,
    required this.loopMarker,
    required this.labelBg,
    required this.labelInk,
    required this.labelAccent,
  });
  final Color ink, loopTint, loopMarker, labelBg, labelInk;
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
    this.below = 0,
  });

  static bool _always(ScoreNote _) => true;

  final ScoreLayout layout;
  final double sp;
  final double linePos;
  final ScoreStyle style;
  final Color Function(ScoreNote) colorFor;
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

  /// Pixels to paint past the bottom of the view, for the view to slide the
  /// painted score up into while it scrolls.
  final double below;

  static const double leftMargin = 1.8; // spaces, room for the brace
  @override
  void paint(Canvas canvas, Size size) {
    final first = linePos.floor();
    final top = layout.offsetOf(linePos);
    final systems = <_SystemPainter>[];
    for (var li = math.max(0, first); li < layout.lines.length; li++) {
      final y = (layout.lines[li].y - top) * sp;
      if (y > size.height + below) break;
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
      old.below != below ||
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

  double staffTopY(int staff) => line.staffTop(staff);
  double get systemTop => staffTopY(0);
  double get systemBottom => staffTopY(score.staffCount - 1) + 4;

  /// Staff-space y of a diatonic step on [staff] at [tick].
  double yFor(int diatonic, int staff, int tick) => p.layout.yFor(line, diatonic, staff, tick);

  List<_Chord> chords = const []; // set by [paint], with stems and beams resolved
  final octaveLines = <(double x0, double x1, double top, double bottom)>[]; // drawn 8va text and lines

  void paint() {
    _loopShading();
    _staves();
    _header();
    for (final lm in line.measures) {
      _measureFurniture(lm);
    }
    final notes = score.notes.where((n) => n.measure >= line.first && n.measure <= line.last);
    chords = chordsOf(notes).values.map((ns) => _Chord(ns..sort((a, b) => a.written.diatonic - b.written.diatonic))).toList()
      ..sort((a, b) => a.n.onset - b.n.onset);
    for (final c in chords) {
      _prepareChord(c);
    }
    _beams(chords);
    for (final c in chords) {
      _drawChord(c);
    }
    _midMeasureClefs();
    _rests();
    _ties(notes);
    _slurs();
    _tuplets();
    _graces();
    _octaveLines();
    _pedals();
    _markers();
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
        final headTop = ch.notes.map((n) => yFor(n.written.diatonic, 0, n.onset)).reduce(math.min) - 0.6;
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

  /// The prepared chord a note belongs to (in this line).
  late final Map<(int, int, int), _Chord> _chordAt = {for (final c in chords) (c.n.staff, c.n.voice, c.n.onset): c};
  _Chord? chordOf(ScoreNote n) => _chordAt[(n.staff, n.voice, n.onset)];

  double headX(ScoreNote n) => line.measureAt(n.measure).onsetX[n.onset]!;

  /// Highest (smallest y) point of a chord including an up stem, and lowest.
  double chordTop(_Chord c) => math.min(yFor(c.notes.last.written.diatonic, c.n.staff, c.n.onset),
      c.up && c.n.value.quarters < 4 ? c.tipY : double.infinity);
  double chordBottom(_Chord c) => math.max(yFor(c.notes.first.written.diatonic, c.n.staff, c.n.onset),
      !c.up && c.n.value.quarters < 4 ? c.tipY : double.negativeInfinity);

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
    final symbol = switch (m.timeSymbol) {
      'common' when m.beats == 4 && m.beatType == 4 => G.timeSigCommon,
      'cut' when m.beats == 2 && m.beatType == 2 => G.timeSigCut,
      _ => null,
    };
    for (var s = 0; s < score.staffCount; s++) {
      final top = staffTopY(s);
      if (symbol != null) {
        p.glyphs.paint(canvas, symbol, Offset(X(x), Y(top + 2)), fs, ink);
        continue;
      }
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
    final ys = c.notes.map((x) => yFor(x.written.diatonic, x.staff, x.onset)).toList();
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
        final ys = c.notes.map((x) => yFor(x.written.diatonic, x.staff, x.onset));
        c.nearY = up ? ys.reduce(math.min) : ys.reduce(math.max);
        c.farY = up ? ys.reduce(math.max) : ys.reduce(math.min);
        final headX = line.measureAt(c.n.measure).onsetX[c.n.onset]!;
        c.stemX = up ? headX + ScoreLayout.headWidth - 0.06 : headX + 0.06;
      }
    }
    final x1 = g.first.stemX, x2 = g.last.stemX;
    final (slope, offset) = ScoreLayout.beamLine([for (final c in g) c.nearY], [for (final c in g) c.stemX], up);
    double beamY(double x, double offset) => g.first.nearY + offset + slope * (x - x1);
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
      final d = x.written.diatonic;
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
    final hi = c.notes.last.written.diatonic, lo = c.notes.first.written.diatonic;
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
      final y = yFor(x.written.diatonic, x.staff, x.onset);
      final color = p.colorFor(x);
      p.glyphs.paint(canvas, head, Offset(X(headXOf(x)), Y(y)), fs, color);
      final acc = x.accidental;
      if (acc != null) {
        final d = x.written.diatonic;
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
        final onLine = (x.written.diatonic - bottomLine).isEven;
        p.glyphs.paint(canvas, G.augmentationDot, Offset(X(rightEdge + 0.35 + dot * 0.6), Y(y - (onLine ? 0.5 : 0))), fs, color);
      }
    }
    final marks = {for (final x in c.notes) ...x.marks};
    if (marks.isNotEmpty) _chordMarks(c, marks, headX0, leftEdge);
  }

  /// Articulations by the noteheads (away from the stem), fermatas and
  /// ornaments above, an arpeggio line to the left and tremolo strokes.
  void _chordMarks(_Chord c, Set<NoteMark> marks, double headX0, double leftEdge) {
    final n = c.n;
    final cx = headX0 + ScoreLayout.headWidth / 2;
    final top = staffTopY(n.staff);
    final hasStem = n.value.quarters < 4;
    final headTop = yFor(c.notes.last.written.diatonic, n.staff, n.onset);
    final headBottom = yFor(c.notes.first.written.diatonic, n.staff, n.onset);

    // Near the heads, on the side away from the stem.
    final below = hasStem ? c.up : n.staff == 1;
    final dir = below ? 1.0 : -1.0;
    var y = (below ? headBottom : headTop) + dir * 1.1;
    for (final (mark, above, under) in const [
      (NoteMark.staccato, G.staccatoAbove, G.staccatoBelow),
      (NoteMark.staccatissimo, G.staccatissimoAbove, G.staccatissimoBelow),
      (NoteMark.tenuto, G.tenutoAbove, G.tenutoBelow),
      (NoteMark.accent, G.accentAbove, G.accentBelow),
      (NoteMark.strongAccent, G.marcatoAbove, G.marcatoBelow),
    ]) {
      if (!marks.contains(mark)) continue;
      // Keep inside-staff marks in a space, not on a line.
      if (y > top - 0.1 && y < top + 4.1 && ((y - top) * 2).round().isEven) y += dir * 0.5;
      final tp = p.glyphs.get(below ? under : above, fs, c.color);
      final h = tp.height / sp;
      // Glyph origin is its baseline: marks above sit on it, marks below hang from it.
      p.glyphs.paint(canvas, below ? under : above, Offset(X(cx), Y(below ? y - h * 0.15 : y + h * 0.15)), fs, c.color, center: true);
      y += dir * math.max(1.0, h + 0.4);
    }

    // Fermatas and ornaments above the chord (an inverted fermata below).
    var yAbove = math.min(top - 1.0, chordTop(c) - 1.0);
    for (final (mark, glyph) in const [
      (NoteMark.trill, G.trill),
      (NoteMark.mordent, G.mordent),
      (NoteMark.invertedMordent, G.shortTrill),
      (NoteMark.turn, G.turn),
      (NoteMark.fermata, G.fermataAbove),
    ]) {
      if (!marks.contains(mark)) continue;
      if (!below) yAbove = math.min(yAbove, y - 0.2);
      p.glyphs.paint(canvas, glyph, Offset(X(cx), Y(yAbove)), fs, c.color, center: true);
      yAbove -= p.glyphs.get(glyph, fs, c.color).height / sp * 0.6 + 0.4;
    }
    if (marks.contains(NoteMark.fermataBelow)) {
      final yb = math.max(top + 5.0, chordBottom(c) + 1.0);
      p.glyphs.paint(canvas, G.fermataBelow, Offset(X(cx), Y(yb)), fs, c.color, center: true);
    }

    if (marks.contains(NoteMark.arpeggio)) {
      final pad = p.layout.pads[n.onset];
      final x = headX0 - (pad?.acc ?? 0) - 0.55;
      final path = Path();
      var yy = headTop - 0.6;
      path.moveTo(X(x), Y(yy));
      var side = 1.0;
      while (yy < headBottom + 0.6) {
        yy += 0.35;
        path.lineTo(X(x + side * 0.22), Y(yy));
        side = -side;
      }
      canvas.drawPath(
          path,
          Paint()
            ..color = c.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = sp * 0.13);
    }

    final strokes = marks.contains(NoteMark.tremolo3)
        ? 3
        : marks.contains(NoteMark.tremolo2)
            ? 2
            : marks.contains(NoteMark.tremolo1)
                ? 1
                : 0;
    if (strokes > 0) {
      final sx = hasStem ? c.stemX : cx;
      final mid = hasStem ? (c.nearY + c.tipY) / 2 : headTop - 2.0;
      final paint = Paint()..color = c.color;
      for (var i = 0; i < strokes; i++) {
        final yy = mid + (i - (strokes - 1) / 2) * 0.75;
        canvas.drawPath(
          Path()
            ..moveTo(X(sx - 0.6), Y(yy + 0.3))
            ..lineTo(X(sx + 0.6), Y(yy - 0.3))
            ..lineTo(X(sx + 0.6), Y(yy - 0.3 + 0.4))
            ..lineTo(X(sx - 0.6), Y(yy + 0.3 + 0.4))
            ..close(),
          paint,
        );
      }
    }
  }

  /// Clef changes inside a bar, small, just before the note they apply to.
  void _midMeasureClefs() {
    for (final cc in score.clefChanges) {
      if (cc.tick < line.startTick || cc.tick >= line.endTick) continue;
      final mi = score.measureAt(cc.tick);
      final lm = line.measureAt(mi);
      if (cc.tick == lm.measure.start) continue;
      final next = lm.onsetX.keys.where((t) => t >= cc.tick).fold<int?>(null, (a, t) => a == null || t < a ? t : a);
      final pad = next == null ? null : p.layout.pads[next];
      final x = next == null ? lm.right - 2.2 : lm.onsetX[next]! - pad!.acc - pad.arp - pad.grace - pad.clef + 0.1;
      _clef(cc.staff, cc.clef, x, 0.75);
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
      final y = yFor(n.written.diatonic, n.staff, n.onset) + (up ? -0.6 : 0.6);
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

  // --- Slurs, tuplets, grace notes, octave lines, pedal, navigation ---------

  static final _notesById = Expando<Map<int, ScoreNote>>();

  void _slurs() {
    if (score.slurs.isEmpty) return;
    final byId = _notesById[score] ??= {for (final n in score.notes) n.id: n};
    for (final s in score.slurs) {
      final a = byId[s.from], b = byId[s.to];
      if (a == null || b == null || b.onset <= a.onset) continue;
      if (a.measure > line.last || b.measure < line.first) continue;
      final ca = a.measure >= line.first ? chordOf(a) : null;
      final cb = b.measure <= line.last ? chordOf(b) : null;
      // Over the heads when the stems point down (or disagree), else under.
      final ups = [ca, cb].nonNulls.where((c) => c.n.value.quarters < 4).map((c) => c.up).toSet();
      final above = s.above ?? !(ups.length == 1 && ups.single);
      final dir = above ? -1.0 : 1.0;
      double endY(_Chord c) {
        final stemSide = c.n.value.quarters < 4 && c.up == above;
        if (stemSide) return c.tipY - dir * 0.3;
        return (above ? yFor(c.notes.last.written.diatonic, c.n.staff, c.n.onset) : yFor(c.notes.first.written.diatonic, c.n.staff, c.n.onset)) + dir * 0.9;
      }

      double endX(_Chord c, bool start) {
        final stemSide = c.n.value.quarters < 4 && c.up == above;
        final x = headX(c.n) + ScoreLayout.headWidth / 2;
        return stemSide ? c.stemX + (start ? 0.2 : -0.2) : x;
      }

      var x0 = ca != null ? endX(ca, true) : line.headerWidth;
      var x1 = cb != null ? endX(cb, false) : line.width - 0.5;
      var y0 = ca != null ? endY(ca) : (cb != null ? endY(cb) : staffTopY(a.staff) + 2 + dir * 3);
      var y1 = cb != null ? endY(cb) : y0;
      if (ca == null) y0 = y1;
      if (x1 - x0 < 0.8) x1 = x0 + 0.8;
      // Clear the notes in between.
      var h = (0.5 + (x1 - x0) * 0.06).clamp(0.6, 2.0);
      for (final c in chords) {
        if (c.n.onset <= a.onset || c.n.onset >= b.onset) continue;
        if ((c.n.staff, c.n.voice) != (a.staff, a.voice) && (c.n.staff, c.n.voice) != (b.staff, b.voice)) continue;
        final x = headX(c.n) + ScoreLayout.headWidth / 2;
        if (x <= x0 || x >= x1) continue;
        final base = y0 + (y1 - y0) * (x - x0) / (x1 - x0);
        final extreme = above ? chordTop(c) - 0.6 : chordBottom(c) + 0.6;
        final need = above ? base - extreme : extreme - base;
        if (need > h * 0.85) h = math.min(need / 0.85, 5.0);
      }
      _curve(x0, y0, x1, y1, dir * h, p.colorFor(a), dashed: s.dashed);
    }
  }

  /// A slur-shaped curve bulging by [bulge] (negative = up), thick in the middle.
  void _curve(double x0, double y0, double x1, double y1, double bulge, Color color, {bool dashed = false}) {
    final c = bulge / 0.75; // a cubic with both handles at c peaks at 0.75c
    final xa = x0 + (x1 - x0) * 0.2, xb = x0 + (x1 - x0) * 0.8;
    double baseAt(double x) => y0 + (y1 - y0) * (x - x0) / (x1 - x0);
    if (dashed) {
      final path = Path()
        ..moveTo(X(x0), Y(y0))
        ..cubicTo(X(xa), Y(baseAt(xa) + c), X(xb), Y(baseAt(xb) + c), X(x1), Y(y1));
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = sp * 0.12;
      for (final m in path.computeMetrics()) {
        for (var d = 0.0; d < m.length; d += sp * 0.7) {
          canvas.drawPath(m.extractPath(d, d + sp * 0.35), paint);
        }
      }
      return;
    }
    final thick = 0.2 / 0.75 * (bulge < 0 ? -1 : 1);
    canvas.drawPath(
      Path()
        ..moveTo(X(x0), Y(y0))
        ..cubicTo(X(xa), Y(baseAt(xa) + c), X(xb), Y(baseAt(xb) + c), X(x1), Y(y1))
        ..cubicTo(X(xb), Y(baseAt(xb) + c - thick), X(xa), Y(baseAt(xa) + c - thick), X(x0), Y(y0))
        ..close(),
      Paint()..color = color,
    );
  }

  void _tuplets() {
    for (final t in score.tuplets) {
      if (t.measure < line.first || t.measure > line.last) continue;
      final lm = line.measureAt(t.measure);
      final members = chords.where((c) => c.n.staff == t.staff && c.n.voice == t.voice && c.n.onset >= t.start && c.n.onset <= t.end).toList();
      final xa = lm.onsetX[t.start], xb = lm.onsetX[t.end];
      if (xa == null || xb == null) continue;
      final stemmed = members.where((c) => c.n.value.quarters < 4).toList();
      final above = stemmed.isEmpty ? t.staff == 0 : stemmed.where((c) => c.up).length * 2 >= stemmed.length;
      final beamedTogether = members.length >= 2 && members.every((c) => c.beamed) && members.length == stemmed.length;
      final bracket = t.bracket ?? !beamedTogether;
      if (!bracket && !t.showNumber) continue;
      final top = staffTopY(t.staff);
      var y = above ? top - 1.2 : top + 5.2;
      for (final c in members) {
        y = above ? math.min(y, chordTop(c) - 1.0) : math.max(y, chordBottom(c) + 1.0);
      }
      final x0 = xa - 0.1, x1 = xb + ScoreLayout.headWidth + 0.1;
      final mid = (x0 + x1) / 2;
      var gap = 0.0;
      if (t.showNumber) {
        final digits = G.tupletDigits(t.number);
        final size = fs * 0.85;
        final tp = p.glyphs.get(digits, size, ink);
        gap = tp.width / sp / 2 + 0.3;
        p.glyphs.paint(canvas, digits, Offset(X(mid), Y(y + 0.55)), size, ink, center: true);
      }
      if (bracket) {
        final hook = above ? 0.6 : -0.6;
        final paint = Paint()
          ..color = ink
          ..strokeWidth = math.max(1, sp * 0.1)
          ..style = PaintingStyle.stroke;
        canvas.drawPath(
          Path()
            ..moveTo(X(x0), Y(y + hook))
            ..lineTo(X(x0), Y(y))
            ..lineTo(X(mid - gap), Y(y))
            ..moveTo(X(mid + gap), Y(y))
            ..lineTo(X(x1), Y(y))
            ..lineTo(X(x1), Y(y + hook)),
          paint,
        );
      }
    }
  }

  /// Grace notes: small, stems up, slashed for an acciaccatura, beamed when
  /// there are several, to the left of the note they lead into.
  void _graces() {
    final groups = <(int, int, int), List<GraceNote>>{};
    for (final g in score.graceNotes) {
      // Leading into the next line's first note: drawn there, not here.
      if (g.onset < line.startTick || g.onset > line.endTick || (g.onset == line.endTick && line.last < score.measures.length - 1)) continue;
      (groups[(g.staff, g.voice, g.onset)] ??= []).add(g);
    }
    const scale = ScoreLayout.graceScale;
    final gfs = fs * scale;
    final color = ink;
    final stemPaint = Paint()
      ..color = color
      ..strokeWidth = sp * 0.1;
    for (final MapEntry(key: (staff, _, onset), value: gs) in groups.entries) {
      final mi = math.min(score.measureAt(onset), line.last);
      if (mi < line.first) continue;
      final lm = line.measureAt(mi);
      final pad = p.layout.pads[onset];
      final headX0 = lm.onsetX[onset] ?? lm.right - 0.6;
      final columns = gs.map((g) => g.order).reduce(math.max) + 1;
      final right = headX0 - (pad?.acc ?? 0) - (pad?.arp ?? 0) - 0.35;
      final headW = ScoreLayout.headWidth * scale;
      double colX(int k) => right - (columns - k) * ScoreLayout.graceStep;
      final tips = <(double x, double y)>[];
      var minTip = double.infinity;
      for (var k = 0; k < columns; k++) {
        final col = gs.where((g) => g.order == k).toList();
        if (col.isEmpty) continue;
        final ys = col.map((g) => yFor(g.written.diatonic, staff, onset)).toList();
        minTip = math.min(minTip, ys.reduce(math.min) - 2.4);
      }
      final bottomLine = score.clefAt(staff, onset).bottomLine;
      for (var k = 0; k < columns; k++) {
        final col = gs.where((g) => g.order == k).toList();
        if (col.isEmpty) continue;
        final x = colX(k);
        for (final g in col) {
          final d = g.written.diatonic;
          final y = yFor(d, staff, onset);
          p.glyphs.paint(canvas, g.value.quarters >= 2 ? G.noteheadHalf : G.noteheadBlack, Offset(X(x), Y(y)), gfs, color);
          for (var l = bottomLine + 10; l <= d; l += 2) {
            final ly = Y(yFor(l, staff, onset));
            canvas.drawLine(Offset(X(x - 0.25), ly), Offset(X(x + headW + 0.25), ly), thin);
          }
          for (var l = bottomLine - 2; l >= d; l -= 2) {
            final ly = Y(yFor(l, staff, onset));
            canvas.drawLine(Offset(X(x - 0.25), ly), Offset(X(x + headW + 0.25), ly), thin);
          }
          final acc = g.accidental;
          if (acc != null) {
            final glyph = switch (acc) {
              Accidental.sharp => G.sharp,
              Accidental.flat => G.flat,
              Accidental.natural => G.natural,
              Accidental.doubleSharp => G.doubleSharp,
              Accidental.doubleFlat => G.doubleFlat,
            };
            p.glyphs.paint(canvas, glyph, Offset(X(x - 0.75), Y(y)), gfs, color);
          }
        }
        final low = col.map((g) => yFor(g.written.diatonic, staff, onset)).reduce(math.max);
        final sx = x + headW - 0.05;
        final tipY = columns > 1 ? minTip : low - 2.4 - (col.length > 1 ? 0 : 0);
        if (col.first.value.quarters < 4) canvas.drawLine(Offset(X(sx), Y(low)), Offset(X(sx), Y(tipY)), stemPaint);
        tips.add((sx, tipY));
        if (columns == 1 && col.first.value.beams > 0) {
          p.glyphs.paint(canvas, G.flagsUp[math.min(col.first.value.beams, 4) - 1], Offset(X(sx - 0.05), Y(tipY)), gfs, color);
        }
        if (col.first.slash) {
          canvas.drawLine(Offset(X(sx - 0.55), Y(tipY + 1.5)), Offset(X(sx + 0.65), Y(tipY + 0.5)), stemPaint);
        }
      }
      // Beam several grace notes together.
      final levels = gs.map((g) => g.value.beams).reduce(math.min);
      if (tips.length > 1 && levels > 0) {
        final paint = Paint()..color = color;
        for (var l = 0; l < levels; l++) {
          final y = minTip + l * 0.5;
          canvas.drawRect(Rect.fromLTRB(X(tips.first.$1), Y(y), X(tips.last.$1 + 0.05), Y(y + 0.32)), paint);
        }
      }
    }
  }

  /// 8va / 8vb / 15ma lines over notes written away from their sounding octave.
  static final _hasOctaveLines = Expando<bool>();

  void _octaveLines() {
    if (!(_hasOctaveLines[score] ??= score.notes.any((n) => n.octaveShift != 0))) return;
    for (var staff = 0; staff < score.staffCount; staff++) {
      final ns = score.notes.where((n) => n.staff == staff).toList();
      var i = 0;
      while (i < ns.length) {
        final shift = ns[i].octaveShift;
        if (shift == 0) {
          i++;
          continue;
        }
        var j = i;
        while (j + 1 < ns.length && ns[j + 1].octaveShift == shift) {
          j++;
        }
        final a = ns[i], b = ns[j];
        i = j + 1;
        if (b.measure < line.first || a.measure > line.last) continue;
        final inLine = ns.sublist(ns.indexOf(a), j + 1).where((n) => n.measure >= line.first && n.measure <= line.last).toList();
        if (inLine.isEmpty) continue; // the line falls inside the 8va but this staff only rests
        final first = inLine.first, last = inLine.last;
        final x0 = first == a ? headX(first) - 0.3 : line.headerWidth + 0.2;
        final continues = last != b;
        final x1 = continues ? line.width - 0.2 : headX(last) + ScoreLayout.headWidth + 0.4;
        final above = shift > 0;
        final top = staffTopY(staff);
        var y = above ? top - 2.2 : top + 6.2;
        for (final n in inLine) {
          final c = chordOf(n);
          if (c == null) continue;
          y = above ? math.min(y, chordTop(c) - 1.4) : math.max(y, chordBottom(c) + 1.4);
        }
        final glyph = switch (shift) {
          1 => G.ottavaAlta,
          -1 => G.ottavaBassaVb,
          2 => G.quindicesimaAlta,
          -2 => G.quindicesimaBassaMb,
          > 0 => G.ventiduesimaAlta,
          _ => G.ventiduesimaBassaMb,
        };
        final size = fs * 0.8;
        // Above: the text sits on y and the line runs through its middle;
        // below: the text hangs from y.
        final tp = p.glyphs.get(glyph, size, ink);
        final h = tp.height / sp * 0.55;
        final baseline = above ? y : y + h;
        final w = p.glyphs.paint(canvas, glyph, Offset(X(x0), Y(baseline)), size, ink) / sp;
        final ly = above ? y - h / 2 : y + h / 2;
        octaveLines.add((x0, math.max(x1, x0 + w), baseline - h - 0.1, baseline + 0.2));
        final paint = Paint()
          ..color = ink
          ..strokeWidth = math.max(1, sp * 0.1);
        for (var x = x0 + w + 0.4; x < x1; x += 0.9) {
          canvas.drawLine(Offset(X(x), Y(ly)), Offset(X(math.min(x + 0.5, x1)), Y(ly)), paint);
        }
        if (!continues) canvas.drawLine(Offset(X(x1), Y(ly)), Offset(X(x1), Y(ly + (above ? 1.0 : -1.0))), paint);
      }
    }
  }

  /// Sustain pedal under the lowest staff: "Ped." then a line with a notch
  /// at each change, or "Ped." … "*" when the file asks for signs.
  void _pedals() {
    if (score.pedals.isEmpty) return;
    final staff = score.staffCount - 1;
    var y = staffTopY(staff) + 6.3;
    for (final c in chords.where((c) => c.n.staff == staff)) {
      y = math.max(y, chordBottom(c) + 1.8);
    }
    y = math.min(y, line.height + 0.6);
    final paint = Paint()
      ..color = ink
      ..strokeWidth = math.max(1, sp * 0.1);
    final size = fs * 0.75;
    final ends = {for (final pm in score.pedals) pm.end};
    final starts = {for (final pm in score.pedals) pm.start};
    for (final pm in score.pedals) {
      if (pm.end <= line.startTick || pm.start >= line.endTick) continue;
      final startsHere = pm.start >= line.startTick;
      final endsHere = pm.end <= line.endTick; // a release at the line's end is drawn here
      final x0 = startsHere ? line.xForTick(pm.start.toDouble()) - ScoreLayout.headWidth / 2 : line.headerWidth;
      final x1 = endsHere ? line.xForTick(pm.end.toDouble()) - ScoreLayout.headWidth / 2 : line.width;
      if (!pm.line) {
        if (startsHere) p.glyphs.paint(canvas, G.pedalPed, Offset(X(x0), Y(y)), size, ink);
        if (endsHere) p.glyphs.paint(canvas, G.pedalUp, Offset(X(x1 - 1.0), Y(y)), size, ink);
        continue;
      }
      // A change (one span ending where the next starts) is a notch: /\.
      final path = Path();
      if (startsHere && ends.contains(pm.start)) {
        path
          ..moveTo(X(x0), Y(y - 1.0))
          ..lineTo(X(x0 + 0.4), Y(y));
      } else if (startsHere) {
        final w = p.glyphs.paint(canvas, G.pedalPed, Offset(X(x0), Y(y)), size, ink) / sp;
        path.moveTo(X(x0 + w + 0.2), Y(y));
      } else {
        path.moveTo(X(x0), Y(y));
      }
      if (!endsHere) {
        path.lineTo(X(x1), Y(y));
      } else if (starts.contains(pm.end)) {
        path
          ..lineTo(X(x1 - 0.4), Y(y))
          ..lineTo(X(x1), Y(y - 1.0));
      } else {
        path
          ..lineTo(X(x1 - 0.3), Y(y))
          ..lineTo(X(x1 - 0.3), Y(y - 1.0));
      }
      canvas.drawPath(path, paint..style = PaintingStyle.stroke);
    }
  }

  /// Segno and coda signs and D.C./D.S./Fine/To Coda text above the top staff.
  void _markers() {
    final placed = <(int, bool), double>{}; // next free y per bar end
    for (final mk in score.markers) {
      if (mk.measure < line.first || mk.measure > line.last) continue;
      final lm = line.measureAt(mk.measure);
      var y = staffTopY(0) - 1.6;
      for (final c in chords.where((c) => c.n.staff == 0 && c.n.measure == mk.measure)) {
        y = math.min(y, chordTop(c) - 0.8);
      }
      y = placed[(mk.measure, mk.atEnd)] ?? y;
      if (mk.kind == MarkerKind.text) {
        final tp = TextPainter(
          text: TextSpan(
              text: mk.text,
              style: TextStyle(color: ink, fontSize: sp * 1.45, fontStyle: FontStyle.italic, fontWeight: FontWeight.w600)),
          textDirection: TextDirection.ltr,
        )..layout();
        final x = mk.atEnd ? X(lm.right) - tp.width : X(lm.x + 0.4);
        tp.paint(canvas, Offset(x, Y(y) - tp.height));
        placed[(mk.measure, mk.atEnd)] = y - tp.height / sp - 0.2;
      } else {
        final glyph = mk.kind == MarkerKind.segno ? G.segno : G.coda;
        final tp = p.glyphs.get(glyph, fs * 0.8, ink);
        final x = mk.atEnd ? lm.right - tp.width / sp : lm.x + 0.3;
        p.glyphs.paint(canvas, glyph, Offset(X(x), Y(y)), fs * 0.8, ink);
        placed[(mk.measure, mk.atEnd)] = y - tp.height / sp * 0.7 - 0.2;
      }
    }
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
      final ys = ns.map((n) => yFor(n.written.diatonic, staff, onset));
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
      final ys = ns.map((n) => yFor(n.written.diatonic, staff, onset));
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
      near = below ? math.min(near, line.height - reach) : math.max(near, reach);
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

}

/// Draws the wrong notes over the score. They fade, so they have a layer of
/// their own: the score under them isn't painted again for each step.
class WrongNotePainter extends CustomPainter {
  WrongNotePainter({
    required this.layout,
    required this.sp,
    required this.notes,
    required this.now,
    required this.linePos,
    required this.color,
    required this.glyphs,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final ScoreLayout layout;
  final double sp;
  final List<WrongNote> notes;
  final int Function() now; // session clock (microseconds)
  final double Function() linePos;
  final Color color;
  final GlyphCache glyphs;

  @override
  void paint(Canvas canvas, Size size) {
    if (layout.lines.isEmpty) return;
    final score = layout.score;
    final pos = linePos(), top = layout.offsetOf(pos), t = now();
    for (final w in notes) {
      final li = layout.lineForTick(w.tick), line = layout.lines[li];
      final y0 = (line.y - top) * sp;
      if (li < pos.floor() || y0 > size.height) continue; // its line is out of view
      // Fades in steps, so the glyph cache holds a few shades of the sharp, not one for every frame.
      final shade = color.withValues(alpha: color.a * (w.opacityAt(t) * 20).round() / 20);
      final staff = score.staffCount == 2 && w.midi < pitch.middleC ? 1 : 0;
      var d = pitch.diatonicStep(w.midi);
      // Under an 8va line, draw it where it would be written.
      final under = score.notes.where((n) => n.staff == staff && n.onset <= w.tick && n.end > w.tick && n.octaveShift != 0).firstOrNull;
      if (under != null) d -= 7 * under.octaveShift;
      final x = (ScorePainter.leftMargin + line.xForTick(w.tick)) * sp;
      final y = y0 + layout.yFor(line, d, staff, w.tick.floor()) * sp;
      canvas.drawCircle(Offset(x, y), sp * 0.6, Paint()..color = shade);
      if (pitch.isBlackKey(w.midi)) {
        glyphs.paint(canvas, G.sharp, Offset(x - 1.9 * sp, y), 4 * sp * 0.8, shade);
      }
    }
  }

  @override
  bool shouldRepaint(WrongNotePainter old) =>
      old.layout != layout || old.sp != sp || old.color != color || !identical(old.notes, notes);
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
    final y0 = (line.y - layout.offsetOf(linePos)) * sp;
    final x = (ScorePainter.leftMargin + line.xForTick(t)) * sp;
    final top = y0 + (line.staffTop(0) - 1.5) * sp;
    final bottom = y0 + (line.staffTop(layout.score.staffCount - 1) + 5.5) * sp;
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
