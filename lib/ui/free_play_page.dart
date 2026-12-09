import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../notation/pitch.dart';
import '../notation/staff_painter.dart';
import 'connection_panel.dart';
import 'keep_screen_on.dart';

/// Blank grand staff showing whatever keys are pressed.
class FreePlayPage extends StatelessWidget {
  const FreePlayPage({super.key, required this.services});
  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final kb = services.keyboard;
    return KeepScreenOn(child: Focus(
      autofocus: true,
      onKeyEvent: (_, event) => computerKeyboardAsPiano(services, event),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Free play'),
          actions: [ThemeToggle(services), ConnectionChip(midi: services.midi), const SizedBox(width: 16)],
        ),
        endDrawer: ConnectionPanel(midi: services.midi),
        body: ListenableBuilder(
          listenable: Listenable.merge([kb, services.midi]),
          builder: (context, _) {
            final saved = services.midi.saved;
            return Column(children: [
              Expanded(
                child: CustomPaint(
                  size: Size.infinite,
                  painter: GrandStaffPainter(
                    held: kb.held.keys.toSet(),
                    sustained: kb.sustained,
                    pedalDown: kb.pedalDown,
                    lowKey: saved?.low ?? 21,
                    highKey: saved?.high ?? 108,
                    ink: scheme.onSurface,
                    noteColor: scheme.primary,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 24),
                child: Text(
                  kb.sounding.isEmpty ? ' ' : kb.sounding.map(noteName).join('  '),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ]);
          },
        ),
      ),
    ));
  }
}

/// How hard the computer keyboard "strikes" keys; digits 1–9 change it.
int _testVelocity = 90;

/// Lets you test without a piano: A S D F G H J K L ; = C4..E5 white keys,
/// W E T Y U O P = black keys, Right Shift = sustain pedal, digits 1–9 =
/// how hard the next keys are struck (1 very soft ... 9 very loud; for
/// trying dynamics feedback).
KeyEventResult computerKeyboardAsPiano(AppServices services, KeyEvent event) {
  const map = {
    'a': 60, 'w': 61, 's': 62, 'e': 63, 'd': 64, 'f': 65, 't': 66, 'g': 67,
    'y': 68, 'h': 69, 'u': 70, 'j': 71, 'k': 72, 'o': 73, 'l': 74, 'p': 75, ';': 76,
  };
  if (event is KeyRepeatEvent) return KeyEventResult.ignored;
  final down = event is KeyDownEvent;
  final kb = services.keyboard;
  if (event.logicalKey == LogicalKeyboardKey.shiftRight) {
    kb.pedal(down);
    return KeyEventResult.handled;
  }
  final digit = int.tryParse(event.logicalKey.keyLabel);
  if (digit != null && digit >= 1 && digit <= 9) {
    if (down) _testVelocity = 14 * digit;
    return KeyEventResult.handled;
  }
  final note = map[event.logicalKey.keyLabel.toLowerCase()];
  if (note == null) return KeyEventResult.ignored;
  down ? kb.noteOn(note, _testVelocity) : kb.noteOff(note);
  return KeyEventResult.handled;
}
