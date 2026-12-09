import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';

Future<bool>? _starting;

/// Starts SoLoud once for the whole app (metronome and preview piano share it).
/// Resolves to false if audio isn't available, e.g. in tests.
Future<bool> startAudioEngine() => _starting ??= () async {
      try {
        await SoLoud.instance.init(bufferSize: 512);
        SoLoud.instance.setMaxActiveVoiceCount(64); // sustained chords + clicks
        return true;
      } catch (e) {
        debugPrint('Audio unavailable: $e');
        return false;
      }
    }();

/// Keeps the audio output running between sounds while [on]. SoLoud otherwise
/// stops it half a second after the last sound, and starting it again takes
/// long enough to swallow a metronome click or the first notes of a song.
/// Safe to call before [startAudioEngine]: the setting carries over to init.
void keepAudioAwake(bool on) {
  try {
    SoLoud.instance.setAudioDeviceIdleTimeout(on ? null : const Duration(milliseconds: 500)); // 500 ms: SoLoud's default
  } catch (e) {
    debugPrint('Audio keep-alive unavailable: $e'); // e.g. no native library in tests
  }
}

/// Wraps samples in -1..1 as a 16-bit mono PCM WAV file.
Uint8List wavBytes(List<double> samples, int rate) {
  final n = samples.length;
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
    data.setInt16(44 + i * 2, (samples[i].clamp(-1.0, 1.0) * 32767).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}
