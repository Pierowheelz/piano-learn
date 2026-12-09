import 'package:material_ui/material_ui.dart';

import '../progress/practice_time.dart';
import '../progress/progress_store.dart';

/// App-bar button showing today's practice time; opens the last 7 and 30 days.
class PracticeTimeButton extends StatelessWidget {
  const PracticeTimeButton({super.key, required this.progress});
  final ProgressStore progress;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: progress,
      builder: (context, _) {
        final today = progress.practiceDays[dayKey(DateTime.now())] ?? 0;
        void open() => showDialog<void>(context: context, builder: (_) => _PracticeStatsDialog(progress: progress));
        // Icon only where the app bar is tight (tablet in portrait).
        if (MediaQuery.sizeOf(context).width < 700) {
          return IconButton(
            tooltip: 'Practice time: today ${formatPracticeTime(today)}',
            icon: const Icon(Icons.schedule),
            onPressed: open,
          );
        }
        return Tooltip(
          message: 'Practice time',
          child: TextButton.icon(
            icon: const Icon(Icons.schedule),
            label: Text('Today ${formatPracticeTime(today)}'),
            onPressed: open,
          ),
        );
      },
    );
  }
}

class _PracticeStatsDialog extends StatelessWidget {
  const _PracticeStatsDialog({required this.progress});
  final ProgressStore progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final now = DateTime.now();
    final days = progress.practiceDays;
    final week = lastDays(days, now, 7), month = lastDays(days, now, 30);
    int total(List<({DateTime day, int ms})> d) => d.fold(0, (sum, e) => sum + e.ms);
    final streak = practiceStreak(days, now);
    final daysPractised = month.where((d) => d.ms >= 60000).length;

    return AlertDialog(
      title: const Text('Practice time'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('Today ${formatPracticeTime(week.last.ms)}', style: theme.textTheme.headlineSmall),
            Text(
              streak == 0 ? 'Time spent playing in Tempo and Wait modes.' : '$streak ${streak == 1 ? 'day' : 'days'} in a row',
              style: muted,
            ),
            const SizedBox(height: 20),
            Text('Last 7 days · ${formatPracticeTime(total(week))}', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            _DayBars(days: week, labelled: true),
            const SizedBox(height: 20),
            Text(
              'Last 30 days · ${formatPracticeTime(total(month))} · practised on $daysPractised ${daysPractised == 1 ? 'day' : 'days'}',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            _DayBars(days: month, labelled: false),
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

/// One column per day, as tall as that day's share of the busiest day.
class _DayBars extends StatelessWidget {
  const _DayBars({required this.days, required this.labelled});
  final List<({DateTime day, int ms})> days;
  final bool labelled; // weekday and minutes on each column

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final most = days.fold(1, (m, d) => d.ms > m ? d.ms : m);
    const height = 72.0, weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      for (final d in days)
        Expanded(
          child: Tooltip(
            message: '${d.day.day}/${d.day.month}: ${formatPracticeTime(d.ms)}',
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (labelled) Text(d.ms == 0 ? '' : '${(d.ms / 60000).round()}', style: small),
              Container(
                height: d.ms == 0 ? 2 : 2 + (height - 2) * d.ms / most,
                margin: EdgeInsets.symmetric(horizontal: labelled ? 6 : 1.5),
                decoration: BoxDecoration(
                  color: d.ms == 0 ? theme.colorScheme.outlineVariant : theme.colorScheme.primary,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                ),
              ),
              if (labelled) Padding(padding: const EdgeInsets.only(top: 4), child: Text(weekdays[d.day.weekday - 1], style: small)),
            ]),
          ),
        ),
    ]);
  }
}
