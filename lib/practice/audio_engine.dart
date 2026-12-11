import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';

Future<bool>? _starting;

/// Starts SoLoud once for the whole app (metronome and preview piano share it).
/// Resolves to false if audio isn't available, e.g. in tests.
Future<bool> startAudioEngine() => _starting ??= () async {
      try {
        await SoLoud.instance.init(bufferSize: 512);
        SoLoud.instance.setMaxActiveVoiceCount(64); // sustained chords + clicks
        // By default the output switches off after half a second of silence
        // (stopping its clock) and takes a moment to come back: too soon for
        // the gaps between slow metronome clicks. See [keepAudioAwake].
        SoLoud.instance.setAudioDeviceIdleTimeout(_idleTimeout);
        return true;
      } catch (e) {
        debugPrint('Audio unavailable: $e');
        return false;
      }
    }();

/// Keeps the audio output running between sounds while [on] (a practice page
/// is open). Otherwise it stops after [_idle] of silence. Safe to call before
/// [startAudioEngine]: init applies whichever was asked for last.
void keepAudioAwake(bool on) {
  _idleTimeout = on ? null : _idle;
  try {
    SoLoud.instance.setAudioDeviceIdleTimeout(_idleTimeout);
  } catch (e) {
    debugPrint('Audio keep-alive unavailable: $e'); // e.g. no native library in tests
  }
}

Duration? _idleTimeout = _idle; // null: never stop

/// Switches the output on ahead of the first sound, which would otherwise
/// come out late by however long the output takes to start.
void wakeAudio() {
  if (!SoLoud.instance.isInitialized) return;
  unawaited(SoLoud.instance.startAudioDevice().then((_) => _readClock()).catchError((Object _) {}));
}

const _idle = Duration(seconds: 30), _readEvery = Duration(milliseconds: 7);
final _appClock = Stopwatch()..start();
final _audioClock = AudioClock();
Timer? _reader;
var _readsLeft = 0;

double get _now => _appClock.elapsedMicroseconds / 1e6;

/// Reads the engine's clock, and keeps reading it while the output stays on,
/// so it is known well by the next sound.
void _readClock() {
  final s = SoLoud.instance;
  void read() => _audioClock.read(_now, s.getEngineTime().inMicroseconds / 1e6);
  read();
  _readsLeft = _idle.inMicroseconds ~/ _readEvery.inMicroseconds;
  _reader ??= Timer.periodic(_readEvery, (t) {
    if (--_readsLeft > 0 && s.isInitialized) return read();
    t.cancel();
    _reader = null;
  });
}

/// Starts [source] [delay] seconds from now, on the exact sample. (`play`
/// can only start a sound at the next output buffer, in steps of about 12 ms,
/// which makes a pulse uneven.) Also returns the engine time it starts at,
/// for [hasBegun].
(SoundHandle, Duration) playIn(AudioSource source, double delay, {required double volume}) {
  _readClock();
  final at = Duration(microseconds: (_audioClock.engineTimeAt(_now + delay) * 1e6).round());
  return (SoLoud.instance.playScheduled(source, at, volume: volume), at);
}

/// Whether the engine has started on a sound that [playIn] placed at engine
/// time [at]. It mixes a buffer (about 12 ms) ahead of what is heard, and
/// stopping a sound it has started on lets the first of it through as a tick:
/// only a sound that hasn't begun can be taken back silently.
bool hasBegun(Duration at) => !SoLoud.instance.isInitialized || at < SoLoud.instance.getEngineTime();

/// Where the app's clock sits on the audio engine's timeline.
///
/// The engine's clock only moves once per output buffer, so a reading is up
/// to a buffer (about 12 ms) behind. Of the readings taken lately, the one
/// furthest ahead of the app's clock is the least stale; placing every sound
/// by that one keeps their spacing exact.
class AudioClock {
  static const _stall = 0.1, _stretch = 2.0; // seconds

  // Engine time minus app time: the most seen in this stretch and the last.
  double _lead = double.negativeInfinity, _lastLead = double.negativeInfinity;
  double _stretchAt = 0, _readAt = double.negativeInfinity, _movedAt = 0, _engine = -1;
  bool _running = false;

  /// Notes that the engine's clock said [engine] at [now] on the app's (seconds).
  void read(double now, double engine) {
    // While the output is off its clock stands still, then carries on from
    // there, so readings from before it was seen to run (again) are no guide.
    final was = _running;
    final gap = now - _readAt > _stall;
    if (engine != _engine) _movedAt = now;
    _running = !gap && (engine != _engine || (_running && now - _movedAt <= _stall));
    if (gap || _running != was) {
      _lead = _lastLead = double.negativeInfinity;
      _stretchAt = now;
    } else if (now - _stretchAt > _stretch) {
      _lastLead = _lead;
      _lead = double.negativeInfinity;
      _stretchAt = now;
    }
    _lead = math.max(_lead, engine - now);
    _engine = engine;
    _readAt = now;
  }

  /// The engine time at which to start a sound meant for [at] on the app's clock.
  double engineTimeAt(double at) => at + math.max(_lead, _lastLead);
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
