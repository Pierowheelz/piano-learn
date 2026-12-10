import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../midi/latency_probe.dart';
import '../midi/midi_connection.dart' show LinkState;
import '../practice/feedback_settings.dart';
import '../practice/timing.dart';
import 'free_play_page.dart' show computerKeyboardAsPiano;

/// The play page's settings panel: things you set once rather than per song.
/// Suggested fingering, the timing and dynamics feedback switches and the
/// input latency. Changes apply straight away and are remembered.
Future<void> showPracticeSettings(BuildContext context, AppServices services) => showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Practice settings'),
        content: SizedBox(width: 520, child: SingleChildScrollView(child: _SettingsBody(services))),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
      ),
    );

class _SettingsBody extends StatelessWidget {
  const _SettingsBody(this.services);
  final AppServices services;

  FeedbackSettings get fb => services.feedback;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return ListenableBuilder(
      listenable: Listenable.merge([fb.listenable, services.midi, services.showFingering]),
      builder: (context, _) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Suggested fingering'),
          subtitle: const Text('A finger number on every note (1 = thumb). Tapping a note shows its name and finger either way.'),
          value: services.showFingering.value,
          onChanged: services.setShowFingering,
        ),
        const Divider(height: 24),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Timing feedback'),
          subtitle: const Text('Tempo mode: a blue mark pointing left under notes played early, an orange one pointing '
              'right for late. Summed up at the end and in the history.'),
          value: fb.timing.value,
          onChanged: fb.setTiming,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Dynamics feedback'),
          subtitle: const Text('Shows p, f and hairpins: green once followed, orange if not. The result card adds '
              'hand balance and evenness.'),
          value: fb.dynamics.value,
          onChanged: fb.setDynamics,
        ),
        const Divider(height: 24),
        Text('Input latency: ${fb.latencyMs.value} ms', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          'Taken off every press before judging early or late (Bluetooth MIDI and the speakers add a delay). '
          'Not used when your first note starts a run with no metronome or play along: then you set the pulse.',
          style: muted,
        ),
        Slider(
          min: FeedbackSettings.latencyRange.min.toDouble(),
          max: FeedbackSettings.latencyRange.max.toDouble(),
          divisions: (FeedbackSettings.latencyRange.max - FeedbackSettings.latencyRange.min) ~/ 5,
          label: '${fb.latencyMs.value} ms',
          value: fb.latencyMs.value.toDouble(),
          onChanged: fb.timing.value ? (v) => fb.setLatency(v.round()) : null,
        ),
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilledButton.tonalIcon(
            icon: const Icon(Icons.av_timer),
            label: const Text('Calibrate…'),
            onPressed: fb.timing.value ? () => _calibrate(context) : null,
          ),
          Tooltip(
            message: 'Times a quiet note sent to the piano and back (needs a piano that echoes notes). '
                'Measures the MIDI link only; Calibrate also covers the speakers and you.',
            child: OutlinedButton.icon(
              icon: const Icon(Icons.swap_horiz),
              label: const Text('Measure via MIDI'),
              onPressed: fb.timing.value && services.midi.state == LinkState.connected
                  ? () async {
                      final ms = await showDialog<int>(context: context, builder: (_) => _RoundTripDialog(services));
                      if (ms != null) fb.setLatency(ms);
                    }
                  : null,
            ),
          ),
          TextButton(onPressed: fb.timing.value ? () => fb.setLatency(0) : null, child: const Text('Reset to 0')),
        ]),
      ]),
    );
  }

  Future<void> _calibrate(BuildContext context) async {
    final ms = await showDialog<int>(context: context, builder: (_) => _CalibrationDialog(services));
    if (ms != null) fb.setLatency(ms);
  }
}

/// Plays clicks with a flashing dot; you play any key with each one. The
/// median of how late the presses arrive is the latency.
class _CalibrationDialog extends StatefulWidget {
  const _CalibrationDialog(this.services);
  final AppServices services;

  @override
  State<_CalibrationDialog> createState() => _CalibrationDialogState();
}

class _CalibrationDialogState extends State<_CalibrationDialog> {
  static const _interval = Duration(milliseconds: 600); // 100 bpm
  static const _leadIn = 4, _beats = 20; // clicks before taps count; clicks in all

  final _clock = Stopwatch();
  final _clicks = <int>[]; // clock µs of each click
  final _offsets = <double>[]; // seconds from the nearest click to each tap
  StreamSubscription<int>? _sub;
  Timer? _timer;
  bool _flash = false, _running = false;
  double? _result;

  @override
  void dispose() {
    _timer?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    await widget.services.metronome.prepare();
    if (!mounted) return;
    setState(() {
      _clicks.clear();
      _offsets.clear();
      _result = null;
      _running = true;
    });
    _clock
      ..reset()
      ..start();
    _sub ??= widget.services.keyboard.presses.listen((_) => _onTap());
    _click();
    _timer = Timer.periodic(_interval, (_) => _click());
  }

  void _click() {
    if (_clicks.length >= _beats) {
      _timer?.cancel();
      setState(() {
        _running = false;
        _result = latencyFromTaps(_offsets);
      });
      return;
    }
    _clicks.add(_clock.elapsedMicroseconds);
    widget.services.metronome.click(accent: _clicks.length % 4 == 1);
    setState(() => _flash = true);
    Timer(const Duration(milliseconds: 120), () {
      if (mounted) setState(() => _flash = false);
    });
  }

  void _onTap() {
    if (!_running || _clicks.length <= _leadIn) return;
    final now = _clock.elapsedMicroseconds - widget.services.keyboard.pressAgoMicros; // as a session times a press
    // Nearest click, including the one about to come for an early tap.
    final next = _clicks.last + _interval.inMicroseconds;
    final nearest = [..._clicks, next].reduce((a, b) => (now - a).abs() < (now - b).abs() ? a : b);
    setState(() => _offsets.add((now - nearest) / 1e6));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final result = _result;
    return Focus(
      autofocus: true,
      onKeyEvent: (_, e) => computerKeyboardAsPiano(widget.services, e),
      child: AlertDialog(
        title: const Text('Calibrate latency'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Press Start, listen to a bar of clicks, then play any key exactly with each click '
                '(and the flashing dot) until they stop. Play the way you would follow the metronome in a song.'),
            const SizedBox(height: 20),
            AnimatedContainer(
              duration: const Duration(milliseconds: 60),
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _flash ? theme.colorScheme.primary : theme.colorScheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              _running
                  ? _clicks.length <= _leadIn
                      ? 'Listen…'
                      : 'Play with the clicks · ${_offsets.length} taps'
                  : result != null
                      ? 'Your presses arrive about ${(result * 1000).round()} ms after the click.'
                      : _offsets.isNotEmpty
                          ? 'Not enough taps near the clicks. Try again.'
                          : ' ',
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          OutlinedButton(onPressed: _running ? null : _start, child: Text(_clicks.isEmpty ? 'Start' : 'Again')),
          if (result != null)
            FilledButton(
              onPressed: () => Navigator.pop(context, (result * 1000 / 5).round() * 5),
              child: const Text('Use this'),
            ),
        ],
      ),
    );
  }
}

/// Measures the MIDI round trip as soon as it opens (see latency_probe.dart).
class _RoundTripDialog extends StatefulWidget {
  const _RoundTripDialog(this.services);
  final AppServices services;

  @override
  State<_RoundTripDialog> createState() => _RoundTripDialogState();
}

class _RoundTripDialogState extends State<_RoundTripDialog> {
  bool _closed = false; // stop sending as soon as a button closes the dialog
  bool _done = false;
  double? _trip; // seconds

  @override
  void initState() {
    super.initState();
    final midi = widget.services.midi;
    measureMidiRoundTrip(send: midi.sendNote, returns: [midi.echoes, widget.services.keyboard.presses], cancelled: () => _closed || !mounted)
        .then((t) {
      if (mounted) {
        setState(() {
          _done = true;
          _trip = t;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final trip = _trip;
    final oneWay = trip == null ? 0 : (trip * 1000 / 2 / 5).round() * 5;
    return AlertDialog(
      title: const Text('Measure via MIDI'),
      content: SizedBox(
        width: 420,
        child: !_done
            ? const Row(children: [CircularProgressIndicator(), SizedBox(width: 20), Expanded(child: Text('Sending quiet notes to the piano…'))])
            : Text(trip == null
                ? 'The piano didn\'t send the notes back, so the delay can\'t be measured this way. '
                    'Use Calibrate (play along with clicks) instead.'
                : 'Round trip ${(trip * 1000).round()} ms, so a key press takes about $oneWay ms to reach the app. '
                    'This leaves out the speakers and your reaction; Calibrate includes them.'),
      ),
      actions: [
        TextButton(
          onPressed: () {
            _closed = true;
            Navigator.pop(context);
          },
          child: const Text('Cancel'),
        ),
        if (trip != null) FilledButton(onPressed: () => Navigator.pop(context, oneWay), child: Text('Use $oneWay ms')),
      ],
    );
  }
}
