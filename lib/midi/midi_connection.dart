import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_midi_command/flutter_midi_command_messages.dart';
import 'package:flutter_midi_command_ble/flutter_midi_command_ble.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart' show UniversalBle;

import '../input/keyboard_state.dart';
import 'press_times.dart';

/// The keyboard we connect to automatically, plus its detected key range.
class SavedDevice {
  const SavedDevice({
    required this.id,
    required this.name,
    required this.isBle,
    this.low = 21, // A0
    this.high = 108, // C8
  });

  final String id;
  final String name;
  final bool isBle;
  final int low;
  final int high;

  SavedDevice withRange(int low, int high) =>
      SavedDevice(id: id, name: name, isBle: isBle, low: low, high: high);

  Map<String, Object> toJson() =>
      {'id': id, 'name': name, 'isBle': isBle, 'low': low, 'high': high};

  static SavedDevice fromJson(Map<String, dynamic> j) => SavedDevice(
        id: j['id'] as String,
        name: j['name'] as String,
        isBle: j['isBle'] as bool,
        low: j['low'] as int,
        high: j['high'] as int,
      );

  /// USB port ids can change between plug-ins, so USB devices match by name.
  bool matches(MidiDevice d) => isBle
      ? d.type == MidiDeviceType.ble && d.id == id
      : d.type != MidiDeviceType.ble && (d.id == id || d.name == name);
}

enum LinkState { noDevice, searching, connecting, connected }

/// Owns the MIDI session: device discovery (USB + Bluetooth), connecting,
/// remembering the device, reconnecting automatically, and routing note and
/// pedal messages into [KeyboardState].
class MidiConnection extends ChangeNotifier {
  MidiConnection(this.keyboard, this._prefs);

  static const _prefsKey = 'savedDevice';
  static const _playOnPianoKey = 'playOnPiano';

  final KeyboardState keyboard;
  final SharedPreferences _prefs;
  final MidiCommand _midi = MidiCommand();

  List<MidiDevice> devices = const [];
  SavedDevice? saved;
  MidiDevice? active;
  bool connecting = false;
  bool bleAvailable = false;
  bool bluetoothOff = false;
  bool scanning = false;
  String? lastError;

  /// True while the connection panel is open: keep scanning so new devices show.
  bool _browsing = false;

  /// Set by a manual disconnect so auto-reconnect doesn't immediately undo it.
  bool _autoReconnectPaused = false;

  final List<StreamSubscription<Object?>> _subs = [];
  Timer? _poll;

  LinkState get state {
    if (active?.connected ?? false) return LinkState.connected;
    if (connecting) return LinkState.connecting;
    if (saved != null) return LinkState.searching;
    return LinkState.noDevice;
  }

  Future<void> init() async {
    final json = _prefs.getString(_prefsKey);
    if (json != null) saved = SavedDevice.fromJson(jsonDecode(json));

    // The BLE transport must be configured before reading the merged streams.
    _midi.configureBleTransport(UniversalBleMidiTransport());
    _subs.add(_midi.onMidiSetupChanged!.listen((_) => _refresh()));
    _subs.add(_midi.onMidiDataReceived!.listen(onMessage));

    try {
      await _midi.startBluetooth();
      await _midi
          .waitUntilBluetoothIsInitialized()
          .timeout(const Duration(seconds: 5));
      bleAvailable = _midi.bluetoothState == BluetoothState.poweredOn;
      bluetoothOff = _midi.bluetoothState == BluetoothState.poweredOff;
    } catch (e) {
      debugPrint('Bluetooth unavailable: $e');
    }
    _subs.add(_midi.onBluetoothStateChanged.listen((s) {
      bleAvailable = s == BluetoothState.poweredOn;
      bluetoothOff = s == BluetoothState.poweredOff;
      scanning = false;
      _updateScan();
      notifyListeners();
    }));

    _updateScan();
    await _refresh();
    // Safety net: catches a keyboard that was switched off and on again
    // without producing a setup-change event.
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => _refresh());
  }

  /// Called by the panel so the device list stays live while it's visible.
  void setBrowsing(bool browsing) {
    _browsing = browsing;
    _updateScan();
    if (browsing) _refresh();
  }

  Future<void> connect(MidiDevice device) async {
    _autoReconnectPaused = false;
    await _connect(device);
  }

  /// Disconnects but keeps the device remembered (reconnects on next launch).
  void disconnect() {
    _autoReconnectPaused = true;
    final d = active;
    if (d != null) _midi.disconnectDevice(d);
    _setActive(null);
  }

  /// Disconnects and forgets the device completely.
  Future<void> forget() async {
    disconnect();
    _autoReconnectPaused = false;
    saved = null;
    await _prefs.remove(_prefsKey);
    notifyListeners();
  }

  /// Switches the Bluetooth radio on (Android shows a one-tap system prompt).
  /// Scanning and auto-reconnect resume via the state listener.
  Future<void> enableBluetooth() async {
    try {
      await UniversalBle.enableBluetooth(timeout: const Duration(seconds: 60));
    } catch (e) {
      lastError = 'Could not turn on Bluetooth: $e';
      notifyListeners();
    }
  }

  /// Send the app's own notes (Listen, play along) to the piano instead of
  /// the tablet's synth. Remembered; off by default.
  bool get playOnPiano => _prefs.getBool(_playOnPianoKey) ?? false;

  Future<void> setPlayOnPiano(bool on) async {
    await _prefs.setBool(_playOnPianoKey, on);
    notifyListeners();
  }

  // --- Output ---------------------------------------------------------------

  static const _outChannel = 0; // MIDI channel 1

  /// Notes we sent recently (note -> ms and velocity), so an echo from the
  /// piano isn't mistaken for a key press.
  final Map<int, ({int at, int velocity})> _sent = {};
  final Set<int> _echoed = {}; // echoed note-ons dropped; drop their note-offs too
  final Stopwatch _clock = Stopwatch()..start();
  static const _echoWindowMs = 100;
  final _echoes = StreamController<int>.broadcast(sync: true);

  /// Notes the piano sent straight back after the app played them (for
  /// measuring the MIDI round trip; see latency_probe.dart).
  Stream<int> get echoes => _echoes.stream;

  /// Plays (velocity 1..127) or releases (velocity 0) a note on the connected
  /// keyboard. Fire and forget: failures are logged, never thrown.
  void sendNote(int note, int velocity) {
    if (velocity > 0) _sent[note] = (at: _clock.elapsedMilliseconds, velocity: velocity);
    _send(velocity > 0
        ? NoteOnMessage(channel: _outChannel, note: note, velocity: velocity)
        : NoteOffMessage(channel: _outChannel, note: note));
  }

  /// All Notes Off (CC123): a safety net when stopping.
  void sendAllNotesOff() => _send(CCMessage(channel: _outChannel, controller: 123, value: 0));

  void _send(MidiMessage message) {
    final d = active;
    if (d == null || !d.connected) return;
    try {
      _midi.sendData(message.generateData(), deviceId: d.id);
    } catch (e) {
      debugPrint('MIDI send failed: $e');
    }
  }

  /// An echo comes back as loud as it was sent. The same key at another
  /// loudness is a finger: playing along, your hand and the app's can meet on
  /// a note, and that press must count.
  bool _isEcho(int note, int velocity) {
    final sent = _sent[note];
    if (sent == null || sent.velocity != velocity) return false;
    _sent.remove(note);
    return _clock.elapsedMilliseconds - sent.at < _echoWindowMs;
  }

  Future<void> setRange(int low, int high) async {
    final s = saved;
    if (s == null) return;
    await _save(s.withRange(low, high));
  }

  Future<void> _connect(MidiDevice device) async {
    if (connecting) return;
    connecting = true;
    lastError = null;
    notifyListeners();
    try {
      final old = active;
      if (old != null && old.id != device.id) _midi.disconnectDevice(old);
      await _midi.connectToDevice(device);
      _setActive(device);
      final s = saved;
      final isBle = device.type == MidiDeviceType.ble;
      await _save(s != null && s.matches(device)
          ? SavedDevice(id: device.id, name: device.name, isBle: isBle, low: s.low, high: s.high)
          : SavedDevice(id: device.id, name: device.name, isBle: isBle));
    } catch (e) {
      lastError = 'Could not connect to ${device.name}: $e';
      debugPrint(lastError);
    } finally {
      connecting = false;
      _updateScan();
      notifyListeners();
    }
  }

  void _setActive(MidiDevice? device) {
    active = device;
    keyboard.reset();
    _echoed.clear();
    _pressTimes = PressTimes();
    notifyListeners();
  }

  Future<void> _save(SavedDevice s) async {
    saved = s;
    await _prefs.setString(_prefsKey, jsonEncode(s.toJson()));
    notifyListeners();
  }

  bool _refreshing = false;

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      // Hide output-only ports (e.g. Windows' built-in GS Wavetable Synth).
      devices = [
        for (final d in await _midi.devices ?? const <MidiDevice>[])
          if (d.type == MidiDeviceType.ble || d.inputPorts.isNotEmpty || d.outputPorts.isEmpty) d,
      ];
      if (active != null && !active!.connected) _setActive(null);

      final s = saved;
      if (s != null && active == null && !connecting && !_autoReconnectPaused) {
        final match = devices.where(s.matches).firstOrNull;
        if (match != null) unawaited(_connect(match));
      }
      _updateScan();
      notifyListeners();
    } catch (e) {
      debugPrint('MIDI refresh failed: $e');
    } finally {
      _refreshing = false;
    }
  }

  /// Scan for Bluetooth MIDI while the panel is open, or while we're waiting
  /// for a remembered Bluetooth keyboard to come back.
  void _updateScan() {
    final wantScan = bleAvailable &&
        !connecting &&
        (_browsing || (active == null && (saved?.isBle ?? false)));
    if (wantScan == scanning) return;
    scanning = wantScan;
    try {
      if (wantScan) {
        unawaited(_midi.startScanningForBluetoothDevices().catchError((Object e) {
          scanning = false;
          debugPrint('BLE scan failed: $e');
        }));
      } else {
        _midi.stopScanningForBluetoothDevices();
      }
    } catch (e) {
      scanning = false;
      debugPrint('BLE scan toggle failed: $e');
    }
  }

  var _pressTimes = PressTimes();

  @visibleForTesting
  void onMessage(MidiDataReceivedEvent e) {
    // Bluetooth stamps each message with the keyboard's own time.
    final ago = e.transport == MidiTransport.ble ? _pressTimes.agoMicros(_clock.elapsedMicroseconds, e.timestamp) : 0;
    switch (e.message) {
      case NoteOnMessage(:final note, :final velocity) when velocity > 0:
        if (_isEcho(note, velocity)) {
          _echoed.add(note); // the piano repeating a note we sent, not a press
          _echoes.add(note);
          return;
        }
        keyboard.noteOn(note, velocity, agoMicros: ago);
      case NoteOnMessage(:final note) || NoteOffMessage(:final note): // velocity-0 note-on = off
        if (!_echoed.remove(note)) keyboard.noteOff(note);
      case CCMessage(controller: 64, :final value):
        keyboard.pedal(value >= 64);
      default:
        break;
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _midi.dispose();
    _echoes.close();
    super.dispose();
  }
}
