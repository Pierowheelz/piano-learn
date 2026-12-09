import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Best score, play count and last played time per exercise id
/// ([ExerciseSpec.id] / [SightReadingSpec.id]), saved in preferences.
class ExerciseProgress extends ChangeNotifier {
  ExerciseProgress(this._prefs) {
    try {
      final raw = jsonDecode(_prefs.getString(_key) ?? '{}') as Map<String, Object?>;
      for (final MapEntry(:key, :value) in raw.entries) {
        final m = value as Map<String, Object?>;
        _records[key] = ExerciseRecord(
          best: (m['best'] as num?)?.toDouble(),
          plays: (m['plays'] as num?)?.toInt() ?? 0,
          lastPlayed: DateTime.tryParse(m['lastPlayed'] as String? ?? ''),
        );
      }
    } catch (_) {
      // Corrupt data: start afresh rather than fail to open the app.
    }
  }

  static const _key = 'exerciseProgress';
  final SharedPreferences _prefs;
  final _records = <String, ExerciseRecord>{};

  ExerciseRecord? operator [](String id) => _records[id];

  /// Every exercise played at least once, most recent first.
  List<(String id, ExerciseRecord record)> get recent =>
      [for (final e in _records.entries) if (e.value.lastPlayed != null) (e.key, e.value)]
        ..sort((a, b) => b.$2.lastPlayed!.compareTo(a.$2.lastPlayed!));

  void markPlayed(String id) {
    final r = _records[id] ?? const ExerciseRecord();
    _records[id] = ExerciseRecord(best: r.best, plays: r.plays + 1, lastPlayed: DateTime.now());
    _save();
  }

  void recordResult(String id, double accuracy) {
    final r = _records[id] ?? const ExerciseRecord();
    if ((r.best ?? -1) >= accuracy) return;
    _records[id] = ExerciseRecord(best: accuracy, plays: r.plays, lastPlayed: r.lastPlayed ?? DateTime.now());
    _save();
  }

  void _save() {
    notifyListeners();
    _prefs.setString(_key, jsonEncode({
      for (final MapEntry(:key, :value) in _records.entries)
        key: {'best': value.best, 'plays': value.plays, 'lastPlayed': value.lastPlayed?.toIso8601String()},
    }));
  }
}

@immutable
class ExerciseRecord {
  const ExerciseRecord({this.best, this.plays = 0, this.lastPlayed});
  final double? best; // 0..1
  final int plays;
  final DateTime? lastPlayed;
}
