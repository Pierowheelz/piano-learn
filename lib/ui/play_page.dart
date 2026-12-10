import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../exercises/exercises.dart';
import '../exercises/sight_reading.dart';
import '../library/song_library.dart';
import '../library/song_query.dart';
import '../notation/score_view.dart';
import '../practice/dynamics_judge.dart';
import '../practice/feedback_settings.dart';
import '../practice/practice_session.dart';
import '../practice/timing.dart';
import '../progress/run_recorder.dart';
import '../score/fingering.dart';
import '../score/score.dart';
import 'connection_panel.dart';
import 'free_play_page.dart' show computerKeyboardAsPiano;
import 'keep_screen_on.dart';
import 'practice_settings.dart';
import 'song_progress.dart';
import 'trouble_bar_strip.dart';
import 'versions_menu.dart';

/// What the practice screen plays: a library song or a generated exercise.
class PlaySource {
  PlaySource({
    required this.id,
    required this.title,
    this.subtitle,
    required this.load,
    this.onOpen,
    this.onFinished,
    this.song,
    this.next,
    this.barHistory = true,
    this.drill = false,
  });

  /// A song from the library (favourite button, best score saved on the song).
  factory PlaySource.song(AppServices services, SongEntry song) => PlaySource(
        id: song.id,
        title: song.title,
        subtitle: song.composer,
        song: song,
        load: () => services.library.loadScore(song),
        onFinished: (acc) => services.library.recordResult(song, acc),
      );

  /// A scale, arpeggio or warm-up.
  factory PlaySource.exercise(AppServices services, ExerciseSpec spec) => PlaySource(
        id: spec.id,
        title: spec.title,
        subtitle: spec.subtitle,
        load: () async => spec.build(),
        onOpen: () => services.exercises.markPlayed(spec.id),
        onFinished: (acc) => services.exercises.recordResult(spec.id, acc),
        drill: spec.kind.group == ExerciseGroup.scales,
      );

  /// A generated sight-reading piece; "New piece" makes another at the same level.
  factory PlaySource.sightReading(AppServices services, SightReadingSpec spec) => PlaySource(
        id: spec.id,
        title: spec.title,
        subtitle: spec.subtitle,
        load: () async => spec.build(),
        onOpen: () => services.exercises.markPlayed(spec.id),
        onFinished: (acc) => services.exercises.recordResult(spec.id, acc),
        next: () => PlaySource.sightReading(services, spec.next()),
        barHistory: false,
      );

  /// Key for the run history (lib/progress/).
  final String id;

  /// Whether this id is always the same music, so trouble can be tallied per
  /// bar. Not for sight reading: every piece at a level shares one id.
  final bool barHistory;

  /// Scales and arpeggios: open looping.
  final bool drill;

  final String title;
  final String? subtitle;
  final Future<Score> Function() load;

  /// Called when the page opens this source (e.g. to count a play).
  final VoidCallback? onOpen;
  final void Function(double accuracy)? onFinished;
  final SongEntry? song;

  /// Makes the next piece to play, if this kind of source has one.
  final PlaySource Function()? next;
}

/// Loads a song or exercise, then shows the practice screen.
class PlayPage extends StatefulWidget {
  const PlayPage({super.key, required this.services, required this.source});
  final AppServices services;
  final PlaySource source;

  @override
  State<PlayPage> createState() => _PlayPageState();
}

class _PlayPageState extends State<PlayPage> with TickerProviderStateMixin {
  late PlaySource _source = widget.source;
  PracticeSession? _session;
  RunRecorder? _recorder; // saves each run to the history
  Map<int, int> _fingers = const {};
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // After this frame: called from initState, this would otherwise notify
    // listeners (the practice section's best scores) in the middle of a build.
    Future.microtask(() => _source.onOpen?.call());
    try {
      final source = _source;
      final Score score = await source.load();
      if (!mounted || source != _source) return;
      final fingers = suggestFingering(score);
      final previous = _session;
      final session = PracticeSession(
        score: score,
        keyboard: widget.services.keyboard,
        metronome: widget.services.metronome,
        sound: widget.services.sound,
        vsync: this,
      )
        ..playAlong = widget.services.playAlong
        ..chordMode = widget.services.chordMode;
      // An exercise's best is for the hands it's written for, not a one-hand run of it.
      session.onFinished = (acc) {
        final offStaff = switch (session.hands) { Hands.both => -1, Hands.right => 1, Hands.left => 0 };
        if (session.chordsActive) return; // chord practice has bests of its own, in the run history
        if (source.song != null || score.notes.every((n) => n.staff != offStaff)) source.onFinished?.call(acc);
      };
      // A new piece keeps the settings you were practising with.
      if (previous != null) {
        session
          ..setMode(previous.mode)
          ..setSpeed(previous.speed, custom: previous.customSpeed)
          ..setHands(previous.hands)
          ..setMetronome(previous.metronomeOn);
        _recorder?.dispose(); // before its session: saves a run that's still going
        previous.dispose();
      } else {
        // Opens in Wait mode, ready: the first expected note starts the run.
        session.setMode(PracticeMode.wait);
        if (source.drill) session.setLoop(on: true);
      }
      setState(() {
        _fingers = fingers;
        _session = session;
      });
      _recorder = RunRecorder(session,
          songId: source.id, store: widget.services.progress, trackBars: source.barHistory, feedback: widget.services.feedback);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// Swaps in the source's next piece (sight reading).
  void _next() {
    final next = _source.next?.call();
    if (next == null) return;
    setState(() {
      _source = next;
      _error = null;
    });
    _load();
  }

  @override
  void dispose() {
    _recorder?.dispose(); // before the session: saves a run that's still going
    _session?.dispose();
    super.dispose();
  }

  /// Switches to another variant of this song.
  void _switchTo(SongEntry song) {
    if (song == _source.song) return;
    widget.services.library.markPlayed(song);
    Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => PlayPage(services: widget.services, source: PlaySource.song(widget.services, song))));
  }

  /// The title, which opens a menu of the song's other versions when it has some.
  Widget _title() {
    final song = _source.song;
    if (song == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_source.title),
        if (_source.subtitle != null) Text(_source.subtitle!, style: Theme.of(context).textTheme.bodySmall),
      ]);
    }
    final variants = variantsOf(widget.services.library.songs, song);
    final subtitle = [?song.composer, if (variants.length > 1) variantLabel(song, variants)].join(' · ');
    final header = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(song.title),
      if (subtitle.isNotEmpty) Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
    ]);
    if (variants.length < 2) return header;
    return VersionsMenu(
      variants: variants,
      current: song,
      onPick: _switchTo,
      builder: (context, controller) => InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => controller.isOpen ? controller.close() : controller.open(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: header),
            const Icon(Icons.arrow_drop_down),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final song = _source.song;
    final canNext = _source.next != null;
    return KeepScreenOn(child: Scaffold(
      appBar: AppBar(
        title: ListenableBuilder(listenable: widget.services.library, builder: (_, _) => _title()),
        actions: [
          if (canNext)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.casino_outlined),
                label: const Text('New piece'),
                onPressed: _next,
              ),
            ),
          if (song != null)
            ListenableBuilder(
              listenable: widget.services.library,
              builder: (context, _) {
                final fav = song.favourite;
                return IconButton(
                  tooltip: fav ? 'Remove from favourites' : 'Add to favourites',
                  icon: Icon(fav ? Icons.favorite : Icons.favorite_border, color: fav ? Colors.pink : null),
                  onPressed: () => widget.services.library.toggleFavourite(song),
                );
              },
            ),
          IconButton(
            tooltip: 'Progress',
            icon: const Icon(Icons.insights),
            onPressed: () => showSongProgress(
              context,
              progress: widget.services.progress,
              songId: _source.id,
              title: _source.title,
              barLabel: session == null ? null : (i) => session.score.measures[i].number,
            ),
          ),
          IconButton(
            tooltip: 'Practice settings (fingering, timing and dynamics feedback)',
            icon: const Icon(Icons.tune),
            onPressed: () async {
              // Calibration taps go to the keyboard too: keep them out of the run.
              final s = _session;
              if (s?.running ?? false) s!.pause(); // an armed run stays armed, just muted
              s?.inputMuted = true;
              await showPracticeSettings(context, widget.services);
              s?.inputMuted = false;
            },
          ),
          ThemeToggle(widget.services),
          ConnectionChip(midi: widget.services.midi),
          const SizedBox(width: 16),
        ],
      ),
      endDrawer: ConnectionPanel(midi: widget.services.midi),
      body: _error != null
          ? Center(child: Text('Could not open this ${song != null ? 'song' : 'exercise'}:\n$_error', textAlign: TextAlign.center))
          : session == null
              ? const Center(child: CircularProgressIndicator())
              : _PracticeBody(
                  key: ObjectKey(session),
                  session: session,
                  services: widget.services,
                  fingers: _fingers,
                  songId: _source.id,
                  onNext: canNext ? _next : null,
                ),
    ));
  }
}

class _PracticeBody extends StatelessWidget {
  const _PracticeBody({super.key, required this.session, required this.services, required this.fingers, required this.songId, this.onNext});
  final String songId;
  final PracticeSession session;
  final AppServices services;
  final Map<int, int> fingers;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = NoteColors(
      ink: scheme.onSurface,
      hit: dark ? Colors.greenAccent.shade400 : Colors.green.shade600,
      missed: scheme.onSurface.withValues(alpha: 0.3),
      wrong: Colors.red.shade600,
      cursor: scheme.primary.withValues(alpha: 0.45),
      loop: scheme.tertiary,
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): session.togglePlay,
        const SingleActivator(LogicalKeyboardKey.home): session.restart,
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, e) => computerKeyboardAsPiano(services, e),
        child: Column(children: [
          _Toolbar(session: session, services: services),
          const Divider(height: 1),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Stack(fit: StackFit.expand, children: [
                ValueListenableBuilder(
                  valueListenable: services.showFingering,
                  builder: (context, show, _) =>
                      ScoreView(session: session, colors: colors, fingers: fingers, showFingering: show, feedback: services.feedback),
                ),
                _Overlay(session: session, feedback: services.feedback, onNext: onNext),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
            child: SizedBox(height: 36, child: TroubleBarStrip(session: session, progress: services.progress, songId: songId)),
          ),
        ]),
      ),
    );
  }
}

class _Toolbar extends StatefulWidget {
  const _Toolbar({required this.session, required this.services});
  final PracticeSession session;
  final AppServices services;

  @override
  State<_Toolbar> createState() => _ToolbarState();
}

class _ToolbarState extends State<_Toolbar> {
  // The session reports every key press, and building all the buttons again
  // for each one is wasted work while playing. Flutter skips a child that is
  // the very same widget object as before (like a memoised React element), so
  // the buttons are kept until something they show changes.
  Object? _showing;
  Widget? _buttons;

  @override
  Widget build(BuildContext context) {
    final s = widget.session, services = widget.services;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final stats = s.stats;
        const gap = SizedBox(width: 12);
        final showing = (
          s, services, s.state, s.mode, s.speed, s.customSpeed, s.hands, s.playAlong, s.chordMode, //
          s.hasChords, s.metronomeOn, s.loopOn, s.loopStart, s.loopEnd, s.currentBpm,
        );
        if (showing != _showing) {
          _showing = showing;
          _buttons = _ToolbarButtons(session: s, services: services);
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(children: [
            _buttons!,
            if (s.mode != PracticeMode.listen) ...[
              const SizedBox(width: 24),
              Text('✓ ${stats.hit}', style: TextStyle(fontSize: 18, color: Colors.green.shade500)),
              gap,
              Text('✗ ${stats.missed}', style: TextStyle(fontSize: 18, color: Theme.of(context).colorScheme.outline)),
              gap,
              Text('● ${stats.wrong}', style: TextStyle(fontSize: 18, color: Colors.red.shade400)),
            ],
          ]),
        );
      },
    );
  }
}

/// The toolbar's buttons: everything but the note counts.
class _ToolbarButtons extends StatelessWidget {
  const _ToolbarButtons({required this.session, required this.services});
  final PracticeSession session;
  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final s = session;
    const gap = SizedBox(width: 12);
    final bpm = s.currentBpm;
    return Row(children: [
      IconButton.filled(
        iconSize: 30,
        tooltip: s.running
            ? 'Pause (Space)'
            : s.state == SessionState.armed
                ? 'Count in (Space)'
                : 'Play (Space)',
        icon: Icon(s.running
            ? Icons.pause
            : s.state == SessionState.armed
                ? Icons.timer_outlined
                : Icons.play_arrow),
        onPressed: s.togglePlay,
      ),
      IconButton(tooltip: 'Back to start', icon: const Icon(Icons.replay), onPressed: s.restart),
      gap,
      SegmentedButton<PracticeMode>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: PracticeMode.tempo, icon: Icon(Icons.speed), label: Text('Tempo')),
          ButtonSegment(value: PracticeMode.wait, icon: Icon(Icons.hourglass_bottom), label: Text('Wait')),
          ButtonSegment(
            value: PracticeMode.listen,
            icon: Tooltip(message: 'Hear the song played for you', child: Icon(Icons.headphones)),
            label: Text('Listen'),
          ),
        ],
        selected: {s.mode},
        onSelectionChanged: (v) => s.setMode(v.first),
      ),
      gap,
      _Menu<double>(
        icon: Icons.slow_motion_video,
        label: '${(s.speed * 100).round()}%',
        tooltip: 'Speed',
        value: s.customSpeed ? _customSpeed : s.speed,
        items: {0.25: '25%', 0.5: '50%', 0.75: '75%', 0.9: '90%', 1.0: '100%', _customSpeed: 'Custom…'},
        onSelected: (v) => v == _customSpeed ? s.setSpeed(s.speed, custom: true) : s.setSpeed(v),
      ),
      if (s.customSpeed) ...[
        const SizedBox(width: 8),
        // Follows the playhead, so it keeps up with tempo changes while playing.
        ValueListenableBuilder(
          valueListenable: s.tick,
          builder: (_, _, _) => _BpmField(bpm: s.currentBpm, onSubmitted: s.setBpm),
        ),
      ],
      if (s.score.staffCount == 2) ...[
        gap,
        _Menu<Hands>(
          icon: Icons.back_hand_outlined,
          label: switch (s.hands) { Hands.both => 'Both hands', Hands.left => 'Left hand', Hands.right => 'Right hand' },
          tooltip: 'Hands',
          value: s.hands,
          items: const {Hands.both: 'Both hands', Hands.right: 'Right hand only', Hands.left: 'Left hand only'},
          onSelected: s.setHands,
        ),
        const SizedBox(width: 8),
        FilterChip(
          avatar: const Icon(Icons.piano_outlined),
          label: const Text('Play along'),
          tooltip: s.canPlayAlong
              ? 'The app plays the other hand while you practise this one'
              : s.mode == PracticeMode.listen
                  ? 'Play along works in Tempo and Wait modes'
                  : 'Pick one hand to have the app play the other',
          selected: s.playAlong && s.canPlayAlong,
          onSelected: s.canPlayAlong
              ? (on) {
                  s.setPlayAlong(on);
                  services.playAlong = on;
                }
              : null,
        ),
      ],
      if (s.hasChords) ...[
        const SizedBox(width: 8),
        FilterChip(
          avatar: const Icon(Icons.queue_music),
          label: const Text('Chords'),
          tooltip: s.hands == Hands.right && s.score.staffCount == 2
              ? 'Chord practice is for the left hand: pick Both hands or Left hand'
              : 'Left hand: play any voicing of the chord symbols instead of the written notes',
          selected: s.chordMode,
          onSelected: (on) {
            s.setChordMode(on);
            services.chordMode = on;
          },
        ),
      ],
      gap,
      FilterChip(
        avatar: const Icon(Icons.timer_outlined),
        label: Text('$bpm bpm'),
        tooltip: 'Metronome',
        selected: s.metronomeOn,
        onSelected: s.setMetronome,
      ),
      gap,
      FilterChip(
        avatar: const Icon(Icons.repeat),
        label: Text(s.loopOn
            ? 'Bars ${s.score.measures[s.loopStart].number}–${s.score.measures[s.loopEnd].number}'
            : 'Loop'),
        tooltip: 'Repeat a section (drag the handles on the bar strip)',
        selected: s.loopOn,
        onSelected: (on) => s.setLoop(on: on),
      ),
    ]);
  }
}

/// The speed menu's "Custom…" item (not a real speed).
const _customSpeed = -1.0;

/// A typed-in tempo in bpm. Follows the playhead's tempo until you edit it;
/// Enter or tapping away applies it.
class _BpmField extends StatefulWidget {
  const _BpmField({required this.bpm, required this.onSubmitted});
  final int bpm;
  final ValueChanged<int> onSubmitted;

  @override
  State<_BpmField> createState() => _BpmFieldState();
}

class _BpmFieldState extends State<_BpmField> {
  late final _controller = TextEditingController(text: '${widget.bpm}');
  final _focus = FocusNode();
  bool _edited = false; // only a number you typed is applied, not one the tempo moved past

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _submit();
    });
  }

  @override
  void didUpdateWidget(_BpmField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _controller.text != '${widget.bpm}') _controller.text = '${widget.bpm}';
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _submit() {
    final v = int.tryParse(_controller.text);
    if (_edited && v != null && v > 0) {
      widget.onSubmitted(v);
    } else {
      _controller.text = '${widget.bpm}';
    }
    _edited = false;
  }

  @override
  Widget build(BuildContext context) {
    // Keys typed here are for the box, not the piano / Space shortcuts above it.
    // Editing keys (Backspace, arrows) still need the text shortcuts, so they sit inside.
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, _) => KeyEventResult.skipRemainingHandlers,
      child: SizedBox(
        width: 96,
        child: DefaultTextEditingShortcuts(
          child: TextField(
            controller: _controller,
            focusNode: _focus,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            textAlign: TextAlign.center,
            onChanged: (_) => _edited = true,
            decoration: const InputDecoration(isDense: true, suffixText: 'bpm', border: OutlineInputBorder()),
            // Not onSubmitted: Enter's default unfocus would run first and lose the page's focus.
            onEditingComplete: () => _focus.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild),
            onTapOutside: (_) => _focus.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild),
          ),
        ),
      ),
    );
  }
}

class _Menu<T> extends StatelessWidget {
  const _Menu({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.value,
    required this.items,
    required this.onSelected,
  });
  final IconData icon;
  final String label, tooltip;
  final T value;
  final Map<T, String> items;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      menuChildren: [
        for (final e in items.entries)
          MenuItemButton(
            leadingIcon: Icon(e.key == value ? Icons.check : null),
            onPressed: () => onSelected(e.key),
            child: Text(e.value),
          ),
      ],
      builder: (context, controller, _) => Tooltip(
        message: tooltip,
        child: OutlinedButton.icon(
          icon: Icon(icon),
          label: Text('$label ▾'),
          onPressed: () => controller.isOpen ? controller.close() : controller.open(),
        ),
      ),
    );
  }
}

/// Count-in numbers and the end-of-song result card.
class _Overlay extends StatelessWidget {
  const _Overlay({required this.session, required this.feedback, this.onNext});
  final PracticeSession session;
  final FeedbackSettings feedback;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([session, feedback.listenable]),
      builder: (context, _) {
        final theme = Theme.of(context);
        if (session.state == SessionState.countIn && session.countInBeatsLeft > 0) {
          return IgnorePointer(
            child: Align(
              alignment: const Alignment(0.95, 0.95), // bottom right: clear of the playing line and its chord symbols
              child: Text('${session.countInBeatsLeft}',
                  style: theme.textTheme.displayLarge?.copyWith(color: theme.colorScheme.primary)),
            ),
          );
        }
        final armed = session.state == SessionState.armed;
        if (armed || (session.state == SessionState.stopped && session.mode == PracticeMode.wait && session.tick.value == session.rangeStartTick)) {
          return IgnorePointer(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Text(armed ? 'Play the first note to start, or tap again to count in' : 'Play the first note to start',
                  style: theme.textTheme.titleMedium),
            ),
          );
        }
        if (session.state != SessionState.finished) return const SizedBox.shrink();
        final s = session.stats;
        final pct = (session.accuracy * 100).round();
        return Center(
          child: Card(
            elevation: 6,
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('$pct%', style: theme.textTheme.displayMedium),
                const SizedBox(height: 8),
                Text('${s.hit} of ${s.total} notes correct · ${s.missed} missed · ${s.wrong} wrong'),
                ...feedbackLines(session, feedback).map((l) => Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(l.text, style: l.muted ? theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant) : null),
                    )),
                const SizedBox(height: 20),
                Wrap(spacing: 12, runSpacing: 8, alignment: WrapAlignment.center, children: [
                  if (onNext != null)
                    OutlinedButton.icon(onPressed: session.restart, icon: const Icon(Icons.replay), label: const Text('Play again'))
                  else
                    FilledButton.icon(onPressed: session.restart, icon: const Icon(Icons.replay), label: const Text('Play again')),
                  if (onNext != null)
                    FilledButton.icon(onPressed: onNext, icon: const Icon(Icons.casino_outlined), label: const Text('New piece')),
                ]),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// The result card's timing and dynamics lines; none with both switched off.
List<({String text, bool muted})> feedbackLines(PracticeSession session, FeedbackSettings feedback) {
  // The notes the card's score counts: this hand choice, inside the play range.
  bool inRun(ScoreNote n) => session.counts(n) && n.onset >= session.rangeStartTick && n.onset < session.rangeEndTick;
  final notes = {for (final n in session.score.notes) n.id: n};
  final hits = session.performance.values.where((h) => inRun(notes[h.id]!));
  final timing = feedback.timing.value && session.mode == PracticeMode.tempo
      ? summarizeTiming(hits, latency: feedback.latencySeconds)
      : null;
  final dynamics = feedback.dynamics.value ? DynamicsJudge.of(session.score).judge(session.performance, inRun) : null;
  return [
    if (timing != null) ...[
      (text: 'Timing: ${timing.countsText} · ${timing.typicalText}', muted: false),
      if (feedback.latencyMs.value == 0) (text: 'Latency not calibrated yet: see Practice settings in the top bar.', muted: true),
    ],
    if (dynamics != null) ...[for (final l in dynamics.lines) (text: l, muted: false)],
  ];
}
