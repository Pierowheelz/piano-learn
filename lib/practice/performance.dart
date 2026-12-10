/// How each scored note was played: how hard, and (Tempo mode) how early or
/// late. The practice session fills this in on every hit; it never feeds back
/// into scoring. Timing and dynamics feedback read it (see timing.dart and
/// dynamics_judge.dart).
library;

class NoteHit {
  const NoteHit({
    required this.id,
    required this.onset,
    required this.staff,
    required this.velocity,
    this.offset,
    this.window = 0,
    this.selfTimed = false,
  });

  final int id; // ScoreNote.id
  final int onset; // ticks
  final int staff;
  final int velocity; // MIDI 1..127

  /// Seconds the key press came after (+) or before (-) the note's onset, as
  /// received; latency is corrected later. Null when there is no timing:
  /// Wait mode, or the note that started a Tempo run.
  final double? offset;

  /// Half-width in seconds of "on time" for this note (see timing.dart).
  final double window;

  /// The run began on your own first note with nothing from the app to follow
  /// (no metronome, no play along). That press was delayed like every later
  /// one, so [offset] is already free of latency.
  final bool selfTimed;

  /// [offset] with the calibrated [latency] (seconds) taken off, unless the
  /// run was [selfTimed]. Null when there is no timing.
  double? offsetAfter(double latency) => offset == null ? null : offset! - (selfTimed ? 0 : latency);
}

class PerformanceLog {
  final Map<int, NoteHit> _hits = {};

  Map<int, NoteHit> get hits => Map.unmodifiable(_hits);
  Iterable<NoteHit> get values => _hits.values;
  NoteHit? operator [](int id) => _hits[id];
  bool get isEmpty => _hits.isEmpty;

  void record(NoteHit h) => _hits[h.id] = h;

  /// Forgets notes from tick [t] on, as the session does when seeking back.
  void dropFrom(double t) => _hits.removeWhere((_, h) => h.onset >= t);

  void clear() => _hits.clear();
}
