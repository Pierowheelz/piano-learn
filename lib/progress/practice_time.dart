/// Practice time per calendar day, as a map from a local date ("2026-12-09")
/// to milliseconds spent playing. Plain functions over a plain map, so they
/// test without the app.
library;

String dayKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Adds a stretch of playing that ended at [end] to [days], split at midnight
/// if it began the day before.
void addPlayedTime(Map<String, int> days, DateTime end, Duration played) {
  var left = played;
  while (left > Duration.zero) {
    final midnight = DateTime(end.year, end.month, end.day);
    final sinceMidnight = end.difference(midnight);
    // Exactly midnight belongs to the day that just ended.
    final part = sinceMidnight == Duration.zero || left <= sinceMidnight ? left : sinceMidnight;
    final day = sinceMidnight == Duration.zero ? midnight.subtract(const Duration(hours: 12)) : end;
    days[dayKey(day)] = (days[dayKey(day)] ?? 0) + part.inMilliseconds;
    left -= part;
    end = sinceMidnight == Duration.zero ? midnight.subtract(part) : midnight;
  }
}

/// The last [count] days up to and including [today], oldest first.
List<({DateTime day, int ms})> lastDays(Map<String, int> days, DateTime today, int count) => [
      for (var i = count - 1; i >= 0; i--)
        // Calendar arithmetic (day - i), not minus 24 hours: safe across daylight saving.
        (day: DateTime(today.year, today.month, today.day - i), ms: days[dayKey(DateTime(today.year, today.month, today.day - i))] ?? 0),
    ];

/// Days in a row with at least [minMs] of practice, ending today, or
/// yesterday if today's practice hasn't happened yet.
int practiceStreak(Map<String, int> days, DateTime today, {int minMs = 60000}) {
  bool practised(int back) => (days[dayKey(DateTime(today.year, today.month, today.day - back))] ?? 0) >= minMs;
  var back = practised(0) ? 0 : 1, streak = 0;
  while (practised(back++)) {
    streak++;
  }
  return streak;
}

/// Drops all but the newest [keep] days (date keys sort as text).
void pruneDays(Map<String, int> days, {int keep = 400}) {
  if (days.length <= keep) return;
  final old = (days.keys.toList()..sort()).take(days.length - keep).toList();
  old.forEach(days.remove);
}

/// "0 min", "<1 min", "25 min", "1 h 05 min".
String formatPracticeTime(int ms) {
  final minutes = (ms / 60000).round();
  if (ms > 0 && minutes == 0) return '<1 min';
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} h ${(minutes % 60).toString().padLeft(2, '0')} min';
}
