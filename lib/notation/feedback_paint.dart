part of 'score_painter.dart';

/// Early / late marks on the notes you hit (timing feedback is on).
class TimingOverlay {
  const TimingOverlay({required this.log, required this.latency, required this.early, required this.late});
  final PerformanceLog log;
  final double latency; // seconds, subtracted from the offsets (see NoteHit.offsetAfter)
  final Color early, late;
}

/// Dynamics marks and hairpins, coloured once judged (dynamics feedback is on).
class DynamicsOverlay {
  const DynamicsOverlay({required this.report, required this.followed, required this.notFollowed});
  final DynamicsReport? report;
  final Color followed, notFollowed;

  Color colorOf(DynamicsVerdict? v, Color ink) => switch (v) {
        DynamicsVerdict.followed => followed,
        DynamicsVerdict.notFollowed => notFollowed,
        _ => ink,
      };
}

/// SMuFL dynamics letters (Bravura): p m f r s z n.
const _dynamicLetters = {'p': '', 'm': '', 'f': '', 'r': '', 's': '', 'z': '', 'n': ''};

extension _FeedbackPaint on _SystemPainter {
  void paintFeedback() {
    final dyn = p.dynamics;
    if (dyn != null) _dynamics(dyn);
    final timing = p.timing;
    if (timing != null) _timing(timing);
  }

  // --- Timing -----------------------------------------------------------------

  /// A short bar under (upper staff) or over (lower staff) each chord you
  /// played early or late: it points left for early, right for late, longer
  /// the further off. Nothing for on time, so a clean run stays clean.
  void _timing(TimingOverlay t) {
    final groups = <(int, int), List<NoteHit>>{};
    for (final h in t.log.values) {
      if (h.onset < line.startTick || h.onset >= line.endTick || h.offset == null) continue;
      (groups[(h.staff, h.onset)] ??= []).add(h);
    }
    if (groups.isEmpty) return;
    // Vertical extent (heads and stems) of what's drawn at each onset.
    final extent = <(int, int), (double, double)>{};
    for (final c in chords) {
      final key = (c.n.staff, c.n.onset);
      var lo = math.min(c.nearY, c.farY), hi = math.max(c.nearY, c.farY);
      if (c.n.value.quarters < 4) {
        lo = math.min(lo, c.tipY);
        hi = math.max(hi, c.tipY);
      }
      final e = extent[key];
      extent[key] = e == null ? (lo, hi) : (math.min(e.$1, lo), math.max(e.$2, hi));
    }
    for (final MapEntry(key: (staff, onset), value: hits) in groups.entries) {
      // The note furthest outside its window, so no early/late note is hidden.
      double off(NoteHit h) => h.offsetAfter(t.latency)!;
      final worst = hits.reduce((a, b) => off(a).abs() - a.window >= off(b).abs() - b.window ? a : b);
      final offset = off(worst);
      final verdict = judgeTiming(offset, worst.window);
      if (verdict == TimingVerdict.onTime) continue;
      final above = score.staffCount == 2 && staff == 1; // into the gap between the staves
      final top = staffTopY(staff);
      final e = extent[(staff, onset)];
      final y = above ? math.min(top, e?.$1 ?? top) - 0.9 : math.max(top + 4, e?.$2 ?? top + 4) + 0.9;
      final cx = line.xForTick(onset.toDouble());
      final len = 0.6 + 1.4 * math.min(1.0, offset.abs() / 0.25);
      final dir = verdict == TimingVerdict.early ? -1.0 : 1.0;
      final color = verdict == TimingVerdict.early ? t.early : t.late;
      final paint = Paint()
        ..color = color
        ..strokeWidth = sp * 0.38
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(X(cx), Y(y)), Offset(X(cx + dir * len), Y(y)), paint);
      canvas.drawCircle(Offset(X(cx), Y(y)), sp * 0.3, paint);
    }
  }

  // --- Dynamics ---------------------------------------------------------------

  /// Staff-space y of the middle of a dynamic or hairpin on [staff], moved
  /// clear of the noteheads and stems between [x0] and [x1] where it can be.
  double _dynamicY(int staff, bool below, double x0, double x1) {
    // Vertical spans taken by chords in that stretch (heads, stems and beams).
    final taken = [
      for (final c in chords)
        if (c.stemX >= x0 - 1.5 && c.stemX <= x1 + 1.5)
          (
            math.min(math.min(c.nearY, c.farY), c.n.value.quarters < 4 ? c.tipY : c.nearY) - 0.6,
            math.max(math.max(c.nearY, c.farY), c.n.value.quarters < 4 ? c.tipY : c.nearY) + 0.6,
          ),
      for (final (a, b, top, bottom) in octaveLines)
        if (b >= x0 && a <= x1) (top, bottom),
    ];
    bool free(double y) => taken.every((t) => y + 0.8 < t.$1 || y - 0.8 > t.$2);
    final top = staffTopY(staff);
    if (score.staffCount == 2 && ((staff == 0 && below) || (staff == 1 && !below))) {
      // Between the staves: the middle of the gap, else the nearest free spot in it.
      final gapTop = staffTopY(0) + 4, gapBottom = staffTopY(1);
      final mid = (gapTop + gapBottom) / 2;
      for (var d = 0.0; d <= (gapBottom - gapTop) / 2 - 0.9; d += 0.2) {
        if (free(mid + d)) return mid + d;
        if (free(mid - d)) return mid - d;
      }
      return mid;
    }
    // Outside the staves: beyond whatever sticks out there.
    var y = below ? top + 4 + 1.9 : top - 1.9;
    for (final t in taken) {
      if (below && t.$2 > top + 4 && t.$1 < y + 0.8) y = math.max(y, t.$2 + 0.8);
      if (!below && t.$1 < top && t.$2 > y - 0.8) y = math.min(y, t.$1 - 0.8);
    }
    return y;
  }

  void _dynamics(DynamicsOverlay d) {
    final report = d.report;
    for (final m in score.dynamics) {
      if (m.tick < line.startTick || m.tick >= line.endTick) continue;
      final glyph = m.text.split('').map((c) => _dynamicLetters[c] ?? '').join();
      if (glyph.isEmpty) continue;
      final color = d.colorOf(report?.marks[m], ink);
      final x = line.xForTick(m.tick.toDouble());
      // Dynamics glyphs sit on the baseline with an x-height of about a space.
      final y = _dynamicY(m.staff, m.below, x - 0.4 * m.text.length - 0.3, x + 0.4 * m.text.length + 0.3);
      p.glyphs.paint(canvas, glyph, Offset(X(x), Y(y + 0.5)), fs, color, center: true);
    }
    for (final h in score.hairpins) {
      if (h.end <= line.startTick || h.start >= line.endTick) continue;
      final color = d.colorOf(report?.hairpins[h], ink);
      final from = math.max(h.start, line.startTick), to = math.min(h.end, line.endTick);
      var x0 = line.xForTick(from.toDouble()), x1 = to >= line.endTick ? line.width - 0.5 : line.xForTick(to.toDouble());
      if (from == h.start) x0 += 0.8; // clear of a dynamic at the start
      if (to == h.end) x1 -= 0.8;
      if (x1 - x0 < 0.5) continue;
      // How open the hairpin is at each end of this line's piece (0..1).
      double open(int tick) {
        final f = (tick - h.start) / math.max(1, h.end - h.start);
        return h.crescendo ? f : 1 - f;
      }

      const half = 0.5;
      final y = _dynamicY(h.staff, h.below, x0, x1);
      final a = open(from) * half, b = open(to) * half;
      final paint = Paint()
        ..color = color
        ..strokeWidth = math.max(1, sp * 0.13)
        ..style = PaintingStyle.stroke;
      canvas.drawPath(
        Path()
          ..moveTo(X(x0), Y(y - a))
          ..lineTo(X(x1), Y(y - b))
          ..moveTo(X(x0), Y(y + a))
          ..lineTo(X(x1), Y(y + b)),
        paint,
      );
    }
  }
}
