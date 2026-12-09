import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:piano_learn/app_services.dart';
import 'package:piano_learn/input/keyboard_state.dart';
import 'package:piano_learn/library/song_library.dart';
import 'package:piano_learn/midi/midi_connection.dart';
import 'package:piano_learn/practice/metronome.dart';
import 'package:piano_learn/practice/piano_synth.dart';
import 'package:piano_learn/ui/practice_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('the settings panel holds the fingering and feedback switches, and remembers them', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final keyboard = KeyboardState();
    final services = AppServices(
      keyboard: keyboard,
      midi: MidiConnection(keyboard, prefs),
      library: SongLibrary(),
      metronome: Metronome(),
      synth: PianoSynth(),
      prefs: prefs,
    );
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(onPressed: () => showPracticeSettings(context, services), child: const Text('open')),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(services.showFingering.value, isFalse);
    await tester.tap(find.text('Suggested fingering'));
    await tester.pump();
    expect(services.showFingering.value, isTrue);
    expect(prefs.getBool('showFingering'), isTrue);

    expect(services.feedback.timing.value, isTrue);
    await tester.tap(find.text('Timing feedback'));
    await tester.pump();
    expect(services.feedback.timing.value, isFalse);
    expect(find.text('Dynamics feedback'), findsOneWidget);
  });
}
