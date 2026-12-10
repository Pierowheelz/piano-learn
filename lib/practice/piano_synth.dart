import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';

import 'audio_engine.dart';
import 'note_output.dart';

/// A small synthesised piano for previewing songs. Each pitch is rendered
/// once (in a background isolate) to a sample, then played through SoLoud.
class PianoSynth implements NoteOutput {
  final Map<int, AudioSource> _sources = {};
  final Set<int> _requested = {};
  Future<void> _pending = Future.value();
  double volume = 0.45; // chords add up; keep headroom
  final _clock = Stopwatch()..start();
  final Map<SoundHandle, int> _startsAt = {}; // delayed voices: when they begin, in microseconds on [_clock]

  /// Renders these MIDI notes ahead of time so playback starts cleanly.
  /// Completes once they, and anything still loading from earlier calls, are ready.
  @override
  Future<void> prepare(Iterable<int> midis) {
    final todo = midis.where(_requested.add).toList();
    if (todo.isNotEmpty) _pending = _pending.then((_) => _load(todo));
    return _pending;
  }

  Future<void> _load(List<int> todo) async {
    if (!await startAudioEngine()) return;
    try {
      final wavs = await _renderAll(todo);
      for (var i = 0; i < todo.length; i++) {
        _sources[todo[i]] = await SoLoud.instance.loadMem('piano${todo[i]}.wav', wavs[i]);
      }
    } catch (e) {
      debugPrint('Piano synth unavailable: $e');
    }
  }

  // Static and sync, so the isolate closure can't capture `this` (unsendable).
  static Future<List<Uint8List>> _renderAll(List<int> midis) =>
      Isolate.run(() => [for (final m in midis) renderPianoWav(m)]);

  /// Starts a note. Returns a handle for [noteOff], or null if it isn't ready.
  @override
  SoundHandle? noteOn(int midi, {double velocity = 1, double delay = 0}) {
    final source = _sources[midi];
    if (source == null) {
      prepare([midi]);
      return null;
    }
    final handle = playIn(source, delay, volume: volume * velocity);
    if (delay > 0) _startsAt[handle] = _clock.elapsedMicroseconds + (delay * 1e6).round();
    return handle;
  }

  @override
  void noteOff(Object voice) {
    final handle = voice as SoundHandle;
    final startsAt = _startsAt.remove(handle);
    if (startsAt == null || startsAt <= _clock.elapsedMicroseconds) return release(handle);
    if (SoLoud.instance.isInitialized) unawaited(SoLoud.instance.stop(handle)); // not begun yet: it never sounds
  }

  @override
  void allOff() {} // the session releases every voice it started

  /// Lets go of a key: a short fade like a damper coming down.
  void release(SoundHandle handle) {
    final s = SoLoud.instance;
    if (!s.isInitialized || !s.getIsValidVoiceHandle(handle)) return;
    s.fadeVolume(handle, 0, const Duration(milliseconds: 120));
    s.scheduleStop(handle, const Duration(milliseconds: 130));
  }
}

/// One piano-ish note as a WAV: decaying, slightly stretched harmonics, two
/// detuned strings and a soft hammer thump. Low notes ring longer.
Uint8List renderPianoWav(int midi) {
  const rate = 22050;
  final f0 = 440 * math.pow(2, (midi - 69) / 12);
  final tau = (1.6 * math.pow(0.5, (midi - 48) / 24)).clamp(0.25, 3.0); // seconds
  final n = (rate * math.min(4.0, math.max(1.0, tau * 4))).round();
  final out = Float64List(n);

  // Partials, each a rotating phasor (cheap sine) with its own decay.
  for (var k = 1; k <= 12; k++) {
    final fk = k * f0 * math.sqrt(1 + 0.0004 * k * k);
    if (fk > rate * 0.45) break;
    final amp = math.pow(k, -1.4) * (k == 1 && midi < 48 ? 0.6 : 1.0); // weak bass fundamental
    final decay = math.exp(-1 / (rate * tau / (1 + 0.5 * (k - 1))));
    for (final detune in const [0.9993, 1.0007]) {
      final w = 2 * math.pi * fk * detune / rate;
      final cw = math.cos(w), sw = math.sin(w);
      var c = 1.0, s = 0.0, a = amp * 0.5;
      for (var i = 0; i < n; i++) {
        out[i] += s * a;
        final c2 = c * cw - s * sw;
        s = s * cw + c * sw;
        c = c2;
        a *= decay;
      }
    }
  }

  // Hammer: a few ms of low-passed noise.
  final rnd = math.Random(midi);
  var lp = 0.0;
  final hammer = rate * 12 ~/ 1000;
  for (var i = 0; i < hammer; i++) {
    lp += 0.25 * ((rnd.nextDouble() * 2 - 1) - lp);
    out[i] += lp * 0.15 * (1 - i / hammer);
  }

  var peak = 0.0;
  for (final v in out) {
    peak = math.max(peak, v.abs());
  }
  final attack = rate * 3 ~/ 1000, tail = n ~/ 4; // long fade: no abrupt end on held notes
  for (var i = 0; i < n; i++) {
    var g = 0.9 / peak;
    if (i < attack) g *= i / attack;
    if (i > n - tail) g *= (n - i) / tail;
    out[i] *= g;
  }
  return wavBytes(out, rate);
}
