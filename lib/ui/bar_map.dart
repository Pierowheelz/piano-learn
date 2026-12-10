import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

import '../practice/practice_session.dart';

/// Overview of every bar along the bottom of the play screen. Tap a bar to
/// jump there; drag to mark a section to repeat, or drag its handles.
class BarMap extends StatefulWidget {
  const BarMap({super.key, required this.session, this.trouble});
  final PracticeSession session;

  /// Trouble level 0..1 per bar from earlier runs (see progress/trouble.dart);
  /// bars that keep going wrong are tinted.
  final List<double>? trouble;

  @override
  State<BarMap> createState() => _BarMapState();
}

enum _Handle { start, end, both }

class _BarMapState extends State<BarMap> {
  _Handle? _dragging;
  int _anchor = 0; // bar where a new section was started
  static const inset = 14.0; // room to grab the handles at either end

  PracticeSession get s => widget.session;
  int get count => s.score.measures.length;

  int _barAt(double x, double width) => (x / width * count).floor().clamp(0, count - 1);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth - 2 * inset;
      double edge(int bar) => bar / count * w;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTapUp: (d) {
          if (!s.running) s.seekMeasure(_barAt(d.localPosition.dx - inset, w));
        },
        onHorizontalDragStart: (d) {
          final x = d.localPosition.dx - inset;
          if (!s.loopOn) {
            // No handles showing: start a new section at the bar under the finger.
            _anchor = _barAt(x, w);
            s.setLoop(on: true, start: _anchor, end: _anchor);
            _dragging = _Handle.both;
            return;
          }
          final ds = (x - edge(s.loopStart)).abs(), de = (x - edge(s.loopEnd + 1)).abs();
          _dragging = ds <= de ? _Handle.start : _Handle.end;
        },
        onHorizontalDragUpdate: (d) {
          final x = (d.localPosition.dx - inset).clamp(0.0, w);
          if (_dragging == _Handle.start) {
            s.setLoop(start: ((x / w) * count).round().clamp(0, s.loopEnd));
          } else if (_dragging == _Handle.both) {
            final bar = _barAt(x, w);
            s.setLoop(start: bar < _anchor ? bar : _anchor, end: bar < _anchor ? _anchor : bar);
          } else if (_dragging == _Handle.end) {
            s.setLoop(end: ((x / w) * count).round().clamp(s.loopStart + 1, count) - 1);
          }
        },
        onHorizontalDragEnd: (_) => _dragging = null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: inset),
          // Two layers: the bars change when a note is played, the playhead on
          // every frame. Neither repaints the rest of the page.
          child: Stack(fit: StackFit.expand, children: [
            RepaintBoundary(child: CustomPaint(painter: _BarMapPainter(s, scheme, widget.trouble))),
            RepaintBoundary(child: CustomPaint(painter: _PlayheadPainter(s, scheme.primary))),
          ]),
        ),
      );
    });
  }
}

class _BarMapPainter extends CustomPainter {
  _BarMapPainter(this.s, this.scheme, this.trouble) : super(repaint: s);
  final PracticeSession s;
  final ColorScheme scheme;
  final List<double>? trouble;

  @override
  void paint(Canvas canvas, Size size) {
    final count = s.score.measures.length;
    final bw = size.width / count;
    final cellTop = size.height * 0.25, cellBottom = size.height * 0.9;

    // Per-bar result colour.
    final hits = List.filled(count, 0), totals = List.filled(count, 0), missed = List.filled(count, 0);
    for (final n in s.score.notes) {
      if (!n.playable || !s.counts(n)) continue;
      totals[n.measure]++;
      switch (s.stateOf(n)) {
        case NoteState.hit:
          hits[n.measure]++;
        case NoteState.missed:
          missed[n.measure]++;
        default:
      }
    }
    // Trouble from earlier runs: a warm tint on bars not yet played this run,
    // and a thin line above every troubled bar that stays once it's played.
    final trouble = this.trouble?.length == count ? this.trouble : null;
    final warm = scheme.brightness == Brightness.dark ? Colors.deepOrange.shade300 : Colors.deepOrange.shade400;
    for (var i = 0; i < count; i++) {
      final played = hits[i] + missed[i];
      final level = trouble?[i] ?? 0;
      final color = played == 0
          ? Color.lerp(scheme.surfaceContainerHighest, warm, level * 0.55)!
          : Color.lerp(Colors.grey, Colors.green, hits[i] / totals[i].clamp(1, 1 << 30))!;
      final r = Rect.fromLTRB(i * bw + 0.5, cellTop, (i + 1) * bw - 0.5, cellBottom);
      canvas.drawRect(r, Paint()..color = color);
      if (level > 0) {
        canvas.drawRect(
          Rect.fromLTRB(r.left, cellTop - 4, r.right, cellTop - 1.5),
          Paint()..color = warm.withValues(alpha: 0.35 + 0.65 * level),
        );
      }
    }

    // Loop region and handles, only while repeating.
    if (s.loopOn) {
      final x0 = s.loopStart * bw, x1 = (s.loopEnd + 1) * bw;
      canvas.drawRect(Rect.fromLTRB(x0, 0, x1, size.height), Paint()..color = scheme.tertiary.withValues(alpha: 0.15));
      for (final x in [x0, x1]) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, size.height / 2), width: 6, height: size.height), const Radius.circular(3)),
          Paint()..color = scheme.tertiary,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_BarMapPainter old) => old.s != s || old.scheme != scheme || old.trouble != trouble;
}

/// The playhead and the outline of the bar it is in.
class _PlayheadPainter extends CustomPainter {
  _PlayheadPainter(this.s, this.color) : super(repaint: s.tick);
  final PracticeSession s;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final bw = size.width / s.score.measures.length;
    final current = s.score.measureAt(s.tick.value.floor().clamp(0, s.score.length));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(Rect.fromLTRB(current * bw - 0.5, size.height * 0.25 - 1, (current + 1) * bw + 0.5, size.height * 0.9 + 1), paint);
    final m = s.score.measures[current];
    final px = (current + ((s.tick.value - m.start) / m.length).clamp(0.0, 1.0)) * bw;
    canvas.drawLine(Offset(px, 0), Offset(px, size.height), paint);
  }

  @override
  bool shouldRepaint(_PlayheadPainter old) => old.s != s || old.color != color;
}
