import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';

/// Low-latency metronome clicks (the only sound the app makes).
class Metronome {
  AudioSource? _accent, _normal;
  Future<void>? _starting;
  double volume = 0.8;

  Future<void> _ensureStarted() => _starting ??= () async {
        try {
          await SoLoud.instance.init(bufferSize: 512);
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

  /// A short decaying sine burst as a 16-bit mono WAV.
  static Uint8List _clickWav(double freq, double gain) {
    const rate = 44100, ms = 35;
    final n = rate * ms ~/ 1000;
    final data = ByteData(44 + n * 2);
    void str(int o, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(o + i, s.codeUnitAt(i));
      }
    }

    str(0, 'RIFF');
    data.setUint32(4, 36 + n * 2, Endian.little);
    str(8, 'WAVE');
    str(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little); // PCM
    data.setUint16(22, 1, Endian.little); // mono
    data.setUint32(24, rate, Endian.little);
    data.setUint32(28, rate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    str(36, 'data');
    data.setUint32(40, n * 2, Endian.little);
    for (var i = 0; i < n; i++) {
      final t = i / rate;
      final env = math.exp(-t * 140) * math.min(1, i / 40);
      final s = math.sin(2 * math.pi * freq * t) * env * gain;
      data.setInt16(44 + i * 2, (s * 32767).round(), Endian.little);
    }
    return data.buffer.asUint8List();
  }
}
