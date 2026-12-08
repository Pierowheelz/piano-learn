import 'package:material_ui/material_ui.dart';

import '../practice/practice_session.dart';

/// Overview of every bar along the bottom of the play screen. Tap a bar to
/// jump there; drag the loop handles to choose the section to repeat.
class BarMap extends StatefulWidget {
  const BarMap({super.key, required this.session});
  final PracticeSession session;

  @override
  State<BarMap> createState() => _BarMapState();
}

enum _Handle { start, end }

class _BarMapState extends State<BarMap> {
  _Handle? _dragging;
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
        onTapUp: (d) {
          if (!s.running) s.seekMeasure(_barAt(d.localPosition.dx - inset, w));
        },
        onHorizontalDragStart: (d) {
          final x = d.localPosition.dx - inset;
          final ds = (x - edge(s.loopStart)).abs(), de = (x - edge(s.loopEnd + 1)).abs();
          _dragging = ds <= de ? _Handle.start : _Handle.end;
          if (!s.loopOn) s.setLoop(on: true);
        },
        onHorizontalDragUpdate: (d) {
          final x = (d.localPosition.dx - inset).clamp(0.0, w);
          if (_dragging == _Handle.start) {
            s.setLoop(start: ((x / w) * count).round().clamp(0, s.loopEnd));
          } else if (_dragging == _Handle.end) {
            s.setLoop(end: ((x / w) * count).round().clamp(s.loopStart + 1, count) - 1);
          }
        },
        onHorizontalDragEnd: (_) => _dragging = null,
        child: ListenableBuilder(
          listenable: Listenable.merge([s, s.tick]),
          builder: (context, _) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: inset),
            child: CustomPaint(size: Size(w, c.maxHeight), painter: _BarMapPainter(s, scheme)),
          ),
        ),
      );
    });
  }
}

class _BarMapPainter extends CustomPainter {
  _BarMapPainter(this.s, this.scheme);
  final PracticeSession s;
  final ColorScheme scheme;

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
    final current = s.score.measureAt(s.tick.value.floor().clamp(0, s.score.length));
    for (var i = 0; i < count; i++) {
      final played = hits[i] + missed[i];
      final color = played == 0
          ? scheme.surfaceContainerHighest
          : Color.lerp(Colors.grey, Colors.green, hits[i] / totals[i].clamp(1, 1 << 30))!;
      final r = Rect.fromLTRB(i * bw + 0.5, cellTop, (i + 1) * bw - 0.5, cellBottom);
      canvas.drawRect(r, Paint()..color = color);
      if (i == current) {
        canvas.drawRect(
          r.inflate(1),
          Paint()
            ..color = scheme.primary
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
    }

    // Loop region and handles.
    final loopColor = s.loopOn ? scheme.tertiary : scheme.outline;
    final x0 = s.loopStart * bw, x1 = (s.loopEnd + 1) * bw;
    if (s.loopOn) {
      canvas.drawRect(Rect.fromLTRB(x0, 0, x1, size.height), Paint()..color = loopColor.withValues(alpha: 0.15));
    }
    for (final x in [x0, x1]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, size.height / 2), width: 6, height: size.height), const Radius.circular(3)),
        Paint()..color = loopColor.withValues(alpha: s.loopOn ? 1 : 0.5),
      );
    }

    // Playhead.
    final m = s.score.measures[current];
    final frac = ((s.tick.value - m.start) / m.length).clamp(0.0, 1.0);
    final px = (current + frac) * bw;
    canvas.drawLine(Offset(px, 0), Offset(px, size.height), Paint()
      ..color = scheme.primary
      ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_BarMapPainter old) => true;
}
