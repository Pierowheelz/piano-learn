import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';

import 'audio_engine.dart';

/// Low-latency metronome clicks.
class Metronome {
  AudioSource? _accent, _normal;
  Future<void>? _starting;
  double volume = 0.8;

  Future<void> _ensureStarted() => _starting ??= () async {
        if (!await startAudioEngine()) return;
        try {
          _accent = await SoLoud.instance.loadMem('accent.wav', _clickWav(1760, 0.9));
          _normal = await SoLoud.instance.loadMem('click.wav', _clickWav(1175, 0.6));
        } catch (e) {
          debugPrint('Metronome audio unavailable: $e');
        }
      }();

  /// Warms up the audio engine so the first click isn't late.
  Future<void> prepare() => _ensureStarted();

  void click({bool accent = false}) {
    final source = accent ? _accent : _normal;
    if (source == null) {
      _ensureStarted();
      return;
    }
    SoLoud.instance.play(source, volume: volume);
  }

  /// A short decaying sine burst.
  static Uint8List _clickWav(double freq, double gain) {
    const rate = 44100, ms = 35;
    final n = rate * ms ~/ 1000;
    return wavBytes([
      for (var i = 0; i < n; i++)
        math.sin(2 * math.pi * freq * i / rate) * math.exp(-i / rate * 140) * math.min(1, i / 40) * gain,
    ], rate);
  }
}
