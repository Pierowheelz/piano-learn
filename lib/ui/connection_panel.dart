import 'dart:async';

import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:material_ui/material_ui.dart';

import '../midi/midi_connection.dart';
import '../notation/pitch.dart';

/// Compact status button for the app bar. Opens the connection panel.
class ConnectionChip extends StatelessWidget {
  const ConnectionChip({super.key, required this.midi, this.onPressed});

  final MidiConnection midi;
  final VoidCallback? onPressed; // defaults to opening the page's end drawer

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: midi,
      builder: (context, _) {
        final (color, label) = switch (midi.state) {
          LinkState.connected => (Colors.green, midi.active!.name),
          LinkState.connecting => (Colors.amber, 'Connecting…'),
          LinkState.searching when midi.saved!.isBle && midi.bluetoothOff =>
            (Colors.red, 'Bluetooth off'),
          LinkState.searching => (Colors.orange, 'Waiting for ${midi.saved!.name}'),
          LinkState.noDevice => (Colors.grey, 'Connect keyboard'),
        };
        return ActionChip(
          avatar: Icon(Icons.piano, color: color),
          label: Text(label),
          onPressed: onPressed ?? () => Scaffold.of(context).openEndDrawer(),
        );
      },
    );
  }
}

/// Slide-out panel: current keyboard, range, and available devices.
class ConnectionPanel extends StatefulWidget {
  const ConnectionPanel({super.key, required this.midi});

  final MidiConnection midi;

  @override
  State<ConnectionPanel> createState() => _ConnectionPanelState();
}

enum _RangeStep { idle, waitLow, waitHigh }

class _ConnectionPanelState extends State<ConnectionPanel> {
  _RangeStep _rangeStep = _RangeStep.idle;
  int? _detectedLow;
  StreamSubscription<int>? _noteSub;

  MidiConnection get midi => widget.midi;

  @override
  void initState() {
    super.initState();
    midi.setBrowsing(true);
  }

  @override
  void dispose() {
    _noteSub?.cancel();
    midi.setBrowsing(false);
    super.dispose();
  }

  void _startRangeDetect() {
    _noteSub?.cancel();
    setState(() => _rangeStep = _RangeStep.waitLow);
    _noteSub = midi.keyboard.presses.listen((note) {
      if (_rangeStep == _RangeStep.waitLow) {
        setState(() {
          _detectedLow = note;
          _rangeStep = _RangeStep.waitHigh;
        });
      } else if (_rangeStep == _RangeStep.waitHigh) {
        final low = _detectedLow!;
        if (note <= low) return; // ignore stray presses below the low key
        midi.setRange(low, note);
        _noteSub?.cancel();
        setState(() => _rangeStep = _RangeStep.idle);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Drawer(
      width: 420,
      child: SafeArea(
        child: ListenableBuilder(
          listenable: midi,
          builder: (context, _) => ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Row(children: [
                Text('Keyboard', style: theme.textTheme.headlineSmall),
                const Spacer(),
                IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).pop()),
              ]),
              const SizedBox(height: 12),
              _currentDevice(theme),
              if (midi.saved != null) ...[
                const SizedBox(height: 8),
                _playOnPiano(),
                const SizedBox(height: 12),
                _range(theme),
              ],
              const SizedBox(height: 28),
              _deviceList(theme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _currentDevice(ThemeData theme) {
    final saved = midi.saved;
    if (saved == null) {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.piano_off),
          title: const Text('No keyboard set up'),
          subtitle: Text(midi.lastError ??
              'Turn your piano on and pick it below. It will be remembered and reconnect automatically.'),
          subtitleTextStyle: midi.lastError == null ? null : TextStyle(color: theme.colorScheme.error),
        ),
      );
    }
    final status = switch (midi.state) {
      LinkState.connected => 'Connected',
      LinkState.connecting => 'Connecting…',
      _ => 'Not connected. Waiting for the keyboard to turn on…',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(children: [
          ListTile(
            leading: Icon(saved.isBle ? Icons.bluetooth : Icons.usb,
                color: midi.state == LinkState.connected ? Colors.green : null),
            title: Text(saved.name),
            subtitle: Text(status),
          ),
          if (midi.lastError != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(midi.lastError!, style: TextStyle(color: theme.colorScheme.error)),
            ),
          OverflowBar(alignment: MainAxisAlignment.end, spacing: 8, children: [
            if (midi.state == LinkState.connected)
              TextButton(onPressed: midi.disconnect, child: const Text('Disconnect')),
            TextButton(onPressed: midi.forget, child: const Text('Forget')),
          ]),
        ]),
      ),
    );
  }

  Widget _playOnPiano() {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      secondary: const Icon(Icons.speaker_outlined),
      title: const Text('Play app sounds on the piano'),
      subtitle: Text(midi.state == LinkState.connected
          ? 'Listen mode and play along sound on the piano itself, not the tablet'
          : 'Uses the tablet speaker until the keyboard is connected'),
      value: midi.playOnPiano,
      onChanged: midi.setPlayOnPiano,
    );
  }

  Widget _range(ThemeData theme) {
    final s = midi.saved!;
    final detecting = _rangeStep != _RangeStep.idle;
    final prompt = switch (_rangeStep) {
      _RangeStep.waitLow => 'Press the LOWEST key on your keyboard',
      _RangeStep.waitHigh => 'Lowest: ${noteName(_detectedLow!)}. Now press the HIGHEST key',
      _RangeStep.idle => '${keyCount(s.low, s.high)} keys · ${noteName(s.low)} – ${noteName(s.high)}',
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Key range', style: theme.textTheme.titleMedium),
      const SizedBox(height: 6),
      Text(prompt, style: detecting ? theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.primary) : null),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (detecting)
          OutlinedButton(
            onPressed: () {
              _noteSub?.cancel();
              setState(() => _rangeStep = _RangeStep.idle);
            },
            child: const Text('Cancel'),
          )
        else
          FilledButton.tonal(
            onPressed: midi.state == LinkState.connected ? _startRangeDetect : null,
            child: const Text('Detect range'),
          ),
        for (final (label, low, high) in const [('88', 21, 108), ('76', 28, 103), ('61', 36, 96)])
          ChoiceChip(
            label: Text('$label keys'),
            selected: s.low == low && s.high == high,
            onSelected: detecting ? null : (_) => midi.setRange(low, high),
          ),
      ]),
    ]);
  }

  Widget _deviceList(ThemeData theme) {
    final others = midi.devices.where((d) => d.id != midi.active?.id || !d.connected).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text('Available devices', style: theme.textTheme.titleMedium),
        const SizedBox(width: 12),
        if (midi.scanning) const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
      ]),
      if (midi.bluetoothOff)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            const Expanded(child: Text('Bluetooth is off.')),
            FilledButton.tonalIcon(
              onPressed: midi.enableBluetooth,
              icon: const Icon(Icons.bluetooth),
              label: const Text('Turn on Bluetooth'),
            ),
          ]),
        )
      else if (!midi.bleAvailable)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('Bluetooth is unavailable. Only USB devices will show.',
              style: theme.textTheme.bodySmall),
        ),
      const SizedBox(height: 8),
      if (others.isEmpty)
        Text(
          midi.scanning ? 'Searching… make sure the piano is on.' : 'No MIDI devices found.',
          style: theme.textTheme.bodyMedium,
        ),
      for (final d in others)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(d.type == MidiDeviceType.ble ? Icons.bluetooth : Icons.usb),
          title: Text(d.name),
          subtitle: Text(d.type == MidiDeviceType.ble ? 'Bluetooth' : 'USB'),
          trailing: FilledButton(
            onPressed: midi.connecting ? null : () => midi.connect(d),
            child: const Text('Connect'),
          ),
        ),
    ]);
  }
}
