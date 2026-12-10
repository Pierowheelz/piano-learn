import 'dart:async';

import 'package:flutter/foundation.dart';

/// Which piano keys are sounding right now.
///
/// A key is *held* while it is physically down. If it is released while the
/// sustain pedal is down it becomes *sustained* until the pedal lifts (or the
/// key is struck again).
class KeyboardState extends ChangeNotifier {
  final Map<int, int> _held = {}; // MIDI note -> velocity
  final Set<int> _sustained = {};
  bool _pedalDown = false;
  final _presses = StreamController<int>.broadcast(sync: true);

  /// Every key press (note number), from MIDI or the test keyboard.
  Stream<int> get presses => _presses.stream;

  Map<int, int> get held => Map.unmodifiable(_held);
  Set<int> get sustained => Set.unmodifiable(_sustained);
  bool get pedalDown => _pedalDown;

  /// How hard a held key was struck (1..127), or null if it isn't held. Read
  /// it while handling [presses]: the stream is synchronous, so it's set.
  int? velocityOf(int note) => _held[note];

  /// How long before it reached the app the press now being handled (see
  /// [presses]) really happened, in microseconds: Bluetooth holds presses up
  /// unevenly. 0 when that isn't known.
  int pressAgoMicros = 0;

  /// Every note that should be drawn, held or sustained, sorted low to high.
  List<int> get sounding => ({..._held.keys, ..._sustained}.toList()..sort());

  void noteOn(int note, int velocity, {int agoMicros = 0}) {
    if (velocity == 0) return noteOff(note); // running-status note-off
    _held[note] = velocity;
    _sustained.remove(note);
    pressAgoMicros = agoMicros;
    _presses.add(note);
    notifyListeners();
  }

  void noteOff(int note) {
    if (_held.remove(note) == null) return;
    if (_pedalDown) _sustained.add(note);
    notifyListeners();
  }

  /// Sustain pedal (CC64). Values >= 64 mean down.
  void pedal(bool down) {
    if (down == _pedalDown) return;
    _pedalDown = down;
    if (!down) _sustained.clear();
    notifyListeners();
  }

  /// Clears everything, e.g. when the keyboard disconnects mid-press.
  void reset() {
    if (_held.isEmpty && _sustained.isEmpty && !_pedalDown) return;
    _held.clear();
    _sustained.clear();
    _pedalDown = false;
    notifyListeners();
  }
}
