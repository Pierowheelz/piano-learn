import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'input/keyboard_state.dart';
import 'midi/midi_connection.dart';
import 'notation/pitch.dart';
import 'notation/staff_painter.dart';
import 'ui/connection_panel.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final keyboard = KeyboardState();
  final midi = MidiConnection(keyboard, await SharedPreferences.getInstance());
  runApp(PianoLearnApp(keyboard: keyboard, midi: midi));
  await midi.init();
}

class PianoLearnApp extends StatelessWidget {
  const PianoLearnApp({super.key, required this.keyboard, required this.midi});

  final KeyboardState keyboard;
  final MidiConnection midi;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Piano Learn',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF0284C7)),
      darkTheme: ThemeData(colorSchemeSeed: const Color(0xFF0284C7), brightness: Brightness.dark),
      home: StaffPage(keyboard: keyboard, midi: midi),
    );
  }
}

class StaffPage extends StatefulWidget {
  const StaffPage({super.key, required this.keyboard, required this.midi});

  final KeyboardState keyboard;
  final MidiConnection midi;

  @override
  State<StaffPage> createState() => _StaffPageState();
}

class _StaffPageState extends State<StaffPage> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  @override
  void initState() {
    super.initState();
    // First run: open the connection panel straight away.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.midi.saved == null) _scaffoldKey.currentState?.openEndDrawer();
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) => _computerKeyboard(event),
      child: Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          title: const Text('Piano Learn'),
          actions: [
            ConnectionChip(midi: widget.midi, onPressed: () => _scaffoldKey.currentState?.openEndDrawer()),
            const SizedBox(width: 16),
          ],
        ),
        endDrawer: ConnectionPanel(midi: widget.midi),
        body: ListenableBuilder(
          listenable: Listenable.merge([widget.keyboard, widget.midi]),
          builder: (context, _) {
            final kb = widget.keyboard;
            final saved = widget.midi.saved;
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
    );
  }

  /// Lets you test without a piano: A S D F G H J K L ; = C4..E5 white keys,
  /// W E T Y U O P = black keys, Space = sustain pedal.
  KeyEventResult _computerKeyboard(KeyEvent event) {
    const map = {
      'a': 60, 'w': 61, 's': 62, 'e': 63, 'd': 64, 'f': 65, 't': 66, 'g': 67,
      'y': 68, 'h': 69, 'u': 70, 'j': 71, 'k': 72, 'o': 73, 'l': 74, 'p': 75, ';': 76,
    };
    if (event is KeyRepeatEvent) return KeyEventResult.ignored;
    final down = event is KeyDownEvent;
    if (event.logicalKey == LogicalKeyboardKey.space) {
      widget.keyboard.pedal(down);
      return KeyEventResult.handled;
    }
    final note = map[event.logicalKey.keyLabel.toLowerCase()];
    if (note == null) return KeyEventResult.ignored;
    down ? widget.keyboard.noteOn(note, 90) : widget.keyboard.noteOff(note);
    return KeyEventResult.handled;
  }
}
