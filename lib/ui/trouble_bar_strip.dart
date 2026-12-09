import 'package:material_ui/material_ui.dart';

import '../practice/practice_session.dart';
import '../progress/progress_store.dart';
import '../progress/trouble.dart';
import 'bar_map.dart';

/// The bar strip, tinted where earlier runs went wrong, with a button that
/// loops the weakest few bars.
class TroubleBarStrip extends StatelessWidget {
  const TroubleBarStrip({super.key, required this.session, required this.progress, required this.songId});
  final PracticeSession session;
  final ProgressStore progress;
  final String songId;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: progress, // a saved run updates the tint straight away
      builder: (context, _) {
        final trouble = progress.troubleFor(songId);
        final usable = trouble != null && trouble.length == session.score.measures.length;
        final weakest = usable ? weakestBars(trouble) : null;
        void loopWeakest() {
          session.setLoop(on: true, start: weakest!.start, end: weakest.end);
          session.seekMeasure(weakest.start); // stop and go there, wherever the playhead was
        }
        return Row(children: [
          Expanded(child: BarMap(session: session, trouble: usable ? troubleLevels(trouble) : null)),
          if (weakest != null)
            MediaQuery.sizeOf(context).width < 700
                ? IconButton(
                    tooltip: 'Loop weakest bars',
                    icon: const Icon(Icons.track_changes),
                    onPressed: loopWeakest,
                  )
                : TextButton.icon(
                    icon: const Icon(Icons.track_changes),
                    label: const Text('Loop weakest bars'),
                    onPressed: loopWeakest,
                  ),
        ]);
      },
    );
  }
}
