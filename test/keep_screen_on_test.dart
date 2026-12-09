import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/ui/keep_screen_on.dart';

void main() {
  late List<bool> calls;

  setUp(() {
    KeepScreenOn.reset();
    calls = [];
    KeepScreenOn.setLock = calls.add;
  });

  Widget app(Widget home) => MaterialApp(home: home);

  testWidgets('on while the page is open, off when it closes', (tester) async {
    await tester.pumpWidget(app(Builder(
      builder: (context) => TextButton(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const KeepScreenOn(child: Text('play')))),
        child: const Text('open'),
      ),
    )));
    expect(calls, isEmpty, reason: 'other pages sleep normally');

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(calls, [true]);

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(calls, [true, false]);
  });

  testWidgets('swapping one kept-on page for another never lets go', (tester) async {
    await tester.pumpWidget(app(Builder(
      builder: (context) => KeepScreenOn(
        child: TextButton(
          onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const KeepScreenOn(child: Text('next')))),
          child: const Text('swap'),
        ),
      ),
    )));
    await tester.tap(find.text('swap'));
    await tester.pumpAndSettle();
    expect(find.text('next'), findsOneWidget);
    expect(calls, [true]);
  });

  testWidgets('let go in the background, back on return', (tester) async {
    await tester.pumpWidget(app(const KeepScreenOn(child: Text('play'))));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(calls, [true, false]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(calls, [true, false, true]);
  });

  testWidgets('a page opened after a trip to the background still takes the lock', (tester) async {
    await tester.pumpWidget(app(const KeepScreenOn(child: Text('play'))));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pumpWidget(app(const Text('library')));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(app(const KeepScreenOn(child: Text('play again'))));
    expect(calls, [true, false, true]);
  });
}
