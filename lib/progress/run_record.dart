import '../practice/practice_session.dart' show Hands, PracticeMode;
import '../practice/timing.dart';

/// One scored run of a song (or of a looped section of it), as saved in the
/// run history. Immutable, like a plain readonly object in TS.
class RunRecord {
  const RunRecord({
    required this.at,
    required this.mode,
    required this.speed,
    required this.hands,
    this.loopStart,
    this.loopEnd,
    required this.hit,
    required this.missed,
    required this.wrong,
    required this.total,
    required this.seconds,
    this.timing,
    this.chords = false,
  });

  final DateTime at; // when the run ended
  final PracticeMode mode;
  final double speed; // 0.1..2 (presets 0.25..1); the slowest speed used during the run
  final Hands hands;
  final int? loopStart, loopEnd; // bar indexes of a looped section; null = whole song
  final int hit, missed, wrong;
  final int total; // notes in the range for the chosen hands
  final int seconds; // time spent playing

  /// Early / on time / late, saved when timing feedback was on (Tempo mode).
  /// Feedback only: it plays no part in [accuracy] or the bests.
  final TimingSummary? timing;
  /// Chord practice: the left hand played any voicing of the chord symbols
  /// (scored per chord change), not the written notes. A different exercise,
  /// so these runs have bests of their own.
  final bool chords;

  bool get wholeSong => loopStart == null;

  /// Notes the run got a verdict on (wrong notes are extra key presses).
  int get judged => hit + missed + wrong;

  /// Every note in the range was reached, so not stopped early.
  bool get complete => hit + missed >= total;

  /// 0..1 over what was played; wrong notes count against it. For a run played
  /// straight through this equals the figure on the result card.
  double get accuracy => judged == 0 ? 0 : hit / judged;

  /// Short keys: a looped section adds a record per pass, so they add up.
  Map<String, Object?> toJson() => {
        't': at.millisecondsSinceEpoch,
        'm': mode.name,
        'v': speed,
        'h': hands.name,
        if (loopStart != null) 'l': [loopStart, loopEnd],
        'n': [hit, missed, wrong, total],
        'd': seconds,
        if (timing != null) 'tm': timing!.toJson(),
        if (chords) 'c': 1,
      };

  static RunRecord fromJson(Map<String, dynamic> j) {
    final n = (j['n'] as List).cast<int>();
    final l = (j['l'] as List?)?.cast<int>();
    return RunRecord(
      at: DateTime.fromMillisecondsSinceEpoch(j['t'] as int),
      mode: PracticeMode.values.byName(j['m'] as String),
      speed: (j['v'] as num).toDouble(),
      hands: Hands.values.byName(j['h'] as String),
      loopStart: l?[0],
      loopEnd: l?[1],
      hit: n[0],
      missed: n[1],
      wrong: n[2],
      total: n[3],
      seconds: j['d'] as int? ?? 0,
      timing: TimingSummary.fromJson(j['tm']),
      chords: j['c'] == 1,
    );
  }
}

/// Runs shorter than this many judged notes aren't worth keeping.
const minJudgedNotes = 4;

/// The best complete whole-song run for one combination of settings.
typedef SettingBest = ({RunRecord best, int runs});

String _settingKey(RunRecord r) => '${r.mode.name}|${r.hands.name}|${(r.speed * 100).round()}${r.chords ? '|chords' : ''}';

/// Best complete whole-song run per speed, mode, hands and chord practice:
/// fastest first, then Tempo before Wait, then both hands before one, then
/// written notes before chords. Stopped and looped runs
/// don't count: they say nothing about playing the piece through.
List<SettingBest> bestBySetting(Iterable<RunRecord> runs) {
  final groups = <String, SettingBest>{};
  for (final r in runs) {
    if (!r.wholeSong || !r.complete) continue;
    final old = groups[_settingKey(r)];
    final better = old == null ||
        r.accuracy > old.best.accuracy ||
        (r.accuracy == old.best.accuracy && r.at.isAfter(old.best.at));
    groups[_settingKey(r)] = (best: better ? r : old.best, runs: (old?.runs ?? 0) + 1);
  }
  return groups.values.toList()
    ..sort((a, b) {
      final x = a.best, y = b.best;
      if (x.speed != y.speed) return y.speed.compareTo(x.speed);
      if (x.mode != y.mode) return x.mode.index.compareTo(y.mode.index);
      if (x.hands != y.hands) return x.hands.index.compareTo(y.hands.index);
      return (x.chords ? 1 : 0) - (y.chords ? 1 : 0);
    });
}

/// Trims one song's history to its newest [keep] runs, plus the best run of
/// every setting so a personal best never drops off the end. Keeps the order.
List<RunRecord> compactRuns(List<RunRecord> runs, {int keep = 80}) {
  if (runs.length <= keep) return runs;
  final bests = {for (final b in bestBySetting(runs)) b.best};
  final cut = runs.length - keep;
  return [
    for (var i = 0; i < runs.length; i++)
      if (i >= cut || bests.contains(runs[i])) runs[i],
  ];
}
