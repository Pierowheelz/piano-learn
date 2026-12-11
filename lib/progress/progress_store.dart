import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'practice_time.dart';
import 'run_record.dart';
import 'trouble.dart';

/// Practice progress, kept in progress.json beside the library: the run
/// history of every song (or exercise: anything with a string id) and its
/// per-bar trouble tally, plus practice time per day.
///
/// A ChangeNotifier is Flutter's tiny observable store: widgets subscribe with
/// a ListenableBuilder and rebuild on notifyListeners().
class ProgressStore extends ChangeNotifier {
  final Map<String, List<RunRecord>> _runs = {};
  final Map<String, List<double>> _trouble = {};
  final Map<String, int> _days = {}; // local date -> ms spent playing

  /// Best scores from before runs were recorded, by song id. Their speed, mode
  /// and hands are unknown, so they're shown apart from the history.
  Map<String, double> legacyBest = {};

  File? _file;
  bool loaded = false;

  List<RunRecord> runsFor(String id) => _runs[id] ?? const [];

  /// Missed and wrong notes per bar, recent runs weighing most (see trouble.dart).
  /// Null until a run has been recorded.
  List<double>? troubleFor(String id) => _trouble[id];

  /// Milliseconds spent playing per local date ("2026-12-09"); see practice_time.dart.
  Map<String, int> get practiceDays => _days;

  /// Reads the saved progress. The first time (no file yet) the library's
  /// existing best scores are carried over as [legacyBests].
  Future<void> load({Directory? dir, Map<String, double> legacyBests = const {}}) async {
    dir ??= await getApplicationSupportDirectory();
    final file = File('${dir.path}/progress.json');
    var fresh = true;
    if (await file.exists()) {
      try {
        _read(jsonDecode(await file.readAsString()) as Map<String, dynamic>);
        fresh = false;
      } catch (e) {
        debugPrint('Progress file unreadable, set aside as progress.json.bad: $e');
        try {
          await file.rename('${file.path}.bad');
        } catch (_) {}
      }
    }
    if (fresh) legacyBest = migrateLegacyBests(legacyBests);
    _file = file;
    loaded = true;
    notifyListeners();
    await _save();
  }

  void _read(Map<String, dynamic> data) {
    final runs = (data['runs'] as Map<String, dynamic>? ?? {}).map((id, list) =>
        MapEntry(id, [for (final r in list as List) RunRecord.fromJson(r as Map<String, dynamic>)]));
    // Anything recorded before the file finished loading goes after it.
    _runs.forEach((id, added) => runs.putIfAbsent(id, () => []).addAll(added));
    final trouble = (data['trouble'] as Map<String, dynamic>? ?? {})
        .map((id, list) => MapEntry(id, [for (final v in list as List) (v as num).toDouble()]));
    _trouble.forEach((id, added) => trouble.putIfAbsent(id, () => added));
    final days = (data['days'] as Map<String, dynamic>? ?? {}).map((day, ms) => MapEntry(day, (ms as num).toInt()));
    _days.forEach((day, ms) => days[day] = (days[day] ?? 0) + ms);
    final legacy = (data['legacyBest'] as Map<String, dynamic>? ?? {}).map((id, v) => MapEntry(id, (v as num).toDouble()));
    // Everything parsed: only now replace what's in memory, so a file that's
    // bad halfway through leaves nothing half-read.
    _runs
      ..clear()
      ..addAll(runs);
    _trouble
      ..clear()
      ..addAll(trouble);
    _days
      ..clear()
      ..addAll(days);
    legacyBest = legacy;
  }

  Map<String, Object?> toJson() => {
        'version': 1,
        'runs': _runs.map((id, list) => MapEntry(id, [for (final r in list) r.toJson()])),
        'trouble': _trouble.map((id, list) => MapEntry(id, [for (final v in list) (v * 100).round() / 100])),
        'days': _days,
        'legacyBest': legacyBest,
      };

  /// Adds a finished or stopped run to [id]'s history. [barErrors] (missed
  /// plus wrong notes per bar) and [barsPlayed] update its trouble tally.
  Future<void> addRun(String id, RunRecord run, {List<int>? barErrors, List<bool>? barsPlayed}) {
    _runs[id] = compactRuns([...runsFor(id), run]);
    if (barErrors != null && barsPlayed != null) {
      _trouble[id] = addRunTrouble(_trouble[id], errors: barErrors, played: barsPlayed);
    }
    return _changed();
  }

  /// Updates [id]'s trouble tally from a pass too short to keep as a run.
  Future<void> addTrouble(String id, {required List<int> barErrors, required List<bool> barsPlayed}) {
    _trouble[id] = addRunTrouble(_trouble[id], errors: barErrors, played: barsPlayed);
    return _changed();
  }

  /// Counts a stretch of playing that ended at [end]. Kept in memory only (it's
  /// called on every key press); [savePracticeTime] writes it out.
  void addPracticeTime(DateTime end, Duration played) => addPlayedTime(_days, end, played);

  /// Saves the practice time and refreshes anything showing it.
  Future<void> savePracticeTime() {
    pruneDays(_days);
    return _changed();
  }

  /// Adds history exported on another device ([toJson]): runs not already here, the larger practice
  /// time per day and the higher old best, and trouble tallies for songs that have none here.
  /// Importing the same file twice changes nothing.
  Future<void> merge(Map<String, dynamic> data) {
    final other = ProgressStore().._read(data);
    other._runs.forEach((id, runs) {
      final mine = runsFor(id);
      // By the millisecond, as saved: runs recorded since launch also carry microseconds.
      final seen = {for (final r in mine) r.at.millisecondsSinceEpoch};
      final merged = [...mine, ...runs.where((r) => !seen.contains(r.at.millisecondsSinceEpoch))]
        ..sort((a, b) => a.at.compareTo(b.at));
      _runs[id] = compactRuns(merged);
    });
    other._trouble.forEach((id, t) => _trouble.putIfAbsent(id, () => t));
    other._days.forEach((day, ms) => _days[day] = max(_days[day] ?? 0, ms));
    other.legacyBest.forEach((id, best) => legacyBest[id] = max(legacyBest[id] ?? 0, best));
    return _changed();
  }

  /// Drops everything kept for a song that was removed from the library.
  Future<void> forget(String id) {
    _runs.remove(id);
    _trouble.remove(id);
    legacyBest.remove(id);
    return _changed();
  }

  Future<void> _changed() {
    notifyListeners();
    return _save();
  }

  Future<void> _saving = Future.value();
  Future<void>? _queued; // a write that hasn't read the data yet, so it will include any change made now

  /// One write at a time, as in SongLibrary, and one write for changes made
  /// together (a finished run saves its record and the practice time). A
  /// failed write is only logged.
  ///
  /// Turning the whole history into JSON takes a few ms once there are many
  /// runs, and a run ends on a frame that is also starting the next pass. So
  /// that waits for a timer (like setTimeout 0 in JS), which lets the frame be
  /// drawn first.
  Future<void> _save() {
    final file = _file;
    if (file == null) return Future.value(); // not loaded yet: load() merges and saves
    return _queued ??= _saving = _saving
        .then((_) => Future(() {
              _queued = null;
              return file.writeAsString(jsonEncode(toJson()));
            }))
        .then((_) {}, onError: (Object e) => debugPrint('Progress save failed: $e'));
  }
}

/// The library's single "best" per song, as carried into the progress file the
/// first time it's created. Songs never finished have nothing to carry.
Map<String, double> migrateLegacyBests(Map<String, double?> bests) => {
      for (final e in bests.entries)
        if (e.value != null) e.key: e.value!,
    };
