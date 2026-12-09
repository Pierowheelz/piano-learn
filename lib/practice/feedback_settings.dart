import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The feedback options in the practice screen's settings panel, remembered in shared
/// preferences. Each is a [ValueNotifier] (an observable value: widgets
/// listening to it rebuild when it changes).
///
/// With both feedback switches off the practice screen looks and scores
/// exactly as it did before they existed.
class FeedbackSettings {
  /// [prefs] null keeps everything in memory (tests).
  FeedbackSettings([this._prefs])
      : timing = ValueNotifier(_prefs?.getBool(_timingKey) ?? true),
        dynamics = ValueNotifier(_prefs?.getBool(_dynamicsKey) ?? true),
        latencyMs = ValueNotifier(_prefs?.getInt(_latencyKey) ?? 0);

  final SharedPreferences? _prefs;
  static const _timingKey = 'feedbackTiming', _dynamicsKey = 'feedbackDynamics', _latencyKey = 'midiLatencyMs';

  /// Early / late marks on the notes and a timing summary (Tempo mode). On by default.
  final ValueNotifier<bool> timing;

  /// Dynamics marks and hairpins drawn and judged, plus balance and evenness. On by default.
  final ValueNotifier<bool> dynamics;

  /// How late key presses arrive (Bluetooth MIDI, audio output, your own
  /// reaction to the click), subtracted before judging timing. 0 until calibrated.
  final ValueNotifier<int> latencyMs;

  static const latencyRange = (min: -100, max: 250);

  double get latencySeconds => latencyMs.value / 1000;

  /// Fires when any setting changes.
  late final Listenable listenable = Listenable.merge([timing, dynamics, latencyMs]);

  void setTiming(bool on) {
    timing.value = on;
    _prefs?.setBool(_timingKey, on);
  }

  void setDynamics(bool on) {
    dynamics.value = on;
    _prefs?.setBool(_dynamicsKey, on);
  }

  void setLatency(int ms) {
    latencyMs.value = ms.clamp(latencyRange.min, latencyRange.max);
    _prefs?.setInt(_latencyKey, latencyMs.value);
  }
}
