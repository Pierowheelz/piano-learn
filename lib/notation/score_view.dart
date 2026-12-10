import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior, PointerScrollEvent;
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../practice/dynamics_judge.dart';
import '../practice/feedback_settings.dart';
import '../practice/practice_session.dart';
import '../score/score.dart';
import 'glyphs.dart';
import 'score_layout.dart';
import 'score_painter.dart';

/// Shows the current system line plus the following lines below it. When the
/// playhead moves to the next line, the view scrolls up by one line.
///
/// When not playing: drag to scroll the whole song, drag the cursor to move
/// it, tap a note to show its name and finger, long-press a bar to set the
/// repeat end (then long-press again to set the repeat start).
class ScoreView extends StatefulWidget {
  const ScoreView({super.key, required this.session, required this.colors, this.fingers = const {}, this.showFingering = false, this.feedback});

  final PracticeSession session;
  final NoteColors colors;
  final Map<int, int> fingers; // note id -> suggested finger
  final bool showFingering; // finger numbers on every note
  final FeedbackSettings? feedback; // timing / dynamics feedback switches; null = both off

  @override
  State<ScoreView> createState() => _ScoreViewState();
}

class NoteColors {
  const NoteColors({
    required this.ink,
    required this.hit,
    required this.missed,
    required this.wrong,
    required this.cursor,
    required this.loop,
    this.early = const Color(0xFF2E8BE6),
    this.late = const Color(0xFFF08C00),
  });
  final Color ink, hit, missed, wrong, cursor, loop;
  final Color early, late; // timing feedback marks; [late] also marks a dynamic not followed
}

enum _Pan { none, scroll, cursor }

class _ScoreViewState extends State<ScoreView> with TickerProviderStateMixin {
  late final AnimationController _scroll = AnimationController.unbounded(vsync: this);
  // Runs while the newest wrong note fades, to repaint it.
  late final AnimationController _wrongFade = AnimationController(vsync: this, duration: WrongNote.fadeTotal);
  int? _lastWrongAt;
  final _glyphs = GlyphCache();
  ScoreLayout? _layout;
  double _layoutWidth = -1;
  int _targetLine = 0; // -1 after a manual scroll
  double _sp = 10;
  Size _size = Size.zero;
  _Pan _pan = _Pan.none;
  SessionState? _lastState;
  int? _pendingLoopEnd; // set by a long press, until the next one picks the start
  final Set<int> _labelled = {};
  int _labelsVersion = 0;

  PracticeSession get session => widget.session;
  Score get score => session.score;
  /// Lines differ in height, so scrolling goes through the layout's offsets.
  double _posBelow(double pos, double pixels) => _layout!.posAt(_layout!.offsetOf(pos) + pixels / _sp);
  double get _maxScroll => math.max(0, _posBelow(0, _layout!.totalHeight * _sp - _size.height));

  @override
  void initState() {
    super.initState();
    session.tick.addListener(_followPlayhead);
    session.addListener(_onSession);
  }

  @override
  void didUpdateWidget(ScoreView old) {
    super.didUpdateWidget(old);
    if (old.session != session) {
      old.session.tick.removeListener(_followPlayhead);
      old.session.removeListener(_onSession);
      session.tick.addListener(_followPlayhead);
      session.addListener(_onSession);
      _layout = null;
    }
  }

  @override
  void dispose() {
    session.tick.removeListener(_followPlayhead);
    session.removeListener(_onSession);
    _scroll.dispose();
    _wrongFade.dispose();
    super.dispose();
  }

  int get _playheadLine => _layout!.lineForTick(math.max(0, session.tick.value));

  /// While playing, keep the playhead's line at the top. Otherwise only scroll
  /// when it leaves the view (e.g. back to start), so browsing isn't undone.
  void _followPlayhead() {
    if (_layout == null || _pan == _Pan.cursor) return;
    final line = _playheadLine;
    final s = _scroll.value;
    final inView = line > s - 0.6 && line + 0.4 < _posBelow(s, _size.height);
    if (session.running ? line == _targetLine : inView) return;
    _scrollTo(line);
  }

  // Starting (or arming) jumps back to the playhead after browsing.
  void _onSession() {
    final wrongAt = session.wrongNotes.lastOrNull?.at;
    if (wrongAt != null && wrongAt != _lastWrongAt) _wrongFade.forward(from: 0);
    _lastWrongAt = wrongAt;
    if (!session.loopOn) _pendingLoopEnd = null;
    final state = session.state;
    if (state == _lastState) return;
    _lastState = state;
    if (_layout != null && state != SessionState.stopped && state != SessionState.finished) {
      _pan = _Pan.none; // playback took over from any drag
      final line = _playheadLine;
      if (_scroll.value != line) _scrollTo(line);
    }
  }

  void _scrollTo(int line) {
    _targetLine = line;
    if ((line - _scroll.value).abs() > 1.5) {
      _scroll.value = line.toDouble();
    } else {
      _scroll.animateTo(line.toDouble(), duration: const Duration(milliseconds: 450), curve: Curves.easeInOut);
    }
  }

  void _scrollBy(double pixels) {
    final hi = math.max(_maxScroll, _scroll.value);
    _scroll.value = _posBelow(_scroll.value, pixels).clamp(0.0, hi);
    _targetLine = -1;
  }

  // Dynamics verdicts, worked out again only when a note's state changes.
  DynamicsReport? _report;
  (int, Hands)? _reportFor;

  DynamicsReport? _dynamicsReport() {
    final judge = DynamicsJudge.of(score);
    if (!judge.hasMarks) return null;
    final key = (session.version, session.hands);
    if (_reportFor != key) {
      _reportFor = key;
      _report = judge.judge(session.performance, session.counts);
    }
    return _report;
  }

  TimingOverlay? _timingOverlay(NoteColors c) {
    final fb = widget.feedback;
    if (fb == null || !fb.timing.value) return null;
    return TimingOverlay(log: session.performance, latency: fb.latencySeconds, early: c.early, late: c.late);
  }

  DynamicsOverlay? _dynamicsOverlay(NoteColors c) {
    final fb = widget.feedback;
    if (fb == null || !fb.dynamics.value) return null;
    return DynamicsOverlay(report: _dynamicsReport(), followed: c.hit, notFollowed: c.late);
  }

  int get _feedbackVersion {
    final fb = widget.feedback;
    return fb == null ? 0 : Object.hash(fb.timing.value, fb.dynamics.value, fb.latencyMs.value);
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

  /// Chord practice: played changes green, missed ones grey.
  Color? _chordColor(int index) {
    if (!session.chordsActive) return null;
    return switch (session.chordStateOf(index)) {
      NoteState.hit => widget.colors.hit,
      NoteState.missed => widget.colors.missed,
      NoteState.pending => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final h = constraints.maxHeight, w = constraints.maxWidth;
      // About three systems of typical height in view.
      final sp = (h / (3 * ScoreLayout.typicalStep(score))).clamp(9.0, 16.0);
      final lineWidth = w / sp - ScorePainter.leftMargin - 1.0;
      _sp = sp;
      _size = Size(w, h);
      if (_layout == null || (_layoutWidth - lineWidth).abs() > 0.5) {
        _layout = ScoreLayout(score, lineWidth);
        _layoutWidth = lineWidth;
        _targetLine = _playheadLine;
        _scroll.value = _targetLine.toDouble();
      }
      final layout = _layout!;
      final colors = widget.colors;
      final scheme = Theme.of(context).colorScheme;
      final style = ScoreStyle(
        ink: colors.ink,
        loopTint: colors.loop.withValues(alpha: 0.10),
        loopMarker: colors.loop,
        labelBg: scheme.inverseSurface.withValues(alpha: 0.9),
        labelInk: scheme.onInverseSurface,
        labelAccent: scheme.inversePrimary,
      );

      return Listener(
        onPointerSignal: (e) {
          if (e is PointerScrollEvent && !session.running) _scrollBy(e.scrollDelta.dy);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onTapUp: (d) => _onTap(d.localPosition),
          onLongPressStart: (d) => _onLongPress(d.localPosition),
          onPanStart: _onPanStart,
          onPanUpdate: _onPanUpdate,
          onPanEnd: _onPanEnd,
          child: ClipRect(
            child: Stack(fit: StackFit.expand, children: [
              AnimatedBuilder(
                animation: Listenable.merge([session, _scroll, ?widget.feedback?.listenable]),
                builder: (context, _) {
                  // Between lines the painted score slides, rather than being
                  // painted again for every frame of the scroll: it is painted
                  // from the top of the line and one line past the bottom of
                  // the view. A note label swaps sides at the view's edge, so
                  // with labels showing it is painted where it is.
                  final pos = _scroll.value, from = _labelled.isEmpty ? pos.floorToDouble() : pos;
                  final slid = (layout.offsetOf(pos) - layout.offsetOf(from)) * sp;
                  return Transform.translate(
                    offset: Offset(0, -slid),
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: ScorePainter(
                          layout: layout,
                          sp: sp,
                          linePos: from,
                          below: pos == from ? 0 : (layout.offsetOf(from + 1) - layout.offsetOf(from)) * sp,
                          style: style,
                          colorFor: _colorFor,
                          loop: session.loopOn ? (session.loopStart, session.loopEnd) : null,
                          version: session.version,
                          glyphs: _glyphs,
                          labelled: _labelled,
                          labelsVersion: _labelsVersion,
                          fingers: widget.fingers,
                          showFingering: widget.showFingering,
                          fingerVisible: session.counts,
                          timing: _timingOverlay(colors),
                          dynamics: _dynamicsOverlay(colors),
                          feedbackVersion: _feedbackVersion,
                          chordColor: _chordColor,
                        ),
                      ),
                    ),
                  );
                },
              ),
              RepaintBoundary(
                child: CustomPaint(
                  painter: WrongNotePainter(
                    layout: layout,
                    sp: sp,
                    notes: session.wrongNotes,
                    now: () => session.clockMicros,
                    linePos: () => _scroll.value,
                    color: colors.wrong,
                    glyphs: _glyphs,
                    repaint: Listenable.merge([session, _scroll, _wrongFade]),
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
        ),
      );
    });
  }

  /// The line under [pos] and the position within it, in staff spaces.
  (SystemLine, double x, double y)? _hit(Offset pos) {
    final layout = _layout!;
    final y = layout.offsetOf(_scroll.value) + pos.dy / _sp;
    final li = layout.posAt(y).floor();
    if (li < 0 || li >= layout.lines.length) return null;
    final line = layout.lines[li];
    return (line, pos.dx / _sp - ScorePainter.leftMargin, y - line.y);
  }

  // --- Note names and fingers ---------------------------------------------

  void _onTap(Offset pos) {
    final hit = _hit(pos);
    if (hit == null) return;
    final (line, x, y) = hit;
    ScoreNote? best;
    var bestD = 1.6; // staff spaces
    for (final n in score.notes) {
      if (n.measure < line.first || n.measure > line.last) continue;
      final cx = line.measureAt(n.measure).onsetX[n.onset]! + ScoreLayout.headWidth / 2;
      final cy = _layout!.yFor(line, n.written.diatonic, n.staff, n.onset);
      final d = math.sqrt(math.pow(cx - x, 2) + math.pow(cy - y, 2));
      if (d < bestD) {
        bestD = d;
        best = n;
      }
    }
    if (best == null) return;
    // Toggle every note sounding with it on the same staff.
    final group = [for (final n in score.notes) if (n.onset == best.onset && n.staff == best.staff) n.id];
    setState(() {
      if (group.any(_labelled.contains)) {
        _labelled.removeAll(group);
      } else {
        _labelled.addAll(group);
      }
      _labelsVersion++;
    });
  }

  // --- Repeat section -----------------------------------------------------

  void _onLongPress(Offset pos) {
    final hit = _hit(pos);
    if (hit == null) return;
    final (line, x, _) = hit;
    final bar = line.measures.lastWhere((lm) => lm.x <= x, orElse: () => line.measures.first).measure.index;
    HapticFeedback.mediumImpact();
    final String message;
    final keep = _scroll.value; // setLoop may move the playhead; stay where the user is looking
    final pending = session.loopOn && session.loopStart == 0 && session.loopEnd == _pendingLoopEnd;
    if (pending && bar <= session.loopEnd) {
      session.setLoop(start: bar);
      _pendingLoopEnd = null;
      message = 'Repeating bars ${_barName(session.loopStart)}–${_barName(session.loopEnd)}';
    } else {
      session.setLoop(on: true, start: 0, end: bar);
      _pendingLoopEnd = bar;
      message = 'Repeating bars ${_barName(0)}–${_barName(bar)}. Long-press another bar to set where the repeat starts.';
    }
    if (!session.running) _scroll.value = keep; // also stops a follow animation
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 3)));
  }

  String _barName(int index) => score.measures[index].number;

  // --- Scrolling and cursor dragging --------------------------------------

  void _onPanStart(DragStartDetails d) {
    if (session.running) {
      _pan = _Pan.none;
      return;
    }
    _scroll.stop();
    final cursor = CursorPainter.rectFor(_layout!, _sp, session.tick.value, _scroll.value);
    final pos = d.localPosition;
    final grab = math.max(24.0, _sp * 2);
    final onCursor = (pos.dx - cursor.center.dx).abs() <= grab && pos.dy >= cursor.top - 8 && pos.dy <= cursor.bottom + 8;
    _pan = onCursor ? _Pan.cursor : _Pan.scroll;
  }

  void _onPanUpdate(DragUpdateDetails d) {
    switch (_pan) {
      case _Pan.scroll:
        _scrollBy(-d.delta.dy);
      case _Pan.cursor:
        // Stay inside the view so the score doesn't run away under the finger.
        final pos = Offset(d.localPosition.dx, d.localPosition.dy.clamp(0.0, _size.height - 1));
        final hit = _hit(pos);
        if (hit == null) return;
        final (line, x, _) = hit;
        final t = line.tickNearX(x).toDouble();
        if (t != session.tick.value) session.seekTo(t);
      case _Pan.none:
    }
  }

  void _onPanEnd(DragEndDetails d) {
    if (_pan == _Pan.scroll) {
      final layout = _layout!;
      final line = layout.lines[_scroll.value.floor().clamp(0, layout.lines.length - 1)];
      final v = -d.velocity.pixelsPerSecond.dy / _sp; // staff spaces per second
      final hi = layout.offsetOf(math.max(_maxScroll, _scroll.value));
      if (v.abs() > 0.3 * line.step) {
        _scroll.animateWith(_LinePosSimulation(layout, BoundedFrictionSimulation(0.135, layout.offsetOf(_scroll.value), v, 0, hi)));
      }
    }
    _pan = _Pan.none;
  }
}

/// Runs [inner] in staff spaces and reports line positions, so a fling keeps
/// an even pace across lines of different heights.
class _LinePosSimulation extends Simulation {
  _LinePosSimulation(this.layout, this.inner);
  final ScoreLayout layout;
  final Simulation inner;

  @override
  double x(double time) => layout.posAt(inner.x(time));

  @override
  double dx(double time) => inner.dx(time) / layout.lines[x(time).floor().clamp(0, layout.lines.length - 1)].step;

  @override
  bool isDone(double time) => inner.isDone(time);
}
