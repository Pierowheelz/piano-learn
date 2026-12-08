import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../practice/practice_session.dart';
import '../score/score.dart';
import 'glyphs.dart';
import 'score_layout.dart';
import 'score_painter.dart';

/// Shows the current system line plus the following lines below it. When the
/// playhead moves to the next line, the view scrolls up by one line.
class ScoreView extends StatefulWidget {
  const ScoreView({super.key, required this.session, required this.colors});

  final PracticeSession session;
  final NoteColors colors;

  @override
  State<ScoreView> createState() => _ScoreViewState();
}

class NoteColors {
  const NoteColors({required this.ink, required this.hit, required this.missed, required this.wrong, required this.cursor, required this.loop});
  final Color ink, hit, missed, wrong, cursor, loop;
}

class _ScoreViewState extends State<ScoreView> with SingleTickerProviderStateMixin {
  late final AnimationController _scroll = AnimationController.unbounded(vsync: this);
  final _glyphs = GlyphCache();
  ScoreLayout? _layout;
  double _layoutWidth = -1;
  int _targetLine = 0;

  PracticeSession get session => widget.session;
  Score get score => session.score;

  @override
  void initState() {
    super.initState();
    session.tick.addListener(_followPlayhead);
  }

  @override
  void didUpdateWidget(ScoreView old) {
    super.didUpdateWidget(old);
    if (old.session != session) {
      old.session.tick.removeListener(_followPlayhead);
      session.tick.addListener(_followPlayhead);
      _layout = null;
    }
  }

  @override
  void dispose() {
    session.tick.removeListener(_followPlayhead);
    _scroll.dispose();
    super.dispose();
  }

  void _followPlayhead() {
    final layout = _layout;
    if (layout == null) return;
    final line = layout.lineForTick(math.max(0, session.tick.value));
    if (line == _targetLine) return;
    _targetLine = line;
    final jump = (line - _scroll.value).abs() > 1.5;
    if (jump) {
      _scroll.value = line.toDouble();
    } else {
      _scroll.animateTo(line.toDouble(), duration: const Duration(milliseconds: 450), curve: Curves.easeInOut);
    }
  }

  Color _colorFor(ScoreNote n) {
    final c = widget.colors;
    if (!session.counts(n)) return c.ink.withValues(alpha: 0.3);
    return switch (session.stateOf(n)) {
      NoteState.hit => c.hit,
      NoteState.missed => c.missed,
      NoteState.pending => c.ink,
    };
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final h = constraints.maxHeight, w = constraints.maxWidth;
      // Probe system height with a cheap layout of the right staff count.
      final sysSpaces = ScoreLayout.topMargin + 4 + (score.staffCount == 2 ? ScoreLayout.staffGap + 4 : 0) + ScoreLayout.bottomMargin + ScorePainter.lineGap;
      final sp = (h / (3 * sysSpaces)).clamp(9.0, 16.0);
      final lineCount = math.max(1, (h / (sysSpaces * sp)).floor());
      final lineWidth = w / sp - ScorePainter.leftMargin - 1.0;
      if (_layout == null || (_layoutWidth - lineWidth).abs() > 0.5) {
        _layout = ScoreLayout(score, lineWidth);
        _layoutWidth = lineWidth;
        _targetLine = _layout!.lineForTick(math.max(0, session.tick.value));
        _scroll.value = _targetLine.toDouble();
      }
      final layout = _layout!;
      final colors = widget.colors;
      final style = ScoreStyle(ink: colors.ink, wrong: colors.wrong, loopTint: colors.loop.withValues(alpha: 0.10), loopMarker: colors.loop);

      return GestureDetector(
        onTapUp: (d) => _onTap(d.localPosition, layout, sp),
        child: ClipRect(
          child: Stack(fit: StackFit.expand, children: [
            RepaintBoundary(
              child: AnimatedBuilder(
                animation: Listenable.merge([session, _scroll]),
                builder: (context, _) => CustomPaint(
                  painter: ScorePainter(
                    layout: layout,
                    sp: sp,
                    linePos: _scroll.value,
                    lineCount: lineCount,
                    style: style,
                    colorFor: _colorFor,
                    wrongNotes: session.wrongNotes,
                    loop: session.loopOn ? (session.loopStart, session.loopEnd) : null,
                    version: session.version,
                    glyphs: _glyphs,
                  ),
                ),
              ),
            ),
            RepaintBoundary(
              child: CustomPaint(
                painter: CursorPainter(
                  layout: layout,
                  sp: sp,
                  tick: () => session.tick.value,
                  linePos: () => _scroll.value,
                  color: colors.cursor,
                  repaint: Listenable.merge([session.tick, _scroll]),
                ),
              ),
            ),
          ]),
        ),
      );
    });
  }

  void _onTap(Offset pos, ScoreLayout layout, double sp) {
    if (session.running) return;
    final step = (layout.systemHeight + ScorePainter.lineGap) * sp;
    final li = (_scroll.value + pos.dy / step).floor();
    if (li < 0 || li >= layout.lines.length) return;
    final line = layout.lines[li];
    final x = pos.dx / sp - ScorePainter.leftMargin;
    final m = line.measures.lastWhere((lm) => lm.x <= x, orElse: () => line.measures.first);
    session.seekMeasure(m.measure.index);
  }
}
