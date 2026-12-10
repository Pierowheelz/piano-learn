import 'dart:async';

import '../practice/feedback_settings.dart';
import '../practice/performance.dart';
import '../practice/practice_session.dart';
import '../practice/timing.dart';
import 'progress_store.dart';
import 'run_record.dart';

/// What a run looks like at one moment: its settings and the score so far.
typedef _Snap = ({
  PracticeMode mode,
  Hands hands,
  bool chords, // chord practice
  int? loopStart,
  int? loopEnd,
  int hit,
  int missed,
  int wrong,
  int total,
  List<int> barErrors, // missed + wrong notes in each bar
  List<int> barJudged, // notes given any verdict in each bar
  Map<int, NoteHit> hits, // how each hit was played (for the timing summary)
});

extension on _Snap {
  int get judged => hit + missed + wrong;
  bool sameSettings(_Snap o) =>
      mode == o.mode && hands == o.hands && chords == o.chords && loopStart == o.loopStart && loopEnd == o.loopEnd;
}

/// Watches a [PracticeSession] from the outside and saves each run to the
/// [ProgressStore]. The session knows nothing about it: this subscribes like
/// an event listener and compares each state with the one before.
///
/// A run ends when the song finishes, when a loop wraps round, when the notes
/// are reset (restart, or seeking back), when mode, hands or loop section
/// change, and when the page closes. Pausing and carrying on is one run.
class RunRecorder {
  RunRecorder(this.session,
      {required this.songId, required this.store, this.trackBars = true, this.feedback, DateTime Function()? now})
      : _now = now ?? DateTime.now {
    _base = _snap();
    _mark = _now();
    session.addListener(_onChange);
  }

  final PracticeSession session;
  final String songId;
  final ProgressStore store;

  /// Whether to tally trouble per bar. Off when [songId] isn't one fixed score.
  final bool trackBars;

  /// With timing feedback on, each Tempo run saves its timing summary.
  final FeedbackSettings? feedback;
  final DateTime Function() _now;

  /// The session reports every hit, miss and key press, so a longer silence
  /// than this while "playing" is time away from the piano: wait mode left
  /// waiting, or the app in the background. It isn't counted as practice.
  static const idleCap = Duration(seconds: 15);

  late _Snap _base; // the score when the current run began (seeking back leaves earlier notes scored)
  _Snap? _last; // latest state of a run that has something to save
  double _speed = double.infinity; // slowest speed used in the run
  Duration _played = Duration.zero; // time the run has spent playing
  late DateTime _mark; // when [_played] was last brought up to date
  bool _playing = false; // session state at [_mark]

  late final _byId = {for (final n in session.score.notes) n.id: n};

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
    if (s.chordsActive) {
      for (final i in s.chordTargets) {
        final state = s.chordStateOf(i);
        if (state == NoteState.pending) continue;
        final bar = s.score.chords[i].measure;
        barJudged[bar]++;
        if (state == NoteState.missed) barErrors[bar]++;
      }
    }
    for (final w in s.wrongNotes) {
      final bar = s.score.measureAt(w.tick.floor().clamp(0, s.score.length));
      barErrors[bar]++;
      barJudged[bar]++;
    }
    return (
      barErrors: barErrors,
      barJudged: barJudged,
      // Same notes as the hit count: chosen hands, inside the play range.
      hits: {
        for (final h in s.performance.values)
          if (s.counts(_byId[h.id]!) && h.onset >= s.rangeStartTick && h.onset < s.rangeEndTick)
            h.id: h,
      },
      mode: s.mode,
      hands: s.hands,
      chords: s.chordsActive,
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
      // Lower it while playing only: a speed tried out during a pause isn't the
      // run's speed. (Infinite = not set yet; it must never reach the JSON.)
      if (_speed.isInfinite || (session.state == SessionState.playing && session.speed < _speed)) _speed = session.speed;
    }
    // Stopped with nothing to save: time played so far isn't part of the next run.
    if (_last == null && !_playing) _played = Duration.zero;
    if (session.state == SessionState.finished && _last != null) {
      _commit(_last!, now);
      _base = c;
    }
  }

  void _addTime(DateTime now) {
    if (_playing) {
      var d = now.difference(_mark);
      if (d > idleCap) d = idleCap;
      if (!d.isNegative) {
        _played += d;
        store.addPracticeTime(_mark.add(d), d); // a capped gap counts from its start, not on the day you came back
      }
    }
    final wasPlaying = _playing;
    _mark = now;
    _playing = session.state == SessionState.playing && session.mode != PracticeMode.listen;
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
    // Only what this run added: after seeking back, earlier notes keep their
    // marks on screen but belong to the run before.
    final barErrors = [for (var i = 0; i < p.barErrors.length; i++) (p.barErrors[i] - base.barErrors[i]).clamp(0, 1 << 30)];
    final barsPlayed = [for (var i = 0; i < p.barJudged.length; i++) p.barJudged[i] > base.barJudged[i]];
    if (fresh < minJudgedNotes) {
      // Too short for the history, but a looped bar of three notes must still
      // be able to cool down on the heatmap.
      if (trackBars) store.addTrouble(songId, barErrors: barErrors, barsPlayed: barsPlayed);
      return;
    }
    store.addRun(
      songId,
      RunRecord(
        at: now,
        mode: p.mode,
        speed: speed,
        hands: p.hands,
        loopStart: p.loopStart,
        loopEnd: p.loopEnd,
        // The earlier run may have been at another speed, so a run that
        // didn't play every note itself isn't "complete".
        hit: p.hit - base.hit,
        missed: p.missed - base.missed,
        wrong: p.wrong - base.wrong,
        total: p.total,
        seconds: seconds,
        timing: feedback != null && feedback!.timing.value && p.mode == PracticeMode.tempo
            ? summarizeTiming(p.hits.values.where((h) => !base.hits.containsKey(h.id)), latency: feedback!.latencySeconds)
            : null,
        chords: p.chords,
      ),
      barErrors: trackBars ? barErrors : null,
      barsPlayed: trackBars ? barsPlayed : null,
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
