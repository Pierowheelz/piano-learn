import 'dart:async';

import '../practice/practice_session.dart';
import 'progress_store.dart';
import 'run_record.dart';

/// What a run looks like at one moment: its settings and the score so far.
typedef _Snap = ({
  PracticeMode mode,
  Hands hands,
  int? loopStart,
  int? loopEnd,
  int hit,
  int missed,
  int wrong,
  int total,
  List<int> barErrors, // missed + wrong notes in each bar
  List<int> barJudged, // notes given any verdict in each bar
});

extension on _Snap {
  int get judged => hit + missed + wrong;
  bool sameSettings(_Snap o) => mode == o.mode && hands == o.hands && loopStart == o.loopStart && loopEnd == o.loopEnd;
}

/// Watches a [PracticeSession] from the outside and saves each run to the
/// [ProgressStore]. The session knows nothing about it: this subscribes like
/// an event listener and compares each state with the one before.
///
/// A run ends when the song finishes, when a loop wraps round, when the notes
/// are reset (restart, or seeking back), when mode, hands or loop section
/// change, and when the page closes. Pausing and carrying on is one run.
class RunRecorder {
  RunRecorder(this.session, {required this.songId, required this.store, DateTime Function()? now})
      : _now = now ?? DateTime.now {
    _base = _snap();
    _mark = _now();
    session.addListener(_onChange);
  }

  final PracticeSession session;
  final String songId;
  final ProgressStore store;
  final DateTime Function() _now;

  /// Wait mode never ends by itself; a longer gap than this between key
  /// presses is time away from the piano, not practice.
  static const waitIdleCap = Duration(seconds: 15);

  late _Snap _base; // the score when the current run began (seeking back leaves earlier notes scored)
  _Snap? _last; // latest state of a run that has something to save
  double _speed = double.infinity; // slowest speed used in the run
  Duration _played = Duration.zero; // time the run has spent playing
  late DateTime _mark; // when [_played] was last brought up to date
  bool _playing = false, _waiting = false; // session state at [_mark]

  _Snap _snap() {
    final s = session, stats = s.stats;
    final section = s.loopOn && (s.loopStart > 0 || s.loopEnd < s.score.measures.length - 1);
    // Per bar, for the trouble heatmap. A wrong note belongs to the bar the
    // playhead was in; in wait mode they're the only errors there are.
    final bars = s.score.measures.length;
    final barErrors = List.filled(bars, 0), barJudged = List.filled(bars, 0);
    for (final n in s.score.notes) {
      if (!n.playable || !s.counts(n)) continue;
      final state = s.stateOf(n);
      if (state == NoteState.pending) continue;
      barJudged[n.measure]++;
      if (state == NoteState.missed) barErrors[n.measure]++;
    }
    for (final w in s.wrongNotes) {
      final bar = s.score.measureAt(w.tick.floor().clamp(0, s.score.length));
      barErrors[bar]++;
      barJudged[bar]++;
    }
    return (
      barErrors: barErrors,
      barJudged: barJudged,
      mode: s.mode,
      hands: s.hands,
      loopStart: section ? s.loopStart : null,
      loopEnd: section ? s.loopEnd : null,
      hit: stats.hit,
      missed: stats.missed,
      wrong: stats.wrong,
      total: stats.total,
    );
  }

  void _onChange() {
    final now = _now();
    _addTime(now);
    final c = _snap();
    final p = _last;
    if (p != null && (!c.sameSettings(p) || c.judged < p.judged)) {
      _commit(p, now);
      _base = c;
    } else if (p == null && (!c.sameSettings(_base) || c.judged < _base.judged)) {
      _base = c;
    }
    if (c.mode != PracticeMode.listen && c.judged > _base.judged) {
      _last = c;
      if (session.speed < _speed) _speed = session.speed;
    }
    if (session.state == SessionState.finished && _last != null) {
      _commit(_last!, now);
      _base = c;
    }
  }

  void _addTime(DateTime now) {
    if (_playing) {
      var d = now.difference(_mark);
      if (_waiting && d > waitIdleCap) d = waitIdleCap;
      if (!d.isNegative) {
        _played += d;
        store.addPracticeTime(now, d);
      }
    }
    final wasPlaying = _playing;
    _mark = now;
    _playing = session.state == SessionState.playing && session.mode != PracticeMode.listen;
    _waiting = session.mode == PracticeMode.wait;
    if (wasPlaying && !_playing) store.savePracticeTime(); // paused, finished or stopped
  }

  void _commit(_Snap p, DateTime now) {
    final fresh = p.judged - _base.judged; // what this run itself added
    final seconds = (_played.inMilliseconds / 1000).round();
    final speed = _speed;
    final base = _base;
    _last = null;
    _speed = double.infinity;
    _played = Duration.zero;
    if (fresh < minJudgedNotes) return;
    store.addRun(
      songId,
      RunRecord(
        at: now,
        mode: p.mode,
        speed: speed,
        hands: p.hands,
        loopStart: p.loopStart,
        loopEnd: p.loopEnd,
        hit: p.hit,
        missed: p.missed,
        wrong: p.wrong,
        total: p.total,
        seconds: seconds,
      ),
      // Only what this run added: after seeking back, earlier bars keep their
      // marks on screen but have been counted already.
      barErrors: [for (var i = 0; i < p.barErrors.length; i++) (p.barErrors[i] - base.barErrors[i]).clamp(0, 1 << 30)],
      barsPlayed: [for (var i = 0; i < p.barJudged.length; i++) p.barJudged[i] > base.barJudged[i]],
    );
  }

  /// Saves a run that's still open. Call before disposing the session.
  ///
  /// The saving waits a microtask (like queueMicrotask in JS): this runs while
  /// Flutter is tearing the page down, when widgets listening to the store
  /// aren't allowed to be told to rebuild.
  void dispose() {
    session.removeListener(_onChange);
    final now = _now();
    final open = _playing;
    _addTime(now);
    final p = _last;
    scheduleMicrotask(() {
      if (p != null) _commit(p, now);
      if (open) store.savePracticeTime(); // closed mid-run: nothing else saved the time
    });
  }
}
