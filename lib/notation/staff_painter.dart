import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import 'pitch.dart';

/// SMuFL code points in the Bravura font.
abstract final class _Glyph {
  static const brace = '';
  static const gClef = '';
  static const fClef = '';
  static const noteheadBlack = '';
  static const noteheadHalf = '';
  static const sharp = '';
  static const pedal = '';
}

/// Treble staff: bottom line E4, top line F5. Bass staff: top line A3,
/// bottom line G2 (all as [diatonicStep] values). Middle C and above go on
/// the treble staff.
const _trebleBottom = 37, _trebleTop = 45, _bassTop = 33, _bassBottom = 25;

/// Draws an empty grand staff with the currently sounding notes as a chord.
class GrandStaffPainter extends CustomPainter {
  GrandStaffPainter({
    required this.held,
    required this.sustained,
    required this.pedalDown,
    required this.lowKey,
    required this.highKey,
    required this.ink,
    required this.noteColor,
  });

  final Set<int> held;
  final Set<int> sustained;
  final bool pedalDown;
  final int lowKey, highKey;
  final Color ink, noteColor;

  @override
  void paint(Canvas canvas, Size size) {
    // Vertical room (in staff spaces) for ledger notes across the keyboard range.
    final above = math.max(2.5, (diatonicStep(highKey) - _trebleTop) / 2 + 1.5);
    final below = math.max(3.5, (_bassBottom - diatonicStep(lowKey)) / 2 + 2.5);
    const gap = 4.0; // spaces between the staves
    final totalSpaces = above + 4 + gap + 4 + below;
    final sp = math.min(math.min(size.height / totalSpaces, size.width / 30), 22.0);

    final top = (size.height - totalSpaces * sp) / 2 + above * sp;
    final trebleTopY = top;
    final trebleBottomY = top + 4 * sp;
    final bassTopY = trebleBottomY + gap * sp;
    final bassBottomY = bassTopY + 4 * sp;

    final left = math.max(sp * 2.5, size.width * 0.04);
    final right = size.width - left;

    final line = Paint()
      ..color = ink
      ..strokeWidth = math.max(1, sp * 0.1);

    // Staff lines, system barline and brace.
    for (var i = 0; i < 5; i++) {
      canvas.drawLine(Offset(left, trebleTopY + i * sp), Offset(right, trebleTopY + i * sp), line);
      canvas.drawLine(Offset(left, bassTopY + i * sp), Offset(right, bassTopY + i * sp), line);
    }
    canvas.drawLine(Offset(left, trebleTopY), Offset(left, bassBottomY), line);
    _glyph(canvas, _Glyph.brace, Offset(left - sp * 1.3, bassBottomY),
        fontSize: bassBottomY - trebleTopY, color: ink);

    // Clefs: G clef sits on the G4 line, F clef on the F3 line.
    _glyph(canvas, _Glyph.gClef, Offset(left + sp, trebleBottomY - sp), fontSize: 4 * sp, color: ink);
    _glyph(canvas, _Glyph.fClef, Offset(left + sp, bassTopY + sp), fontSize: 4 * sp, color: ink);

    // Sustain pedal indicator.
    _glyph(canvas, _Glyph.pedal, Offset(left + sp, bassBottomY + 3 * sp),
        fontSize: 4 * sp, color: pedalDown ? noteColor : ink.withValues(alpha: 0.15));

    final notes = {...held, ...sustained}.toList()..sort();
    final centerX = left + (right - left) * 0.5;
    _drawStaffNotes(canvas, notes.where((n) => n >= middleC).toList(), sp, centerX, line,
        y: (s) => trebleBottomY - (s - _trebleBottom) * sp / 2, staffLow: _trebleBottom, staffHigh: _trebleTop);
    _drawStaffNotes(canvas, notes.where((n) => n < middleC).toList(), sp, centerX, line,
        y: (s) => bassTopY - (s - _bassTop) * sp / 2, staffLow: _bassBottom, staffHigh: _bassTop);
  }

  void _drawStaffNotes(
    Canvas canvas,
    List<int> notes,
    double sp,
    double x,
    Paint line, {
    required double Function(int step) y,
    required int staffLow,
    required int staffHigh,
  }) {
    if (notes.isEmpty) return;
    final headW = sp * 1.18;
    final steps = notes.map(diatonicStep).toList();

    // Ledger lines spanning the outermost notes (wide enough for displaced heads).
    final ledger = Paint()
      ..color = ink
      ..strokeWidth = line.strokeWidth;
    // Notehead columns: each note goes in the first column whose last note is
    // at least a third below it, so seconds and unisons (C + C♯) sit side by side.
    final columnTops = <int>[];
    final headColumn = [
      for (final step in steps)
        () {
          var c = columnTops.indexWhere((top) => step - top >= 2);
          if (c < 0) {
            columnTops.add(step);
            return columnTops.length - 1;
          }
          columnTops[c] = step;
          return c;
        }(),
    ];
    final ledgerL = x - headW * 0.8, ledgerR = x + headW * (columnTops.length - 0.2);
    for (var s = staffLow - 2; s >= steps.first; s -= 2) {
      canvas.drawLine(Offset(ledgerL, y(s)), Offset(ledgerR, y(s)), ledger);
    }
    for (var s = staffHigh + 2; s <= steps.last; s += 2) {
      canvas.drawLine(Offset(ledgerL, y(s)), Offset(ledgerR, y(s)), ledger);
    }

    final accidentalColumns = <List<int>>[];
    for (var i = 0; i < notes.length; i++) {
      final note = notes[i], step = steps[i];
      final headX = x - headW * 0.5 + headColumn[i] * headW;
      final isHeld = held.contains(note);
      _glyph(canvas, isHeld ? _Glyph.noteheadBlack : _Glyph.noteheadHalf, Offset(headX, y(step)),
          fontSize: 4 * sp, color: isHeld ? noteColor : noteColor.withValues(alpha: 0.55));

      if (isBlackKey(note)) {
        // First column whose accidentals are all at least a sixth away.
        var col = accidentalColumns.indexWhere((c) => c.every((s) => (s - step).abs() >= 6));
        if (col < 0) {
          accidentalColumns.add([]);
          col = accidentalColumns.length - 1;
        }
        accidentalColumns[col].add(step);
        _glyph(canvas, _Glyph.sharp, Offset(x - headW * 0.5 - sp * (1.2 + col * 1.1), y(step)),
            fontSize: 4 * sp, color: isHeld ? noteColor : noteColor.withValues(alpha: 0.55));
      }
    }
  }

  /// Paints a SMuFL glyph with its origin (left edge, baseline) at [at].
  void _glyph(Canvas canvas, String glyph, Offset at, {required double fontSize, required Color color}) {
    final tp = TextPainter(
      text: TextSpan(
        text: glyph,
        style: TextStyle(fontFamily: 'Bravura', fontSize: fontSize, color: color, height: 1),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    tp.paint(canvas, Offset(at.dx, at.dy - baseline));
  }

  @override
  bool shouldRepaint(GrandStaffPainter old) =>
      !setEquals(old.held, held) ||
      !setEquals(old.sustained, sustained) ||
      old.pedalDown != pedalDown ||
      old.lowKey != lowKey ||
      old.highKey != highKey ||
      old.ink != ink ||
      old.noteColor != noteColor;
}
