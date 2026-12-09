import 'package:flutter/widgets.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../practice/audio_engine.dart';

/// Keeps the screen awake while [child] is on screen and the app is in the
/// foreground. Playing the piano never touches the screen, so without this the
/// tablet dims and sleeps mid-song. Keeps the audio output running then too,
/// so the first click or note after a pause isn't lost while it restarts.
class KeepScreenOn extends StatefulWidget {
  const KeepScreenOn({super.key, required this.child});
  final Widget child;

  /// Turns the platform wake lock and audio keep-alive on or off. Tests replace it.
  @visibleForTesting
  static void Function(bool on) setLock = (on) {
    WakelockPlus.toggle(enable: on).ignore();
    keepAudioAwake(on);
  };

  /// How many [KeepScreenOn]s are mounted. During a page swap the new page
  /// starts before the old one is disposed, so a plain on/off would let the
  /// old page switch the lock off under the new one.
  static int _holders = 0;
  static bool _foreground = true;
  static bool? _applied;

  static void _update() {
    final on = _holders > 0 && _foreground;
    if (on == _applied) return;
    _applied = on;
    setLock(on);
  }

  @visibleForTesting
  static void reset() {
    _holders = 0;
    _foreground = true;
    _applied = null;
  }

  @override
  State<KeepScreenOn> createState() => _KeepScreenOnState();
}

class _KeepScreenOnState extends State<KeepScreenOn> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    KeepScreenOn._holders++;
    // Let go in the background (Windows would otherwise stay awake while
    // minimised) and take it back on return.
    _lifecycle = AppLifecycleListener(onStateChange: _setState);
    _setState(WidgetsBinding.instance.lifecycleState);
  }

  void _setState(AppLifecycleState? state) {
    // Inactive is still on screen (a dialog or the notification shade).
    KeepScreenOn._foreground = state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    KeepScreenOn._update();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    KeepScreenOn._holders--;
    KeepScreenOn._update();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
