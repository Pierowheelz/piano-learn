import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';

import 'audio_engine.dart';

/// Low-latency metronome clicks.
class Metronome {
  AudioSource? _accent, _normal;
  Future<void>? _starting;
  double volume = 0.8;
  final _clock = Stopwatch()..start();
  final List<(SoundHandle, int)> _queued = []; // delayed clicks, and when each begins (microseconds on [_clock])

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
  Future<void> prepare() => _ensureStarted().then((_) => wakeAudio());

  /// Clicks [delay] seconds from now.
  void click({bool accent = false, double delay = 0}) {
    final source = accent ? _accent : _normal;
    if (source == null) {
      _ensureStarted();
      return;
    }
    final handle = playIn(source, delay, volume: volume);
    final now = _clock.elapsedMicroseconds;
    _queued.removeWhere((c) => c.$2 <= now);
    if (delay > 0) _queued.add((handle, now + (delay * 1e6).round()));
  }

  /// Takes back the clicks that haven't begun yet (on pause).
  void cancel() {
    final now = _clock.elapsedMicroseconds;
    for (final (handle, at) in _queued) {
      if (at > now && SoLoud.instance.isInitialized) unawaited(SoLoud.instance.stop(handle));
    }
    _queued.clear();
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
