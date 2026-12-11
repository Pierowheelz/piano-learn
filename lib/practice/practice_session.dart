import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../input/keyboard_state.dart';
import '../notation/score_painter.dart' show WrongNote;
import '../score/score.dart';
import 'metronome.dart';
import 'note_output.dart';
import 'performance.dart';
import 'timing.dart' show onTimeWindow;

/// [listen]: the app plays the song itself (on [PracticeSession.sound]), no scoring.
enum PracticeMode { tempo, wait, listen }

enum NoteState { pending, hit, missed }

/// [armed]: tempo mode waiting for the first note (tap play again to count in).
enum SessionState { stopped, armed, countIn, playing, finished }

enum Hands { both, right, left }

/// Drives a practice run: moves the playhead, matches key presses to score
/// notes, tracks hits / misses / wrong notes, loops a section, and clicks the
/// metronome. In listen mode it plays the notes itself on [sound]; with
/// [playAlong] it plays the hand you're not practising.
class PracticeSession extends ChangeNotifier {
  PracticeSession({
    required this.score,
    required this.keyboard,
    required this.metronome,
    this.sound,
    required TickerProvider vsync,
    int Function()? clockMicros,
  }) : _clockMicros = clockMicros ?? _stopwatch() {
    _ticker = vsync.createTicker(_onFrame);
    _pressSub = keyboard.presses.listen(_onPress);
    loopEnd = score.measures.length - 1;
    _playable = score.notes.where((n) => n.playable).toList();
    for (final n in score.notes) {
      final root = n.tieRoot.id;
      _soundEnd[root] = math.max(_soundEnd[root] ?? 0, n.end); // ties keep sounding
    }
    // Render the song's notes now, not on the first key press: the app's notes
    // are dropped until they're ready, so play-along lost its first bar.
    _prepareSound();
  }

  final Score score;
  final KeyboardState keyboard;
  final Metronome metronome;
  final NoteOutput? sound;
  late final Ticker _ticker;
  late final StreamSubscription<int> _pressSub;
  late final List<ScoreNote> _playable; // sorted by onset

  /// Playhead position in ticks. Updated every frame; listen for the cursor.
  final ValueNotifier<double> tick = ValueNotifier(0);

  double speed = 1.0;
  PracticeMode mode = PracticeMode.tempo;
  Hands hands = Hands.both;
  bool metronomeOn = false;

  /// Key presses are ignored (e.g. while latency calibration takes taps).
  bool inputMuted = false;

  /// Tempo and wait modes: the app plays the other hand while you practise one.
  bool playAlong = true;

  /// Chord practice: your left hand may play any voicing of the chord symbols
  /// instead of the written notes. Takes effect when [chordsActive].
  bool chordMode = false;
  bool loopOn = false;
  int loopStart = 0;
  late int loopEnd;

  SessionState state = SessionState.stopped;
  final List<WrongNote> wrongNotes = [];
  int version = 0; // bumps whenever note colours change
  int countInBeatsLeft = 0;

  /// Called when a run reaches the end with accuracy 0..1: the end of the
  /// piece, or each pass of a loop over the whole piece (not of a section).
  void Function(double accuracy)? onFinished;

  final Map<int, NoteState> _states = {};
  Duration? _lastFrame;
  double _countInPos = 0, _countInLength = 0, _countInBeat = 0, _countInTarget = 0, _countInBar = 0;
  int _countInClicks = 0; // count-in beats clicked so far, after the one it opens with
  double _clickedUpTo = -1;
  int _missIdx = 0; // tempo mode: next note to check for a miss
  int _waitIdx = 0; // wait mode: first note of the group we're waiting for
  int _soundIdx = 0; // next note the app may sound (advances in every mode)
  final Map<int, int> _soundEnd = {}; // tie root id -> tick its sound ends
  final List<({double end, Object voice, int index})> _voices = []; // index: of its note in [_playable]
  bool _soundReady = false;

  static const _earlySeconds = 0.22, _lateSeconds = 0.28;
  static const _aheadSeconds = 0.1; // how far ahead of the playhead sounds are started (see [_ahead])

  // Wait mode: a press for the next chord this soon after the last one was
  // completed is a finger catching two keys, not the next note. The window is
  // a quarter of the written gap between the two, 40 ms at most, so fast runs
  // still register.
  static const _smudgeSeconds = 0.04, _smudgeFraction = 0.25;
  bool _startedOnNote = false; // tempo mode: your first note began this run, not a count-in
  int? _waitDoneMicros; // clock time of the press that completed the last chord
  int _waitDoneOnset = 0; // ...and that chord's onset

  /// How each hit was played (velocity, and in Tempo mode how early or late).
  /// Feedback only: it never changes what counts as a hit.
  final PerformanceLog performance = PerformanceLog();

  // A monotonic clock, so a key press is timed against when it happened rather
  // than against the playhead of the last frame (up to ~16 ms stale).
  final int Function() _clockMicros;

  // Clock time [tick] describes. Set when a run starts, then moved on by the
  // time between frames, so the pair always names one moment.
  int _tickAtMicros = 0;

  int get clockMicros => _clockMicros();

  static int Function() _stopwatch() {
    final w = Stopwatch()..start();
    return () => w.elapsedMicroseconds;
  }

  // --- Queries ------------------------------------------------------------

  NoteState stateOf(ScoreNote n) => _states[n.tieRoot.id] ?? NoteState.pending;

  bool counts(ScoreNote n) =>
      !_freed(n) &&
      (score.staffCount == 1 ||
          hands == Hands.both ||
          (hands == Hands.right && n.staff == 0) ||
          (hands == Hands.left && n.staff == 1));

  // --- Chord practice -------------------------------------------------------

  /// Whether the score has chord symbols to practise (offer chord mode).
  bool get hasChords => _targets.isNotEmpty;

  /// Chord mode is on and applies: there are chords, you're playing (not
  /// listening) and the left hand is yours (both hands, or left hand only).
  bool get chordsActive =>
      chordMode && hasChords && mode != PracticeMode.listen && (score.staffCount == 1 || hands != Hands.right);

  /// Written left-hand notes chord practice frees you from: not scored, not
  /// played along, drawn faded.
  bool _freed(ScoreNote n) => score.staffCount == 2 && n.staff == 1 && chordsActive;

  /// Indexes into [Score.chords] of the chord changes scored in chord mode (not "N.C.").
  late final List<int> chordTargets = [for (var i = 0; i < score.chords.length; i++) if (!score.chords[i].noChord) i];
  List<int> get _targets => chordTargets;

  /// Result of chord change [index] (into [Score.chords]).
  NoteState chordStateOf(int index) => _chordStates[index] ?? NoteState.pending;

  final Map<int, NoteState> _chordStates = {};
  final Map<int, Set<int>> _chordKeys = {}; // chord index -> chord tones struck for it
  int _chordMissIdx = 0; // tempo mode: next chord target to check for a miss (into [_targets])
  int _chordWaitIdx = 0; // wait mode: first chord target not yet played (into [_targets])

  /// Tick where chord [i] gives way to the next chord symbol (or the end).
  int _chordEnd(int i) => i + 1 < score.chords.length ? score.chords[i + 1].tick : score.length;

  /// The lowest melody note sounding during chord [i]: with the melody scored
  /// too, only keys below it count towards the chord (that's the left hand).
  late final List<int> _melodyLow = [
    for (var i = 0; i < score.chords.length; i++)
      score.notes
          .where((n) => n.staff == 0 && n.onset < _chordEnd(i) && n.end > score.chords[i].tick)
          .fold(128, (lo, n) => math.min(lo, n.midi)),
  ];

  int _splitFor(int i) => score.staffCount == 2 && hands == Hands.left ? 128 : _melodyLow[i];

  /// Tempo mode: the last tick a voicing for chord [i] is accepted, a beat
  /// after the change at most (or until just before the next one).
  double _chordWindowEnd(int i, double early, double late) {
    final c = score.chords[i];
    final beat = score.measures[c.measure].beatTicks;
    final end = math.max(c.tick + late, math.min(c.tick + beat.toDouble(), _chordEnd(i) - early));
    return math.min(end, rangeEndTick + late);
  }

  /// The chord sounding at [t] (the last symbol at or before it), if any.
  ChordSymbol? _chordAt(double t) {
    ChordSymbol? at;
    for (final c in score.chords) {
      if (c.tick > t) break;
      at = c;
    }
    return at;
  }

  /// Wait mode: the next chord change still to play, if chord mode applies.
  int? get _pendingChord => chordsActive && _chordWaitIdx < _targets.length ? _targets[_chordWaitIdx] : null;

  /// Records chord tone [midi] towards chord [i]; true once it's enough of
  /// the chord (keys still held from before count too: common tones).
  bool _addChordKey(int i, int midi) {
    final split = _splitFor(i);
    final keys = (_chordKeys[i] ??= {})..add(midi);
    final held = keyboard.held.keys.where((k) => k < split);
    if (!score.chords[i].satisfiedBy({...keys, ...held})) return false;
    _chordStates[i] = NoteState.hit;
    return true;
  }

  /// A key press in chord mode that matched no melody note. Returns false if
  /// it's a wrong note: not a tone of the chord being played.
  bool _chordPress(int midi, double t, double early, double late) {
    if (mode == PracticeMode.wait) {
      final i = _pendingChord;
      final target = _waitTarget();
      // Before the playhead gets there, a tone the sounding chord shares with
      // the next one is a re-strike of the sounding chord, not playing ahead.
      final restrike = i != null && score.chords[i].tick > t + early && (_chordAt(t)?.contains(midi) ?? false);
      if (i != null && score.chords[i].tick == target && score.chords[i].contains(midi) && !restrike) {
        if (midi < _splitFor(i) && _addChordKey(i, midi)) {
          _advanceWait();
          final onset = score.chords[i].tick;
          if (onset > tick.value) {
            _followTo(onset);
            _soundIdx = math.max(_soundIdx, _firstFrom(tick.value));
          }
          if (_waitTarget() != onset) _sound(onset + 1.0); // the app's notes at this change join in
        }
        return true;
      }
    } else {
      int? best; // the open change nearest in time, as for melody notes
      for (var k = _chordMissIdx; k < _targets.length; k++) {
        final i = _targets[k];
        final c = score.chords[i];
        if (c.tick > t + early || c.tick >= rangeEndTick) break;
        if (_chordStates[i] == NoteState.missed || t > _chordWindowEnd(i, early, late)) continue;
        if (!c.contains(midi) || midi >= _splitFor(i)) continue;
        if (best == null || (c.tick - t).abs() < (score.chords[best].tick - t).abs()) best = i;
      }
      if (best != null) {
        if (_chordStates[best] == null) _addChordKey(best, midi); // else a re-strike of a played change
        return true;
      }
    }
    // Re-striking or filling in the chord that's sounding is fine (in wait
    // mode, so is the one the playhead is heading for).
    if ((_chordAt(t)?.contains(midi) ?? false) || (_chordAt(t + early)?.contains(midi) ?? false)) return true;
    final target = mode == PracticeMode.wait ? _waitTarget() : null;
    return target != null && (_chordAt(target)?.contains(midi) ?? false);
  }

  /// Wait mode, or tempo mode armed: whether [midi] starts the chord the run begins with.
  bool _startsChord(int midi) {
    final i = _pendingChord;
    return i != null && score.chords[i].tick == _waitTarget() && score.chords[i].contains(midi) && midi < _splitFor(i);
  }

  /// Play along only matters with one hand chosen on a two-staff score.
  bool get canPlayAlong => score.staffCount == 2 && hands != Hands.both && mode != PracticeMode.listen;

  /// The app sounds this note itself: every practised note in listen mode,
  /// the other hand's notes when playing along.
  bool _sounds(ScoreNote n) => mode == PracticeMode.listen ? counts(n) : playAlong && !counts(n) && !_freed(n);

  int get rangeStartTick => loopOn ? score.measures[loopStart].start : 0;
  int get rangeEndTick => loopOn ? score.measures[loopEnd].end : score.length;

  bool get running => state == SessionState.playing || state == SessionState.countIn;

  ({int hit, int missed, int total, int wrong}) get stats {
    var hit = 0, missed = 0, total = 0;
    for (final n in _playable) {
      if (n.onset < rangeStartTick || n.onset >= rangeEndTick || !counts(n)) continue;
      total++;
      switch (_states[n.id]) {
        case NoteState.hit:
          hit++;
        case NoteState.missed:
          missed++;
        default:
      }
    }
    if (chordsActive) {
      for (final i in _targets) {
        final c = score.chords[i];
        if (c.tick < rangeStartTick || c.tick >= rangeEndTick) continue;
        total++;
        switch (_chordStates[i]) {
          case NoteState.hit:
            hit++;
          case NoteState.missed:
            missed++;
          default:
        }
      }
    }
    return (hit: hit, missed: missed, total: total, wrong: wrongNotes.length);
  }

  /// Run accuracy 0..1; wrong notes count against it (wait mode can't miss).
  double get accuracy {
    final s = stats;
    return s.total == 0 ? 0 : s.hit / (s.total + s.wrong);
  }

  // Count-in runs at the tempo of the start position, not of the bar it sweeps.
  double get _ticksPerSecond => _rateAt(state == SessionState.countIn ? _countInTarget : tick.value);

  double _rateAt(double t) => score.tempoAt(math.max(0, t.floor())) / 60 * ticksPerQuarter * speed;

  // Seconds since the frame [tick] was set by.
  double get _sinceFrame => ((_clockMicros() - _tickAtMicros) / 1e6).clamp(0.0, 0.1);

  // --- Controls -----------------------------------------------------------

  void play() {
    if (running) return;
    if (state == SessionState.finished || tick.value >= rangeEndTick || tick.value < rangeStartTick) {
      _resetFrom(rangeStartTick.toDouble());
    }
    unawaited(metronome.prepare());
    if (mode == PracticeMode.listen) _prepareSound(); // the output may have switched (synth <-> piano)
    if (mode == PracticeMode.tempo && state != SessionState.armed) {
      // First tap: start on the first note you play. Second tap: count in.
      state = SessionState.armed;
      _syncWait();
      notifyListeners();
      return;
    }
    if (mode == PracticeMode.tempo) {
      // (Not in a loop's own count-ins: its pulse is still the one your first note set.)
      _startedOnNote = false;
      _beginCountIn();
    } else {
      state = SessionState.playing;
      _clickedUpTo = tick.value - 0.5;
    }
    _lastFrame = null;
    _tickAtMicros = _clockMicros();
    if (!_ticker.isActive) _ticker.start();
    notifyListeners();
  }

  void pause() {
    if (state == SessionState.armed) state = SessionState.stopped;
    if (!running) return;
    _releaseAll();
    metronome.cancel();
    if (state == SessionState.countIn) tick.value = _countInTarget;
    state = SessionState.stopped;
    _ticker.stop();
    countInBeatsLeft = 0;
    notifyListeners();
  }

  void togglePlay() => running ? pause() : play();

  void restart() {
    pause();
    _resetFrom(rangeStartTick.toDouble());
    state = SessionState.stopped;
    notifyListeners();
  }

  void seekMeasure(int index) => seekTo(score.measures[index].start.toDouble());

  void seekTo(double t) {
    pause();
    _resetFrom(t);
    state = SessionState.stopped;
    notifyListeners();
  }

  /// Whether the speed was typed in as a tempo rather than picked from the presets.
  bool customSpeed = false;

  void setSpeed(double s, {bool custom = false}) {
    speed = s;
    customSpeed = custom;
    notifyListeners();
  }

  /// The tempo at the playhead, in bpm, with the speed applied.
  int get currentBpm => (score.tempoAt(tick.value.floor().clamp(0, score.length)) * speed).round();

  /// Sets the speed so the playhead plays at [bpm].
  void setBpm(int bpm) =>
      setSpeed((bpm / score.tempoAt(tick.value.floor().clamp(0, score.length))).clamp(0.1, 2.0), custom: true);

  void setMode(PracticeMode m) {
    pause();
    mode = m;
    if (m == PracticeMode.listen && state == SessionState.finished) state = SessionState.stopped; // drop the old result card
    _syncPointers();
    notifyListeners();
  }

  void setHands(Hands h) {
    if (h == hands) return;
    final chords = chordsActive;
    hands = h;
    _releaseAll(); // the other hand may now be yours
    _syncWait();
    version++;
    if (chordsActive != chords) return restart(); // chord scoring on or off: as in [setChordMode]
    notifyListeners();
  }

  void setChordMode(bool on) {
    final was = chordsActive;
    chordMode = on;
    if (chordsActive != was) {
      restart(); // a different exercise: start the attempt again rather than mix the two
    } else {
      notifyListeners();
    }
  }

  void setPlayAlong(bool on) {
    playAlong = on;
    if (!on && mode != PracticeMode.listen) _releaseAll();
    notifyListeners();
  }

  void setMetronome(bool on) {
    metronomeOn = on;
    if (on) unawaited(metronome.prepare());
    notifyListeners();
  }

  void setLoop({bool? on, int? start, int? end}) {
    loopOn = on ?? loopOn;
    loopStart = (start ?? loopStart).clamp(0, score.measures.length - 1);
    loopEnd = (end ?? loopEnd).clamp(loopStart, score.measures.length - 1);
    if (loopOn && !running && (tick.value < rangeStartTick || tick.value >= rangeEndTick)) {
      _resetFrom(rangeStartTick.toDouble());
    }
    notifyListeners();
  }

  // --- Engine -------------------------------------------------------------

  void _resetFrom(double t) {
    tick.value = t;
    _clickedUpTo = t - 0.5;
    _states.removeWhere((id, _) => score.notes[_indexOfId(id)].onset >= t);
    performance.dropFrom(t);
    wrongNotes.removeWhere((w) => w.tick >= t);
    _chordStates.removeWhere((i, _) => score.chords[i].tick >= t);
    _chordKeys.removeWhere((i, _) => score.chords[i].tick >= t);
    _waitDoneMicros = null;
    _syncPointers();
    version++;
  }

  // Note ids are assigned in source order, then notes sorted; keep a lookup.
  late final Map<int, int> _idToIndex = {for (var i = 0; i < score.notes.length; i++) score.notes[i].id: i};
  int _indexOfId(int id) => _idToIndex[id]!;

  int _firstFrom(double t) {
    final i = _playable.indexWhere((n) => n.onset >= t);
    return i < 0 ? _playable.length : i;
  }

  void _syncPointers() {
    _missIdx = _soundIdx = _firstFrom(tick.value);
    _chordMissIdx = _firstChordFrom(tick.value);
    _syncWait();
  }

  void _syncWait() {
    _waitIdx = _firstFrom(tick.value);
    _chordWaitIdx = _firstChordFrom(tick.value);
    _advanceWait(together: false);
  }

  int _firstChordFrom(double t) {
    final k = _targets.indexWhere((i) => score.chords[i].tick >= t);
    return k < 0 ? _targets.length : k;
  }

  void _beginCountIn({bool click = true}) {
    final m = score.measures[score.measureAt(tick.value.floor())];
    _countInBeat = m.beatTicks.toDouble();
    _countInBar = m.countInTicks.toDouble();
    // A pickup bar is drawn full width: count a bar, then its empty beats.
    _countInLength = _countInBar + (m.index == 0 && tick.value == 0 ? score.pickupGap : 0);
    _countInPos = 0;
    _countInClicks = 0;
    countInBeatsLeft = (_countInBar / _countInBeat).round();
    state = SessionState.countIn;
    if (click && metronomeOn) metronome.click(accent: true);
    _clickedUpTo = tick.value - 0.5;
    // The cursor sweeps the bar before the start (or the empty lead-in bar).
    _countInTarget = tick.value;
    tick.value = _countInTarget - _countInLength;
  }

  void _onFrame(Duration elapsed) {
    final last = _lastFrame;
    _lastFrame = elapsed;
    // A run's first frame covers the time since it started (your first note,
    // or play), so the playhead isn't left a frame behind you.
    final frameMicros = last == null ? math.max(0, _clockMicros() - _tickAtMicros) : (elapsed - last).inMicroseconds;
    _tickAtMicros += frameMicros;
    final dt = math.min(0.1, frameMicros / 1e6);
    final rate = _ticksPerSecond;

    if (state == SessionState.countIn) {
      final before = (_countInPos / _countInBeat).floor();
      _countInPos += dt * rate;
      final after = (_countInPos / _countInBeat).floor();
      // Past the end, the frame's overshoot carries on into the song.
      tick.value = _countInTarget - _countInLength + _countInPos;
      if (_countInPos >= _countInLength) {
        state = SessionState.playing;
        countInBeatsLeft = 0;
        notifyListeners();
      } else if (after != before) {
        countInBeatsLeft = math.max(0, ((_countInBar - _countInPos) / _countInBeat).ceil());
        notifyListeners();
      }
      _ahead(tick.value);
      return;
    }
    if (state != SessionState.playing) return;
    if (mode == PracticeMode.listen && !_soundReady) return; // hold until samples are loaded

    var t = tick.value + dt * rate;
    if (mode == PracticeMode.wait) {
      final target = _waitTarget();
      if (target != null && t >= target) t = target;
    }
    final end = rangeEndTick.toDouble();
    if (t >= end) {
      _ahead(end);
      if (mode == PracticeMode.tempo) _checkMisses(end + _lateSeconds * rate);
      _releaseAll();
      if (loopOn) {
        // Looping the whole piece: each pass is a finished run (scales open this way).
        final whole = loopStart == 0 && loopEnd == score.measures.length - 1;
        if (whole && mode != PracticeMode.listen && stats.total > 0) onFinished?.call(accuracy);
        // Seconds this frame ran past the end: the next pass starts that far in.
        // (No more than the frame, if the playhead was already past the end:
        // the loop was shortened to behind it, or a count-in overshot.)
        final over = math.min((t - end) / rate, dt);
        _resetFrom(rangeStartTick.toDouble());
        if (mode == PracticeMode.tempo) {
          _beginCountIn(click: false); // [_ahead] clicked it, on time
          _countInPos = over * _ticksPerSecond;
          tick.value += _countInPos;
        } else if (mode == PracticeMode.listen) {
          tick.value += over * _ticksPerSecond; // wait mode stays on its first note
          _ahead(tick.value);
        }
        notifyListeners();
      } else {
        tick.value = end;
        _finish();
      }
      return;
    }
    _ahead(t);
    tick.value = t;
    if (mode == PracticeMode.tempo) _checkMisses(t);
  }

  /// Starts the clicks and notes the playhead (at [t] this frame) meets in
  /// the next [_aheadSeconds], each timed for the moment it gets there.
  /// Started only as a frame reaches them, they would come out up to a frame
  /// late, and unevenly.
  void _ahead(double t) {
    final from = state == SessionState.countIn ? _countInTarget : t;
    final rate = _rateAt(from), since = _sinceFrame;
    double wait(double pos) => math.max(0.0, (pos - t) / rate - since);
    final end = rangeEndTick.toDouble();
    var upTo = math.min(t + _aheadSeconds * rate, end);
    // Not past a tempo change: beyond it the playhead moves at another rate.
    final change = score.tempos.where((c) => c.tick > from).firstOrNull;
    if (change != null) upTo = math.min(upTo, change.tick + 0.5);
    // Wait mode: nor past the next note you owe, where the playhead stops.
    if (mode == PracticeMode.wait) upTo = math.min(upTo, _waitTarget() ?? upTo);

    if (state == SessionState.countIn) {
      final start = _countInTarget - _countInLength;
      while (true) {
        final at = start + (_countInClicks + 1) * _countInBeat;
        if (at >= _countInTarget || at > upTo) break;
        _countInClicks++;
        if (metronomeOn) metronome.click(accent: _countInClicks * _countInBeat == _countInBar, delay: wait(at));
      }
    }
    _clickBeats(math.min(upTo, end - 0.5), wait);
    if (loopOn && mode == PracticeMode.tempo && upTo >= end && _clickedUpTo < end) {
      _clickedUpTo = end; // the click that opens the next pass's count-in
      if (metronomeOn) metronome.click(accent: true, delay: wait(end));
    }
    _sound(upTo, now: math.min(t, end), wait: wait);
  }

  /// Clicks the beats up to [upTo], each in [wait] seconds (at once if not given).
  void _clickBeats(double upTo, [double Function(double pos)? wait]) {
    while (true) {
      final next = _nextBeatAfter(_clickedUpTo);
      if (next == null || next > upTo) return;
      _clickedUpTo = next;
      if (metronomeOn) {
        metronome.click(accent: score.barOrigin(score.measureAt(next.floor())) == next, delay: wait?.call(next) ?? 0);
      }
    }
  }

  double? _nextBeatAfter(double x) {
    final mi = score.measureAt(math.max(0, x.floor()));
    final m = score.measures[mi];
    final origin = score.barOrigin(mi); // pickup beats line up with the next bar
    final k = ((x - origin) / m.beatTicks).floor() + 1;
    final b = origin + k * m.beatTicks;
    if (b < m.end) return b.toDouble();
    return mi + 1 < score.measures.length ? score.measures[mi + 1].start.toDouble() : null;
  }

  void _checkMisses(double t) {
    final late = _lateSeconds * _ticksPerSecond;
    var changed = false;
    while (_missIdx < _playable.length && _playable[_missIdx].onset < t - late) {
      final n = _playable[_missIdx++];
      if (counts(n) && _states[n.id] == null) {
        _states[n.id] = NoteState.missed;
        changed = true;
      }
    }
    if (chordsActive) {
      final early = _earlySeconds * _ticksPerSecond;
      while (_chordMissIdx < _targets.length) {
        final i = _targets[_chordMissIdx];
        if (score.chords[i].tick >= rangeEndTick || _chordWindowEnd(i, early, late) > t) break;
        _chordMissIdx++;
        if (_chordStates[i] == null && score.chords[i].tick >= rangeStartTick) {
          _chordStates[i] = NoteState.missed;
          changed = true;
        }
      }
    }
    if (changed) {
      version++;
      notifyListeners();
    }
  }

  /// Wait mode: onset of the next chord still needing presses (or, in
  /// chord mode, of the next chord change still to play, if that's sooner).
  double? _waitTarget() {
    int? onset = _waitIdx < _playable.length ? _playable[_waitIdx].onset : null;
    final c = _pendingChord;
    if (c != null && (onset == null || score.chords[c].tick < onset)) onset = score.chords[c].tick;
    return onset != null && onset < rangeEndTick ? onset.toDouble() : null;
  }

  /// The chord wait mode is waiting on, if it lies inside the play range.
  List<ScoreNote> get _waitGroup {
    final target = _waitTarget();
    if (target == null || _waitIdx >= _playable.length || _playable[_waitIdx].onset != target) return const [];
    return _group(_waitIdx);
  }

  List<ScoreNote> _group(int from) {
    if (from >= _playable.length) return const [];
    final onset = _playable[from].onset;
    return [for (var i = from; i < _playable.length && _playable[i].onset == onset; i++) _playable[i]];
  }

  /// Moves past the chords already played. With [together], a chord counts as
  /// played only while all its keys are down at once: struck one at a time,
  /// each goes green but the playhead waits for them together.
  void _advanceWait({bool together = true}) {
    final held = keyboard.held;
    while (_waitIdx < _playable.length) {
      final g = _group(_waitIdx);
      if (g.any((n) => counts(n) && _states[n.id] != NoteState.hit)) break;
      if (together && g.any((n) => counts(n) && !held.containsKey(n.midi))) break;
      _waitIdx += g.length;
    }
    while (_chordWaitIdx < _targets.length && _chordStates[_targets[_chordWaitIdx]] == NoteState.hit) {
      _chordWaitIdx++;
    }
  }

  void _onPress(int midi) {
    if (state == SessionState.finished || mode == PracticeMode.listen || inputMuted) return;
    final ago = keyboard.pressAgoMicros;
    final now = _clockMicros() - ago; // when the key went down, before any of the work below
    // Where the playhead really was at this press (timing feedback only).
    final pressTick = running
        ? tick.value + (_sinceFrame - ago / 1e6) * _ticksPerSecond
        : null; // armed: this press starts the run, so it is on time by definition
    if (state == SessionState.armed) {
      // Tempo mode starts right at the first expected note.
      final g = _waitGroup;
      if (!g.any((n) => n.midi == midi && counts(n) && _states[n.id] == null) && !_startsChord(midi)) return;
      tick.value = _waitTarget()!;
      _clickedUpTo = tick.value - 0.5;
      _soundIdx = _firstFrom(tick.value); // the other hand joins here, not from the start
      _sound(tick.value + 1); // ...and in time with this note
      state = SessionState.playing;
      _startedOnNote = true;
      _clickBeats(tick.value); // click with the note, not a frame later
      _lastFrame = null;
      _tickAtMicros = now; // the playhead runs from this press, not from the next frame
      if (!_ticker.isActive) _ticker.start();
    }
    if (state == SessionState.stopped) {
      // Wait mode starts as soon as you play the first expected note.
      if (mode != PracticeMode.wait) return;
      if (tick.value < rangeStartTick || tick.value >= rangeEndTick) _resetFrom(rangeStartTick.toDouble()); // as play()
      if (!_waitGroup.any((n) => n.midi == midi && counts(n)) && !_startsChord(midi)) return;
      play();
    }
    final rate = _ticksPerSecond;
    final t = tick.value;
    final early = _earlySeconds * rate, late = _lateSeconds * rate;

    ScoreNote? match;
    var smudge = false, restrike = false;
    if (mode == PracticeMode.wait) {
      final g = _waitGroup;
      match = g.where((n) => n.midi == midi && counts(n) && _states[n.id] == null).firstOrNull;
      if (match == null) {
        // Striking a note of this chord again, already green: never wrong,
        // and it may be the key that has the whole chord down together.
        match = g.where((n) => n.midi == midi && counts(n) && _states[n.id] == NoteState.hit).firstOrNull;
        restrike = match != null;
      }
      final done = _waitDoneMicros;
      if (match != null && !restrike && done != null) {
        final gap = (match.onset - _waitDoneOnset) / rate; // seconds, as written
        smudge = (now - done) / 1e6 < math.min(_smudgeSeconds, _smudgeFraction * gap);
        if (smudge) match = null; // a wrong note: play it again to move on
      }
    }
    if (match == null && mode == PracticeMode.tempo) {
      var best = double.infinity;
      for (var i = _missIdx; i < _playable.length; i++) {
        final n = _playable[i];
        if (n.onset > t + early || n.onset >= rangeEndTick) break;
        if (n.midi != midi || !counts(n) || _states[n.id] != null || n.onset < t - late) continue;
        final d = (n.onset - t).abs();
        if (d < best) {
          best = d;
          match = n;
        }
      }
    }
    if (match != null) {
      // One key press sounds every voice that shares this pitch and onset.
      if (!restrike) {
        for (final n in _playable) {
          if (n.onset == match.onset && n.midi == midi && counts(n)) {
            _states[n.id] = NoteState.hit;
            _logHit(n, midi, mode == PracticeMode.tempo ? pressTick : null, rate);
          }
        }
      }
      if (mode == PracticeMode.wait) {
        final from = _waitIdx;
        _advanceWait();
        if (_waitIdx != from) {
          _waitDoneMicros = now;
          _waitDoneOnset = match.onset;
        }
        if (match.onset > tick.value) {
          _followTo(match.onset);
          // Played ahead: skip the other hand's notes in between rather than
          // sounding them all at once.
          _soundIdx = math.max(_soundIdx, _firstFrom(tick.value));
        }
        // Chord complete: the other hand's notes at this onset sound with it.
        if (_waitTarget() != match.onset) _sound(match.onset + 1.0);
      }
    } else if (!smudge && chordsActive && _chordPress(midi, t, early, late)) {
      // A chord tone: counted towards the chord change, or a free re-strike.
    } else if (t >= rangeStartTick && t < rangeEndTick) {
      wrongNotes.add(WrongNote(math.max(t, rangeStartTick.toDouble()), midi, _clockMicros()));
      if (wrongNotes.length > 300) wrongNotes.removeAt(0);
    }
    version++;
    notifyListeners();
  }

  void _logHit(ScoreNote n, int midi, double? pressTick, double rate) {
    // At the note's own tempo, not the playhead's (they differ across a tempo change).
    final beat = score.measures[n.measure].beatTicks / (score.tempoAt(n.onset) / 60 * ticksPerQuarter * speed);
    performance.record(NoteHit(
      id: n.id,
      onset: n.onset,
      staff: n.staff,
      velocity: keyboard.velocityOf(midi) ?? 64,
      offset: pressTick == null ? null : (pressTick - n.onset) / rate,
      window: onTimeWindow(beat),
      selfTimed: _startedOnNote && !metronomeOn && !(playAlong && canPlayAlong),
    ));
  }

  void _prepareSound() {
    _soundReady = false; // the output may have switched (synth <-> piano) since last time
    Future.value(sound?.prepare({for (final n in _playable) n.midi})).whenComplete(() => _soundReady = true);
  }

  /// Starts the notes the app plays itself (see [_sounds]) whose onset is
  /// before [upTo], each in [wait] seconds (at once if not given), and lets go
  /// of the ones that have ended by [now] (by [upTo] if not given). Called
  /// every frame in every mode so [_soundIdx] keeps up even when nothing sounds.
  void _sound(double upTo, {double? now, double Function(double pos)? wait}) {
    final sound = this.sound;
    final ended = now ?? upTo;
    _voices.removeWhere((v) {
      if (v.end > ended) return false;
      sound?.noteOff(v.voice);
      return true;
    });
    while (_soundIdx < _playable.length && _playable[_soundIdx].onset < upTo) {
      final n = _playable[_soundIdx++];
      if (sound == null || !_sounds(n)) continue;
      final voice = sound.noteOn(
        n.midi,
        velocity: n.staff == 0 ? 1 : 0.75, // melody on top
        delay: wait?.call(n.onset.toDouble()) ?? 0,
      );
      if (voice != null) _voices.add((end: (_soundEnd[n.id] ?? n.end).toDouble(), voice: voice, index: _soundIdx - 1));
    }
  }

  void _releaseAll() {
    _dropAhead();
    for (final v in _voices) {
      sound?.noteOff(v.voice);
    }
    _voices.clear();
  }

  // Where the playhead is right now, between frames.
  double get _here => tick.value + _sinceFrame * _ticksPerSecond;

  /// Wait mode: jumps the playhead on to [onset], which you played ahead of
  /// it. What was queued to sound on the way never does.
  void _followTo(int onset) {
    _dropAhead();
    // A click taken back is due again. One that has begun (the playhead was
    // all but there) isn't.
    final tookBack = metronome.cancel();
    tick.value = onset.toDouble();
    _clickedUpTo = tookBack ? onset - 0.5 : math.max(_clickedUpTo, onset - 0.5);
    // The playhead is there as of the press, so the next frame adds only the
    // time since then, not the whole frame.
    _lastFrame = null;
    _tickAtMicros = _clockMicros() - keyboard.pressAgoMicros;
  }

  /// Lets go of the notes started ahead of the playhead (see [_ahead]) that
  /// it hasn't reached, so they never sound: they are still to come.
  void _dropAhead() {
    final here = _here;
    _voices.removeWhere((v) {
      if (_playable[v.index].onset <= here) return false;
      sound?.noteOff(v.voice);
      _soundIdx = math.min(_soundIdx, v.index);
      return true;
    });
  }

  void _finish() {
    _ticker.stop();
    if (mode == PracticeMode.listen) {
      state = SessionState.stopped; // nothing to score; play again restarts
      notifyListeners();
      return;
    }
    state = SessionState.finished;
    if (stats.total > 0) onFinished?.call(accuracy);
    notifyListeners();
  }

  @override
  void dispose() {
    _releaseAll();
    metronome.cancel();
    sound?.allOff();
    _ticker.dispose();
    _pressSub.cancel();
    tick.dispose();
    super.dispose();
  }
}
