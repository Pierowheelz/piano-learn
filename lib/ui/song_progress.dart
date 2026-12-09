import 'package:material_ui/material_ui.dart';

import '../practice/practice_session.dart' show Hands, PracticeMode;
import '../progress/progress_store.dart';
import '../progress/run_record.dart';

/// Opens a song's progress: its best result at each speed, and recent runs.
/// [barLabel] turns a bar index into the number printed in the score.
Future<void> showSongProgress(
  BuildContext context, {
  required ProgressStore progress,
  required String songId,
  required String title,
  String Function(int index)? barLabel,
}) =>
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Progress · $title'),
        content: SizedBox(
          width: 620,
          // Rebuilds when a run is saved while the dialog is open.
          child: ListenableBuilder(
            listenable: progress,
            builder: (context, _) => _SongProgress(
              runs: progress.runsFor(songId),
              legacyBest: progress.legacyBest[songId],
              barLabel: barLabel ?? (i) => '${i + 1}',
            ),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );

String modeLabel(PracticeMode m) => switch (m) {
      PracticeMode.tempo => 'Tempo',
      PracticeMode.wait => 'Wait',
      PracticeMode.listen => 'Listen',
    };

String handsLabel(Hands h, {bool chords = false}) =>
    switch (h) { Hands.both => 'Both hands', Hands.right => 'Right hand', Hands.left => 'Left hand' } +
    (chords ? ', chords' : '');

String _percent(double v) => '${(v * 100).round()}%';

String _when(DateTime t) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final now = DateTime.now();
  final time = '${t.hour}:${t.minute.toString().padLeft(2, '0')}';
  if (t.year == now.year && t.month == now.month && t.day == now.day) return 'Today $time';
  return '${t.day} ${months[t.month - 1]}${t.year == now.year ? '' : ' ${t.year}'} $time';
}

String _duration(int seconds) => seconds < 60 ? '${seconds}s' : '${seconds ~/ 60}m ${(seconds % 60).toString().padLeft(2, '0')}s';

class _SongProgress extends StatelessWidget {
  const _SongProgress({required this.runs, required this.legacyBest, required this.barLabel});
  final List<RunRecord> runs;
  final double? legacyBest;
  final String Function(int) barLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final bests = bestBySetting(runs);
    final recent = runs.reversed.take(30).toList();
    Widget cell(String s, [TextStyle? style]) =>
        Padding(padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 6), child: Text(s, style: style));

    return SingleChildScrollView(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text('Best whole-song run at each speed', style: theme.textTheme.titleSmall),
        const SizedBox(height: 6),
        if (bests.isEmpty)
          Text('No finished run yet. Play the song through to the end to see it here.', style: muted)
        else
          Table(
            defaultColumnWidth: const IntrinsicColumnWidth(),
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              TableRow(children: [for (final h in ['Speed', 'Mode', 'Hands', 'Best', 'Runs', 'Best set']) cell(h, muted)]),
              for (final b in bests)
                TableRow(children: [
                  cell(_percent(b.best.speed), const TextStyle(fontWeight: FontWeight.bold)),
                  cell(modeLabel(b.best.mode)),
                  cell(handsLabel(b.best.hands, chords: b.best.chords)),
                  cell(_percent(b.best.accuracy),
                      TextStyle(fontWeight: FontWeight.bold, color: b.best.accuracy >= 0.9 ? Colors.green : null)),
                  cell('${b.runs}'),
                  cell(_when(b.best.at), muted),
                ]),
            ],
          ),
        if (legacyBest case final best?) ...[
          const SizedBox(height: 6),
          Text('Best before run history was kept: ${_percent(best)} (speed and mode weren\'t recorded).', style: muted),
        ],
        const SizedBox(height: 20),
        Text('Recent runs', style: theme.textTheme.titleSmall),
        const SizedBox(height: 6),
        if (recent.isEmpty)
          Text('Nothing recorded yet.', style: muted)
        else
          for (final r in recent)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 112, child: Text(_when(r.at), style: muted)),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text([
                      modeLabel(r.mode),
                      _percent(r.speed),
                      handsLabel(r.hands, chords: r.chords),
                      r.wholeSong
                          ? 'Whole song'
                          : r.loopStart == r.loopEnd
                              ? 'Bar ${barLabel(r.loopStart!)}'
                              : 'Bars ${barLabel(r.loopStart!)}–${barLabel(r.loopEnd!)}',
                      if (!r.complete) 'stopped early',
                    ].join(' · ')),
                    Text(
                      '${r.hit} of ${r.complete ? r.total : r.hit + r.missed} correct · ${r.missed} missed · '
                      '${r.wrong} wrong · ${_duration(r.seconds)}',
                      style: muted,
                    ),
                    if (r.timing case final t?) Text('Timing: ${t.countsText} · ${t.typicalText}', style: muted),
                  ]),
                ),
                const SizedBox(width: 12),
                Text(_percent(r.accuracy), style: theme.textTheme.titleMedium),
              ]),
            ),
      ]),
    );
  }
}
