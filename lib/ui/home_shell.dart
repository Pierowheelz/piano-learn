import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import 'library_page.dart';
import 'practice_page.dart';
import 'settings_menu.dart';

/// Below this width the sections are switched from a bottom bar, not a side rail.
const _railBreakpoint = 840.0;

const _destinations = [
  (label: 'Library', icon: Icons.library_music_outlined, selectedIcon: Icons.library_music),
  (label: 'Practice', icon: Icons.fitness_center_outlined, selectedIcon: Icons.fitness_center),
];

/// The app's home: the song library and the practice section side by side,
/// each a full page of its own that keeps its state while the other shows.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.services});
  final AppServices services;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  var _index = 0;
  // Keeps the pages' state when the layout flips between rail and bar.
  final _pagesKey = GlobalKey();
  final _scopes = [FocusScopeNode(debugLabel: 'Library'), FocusScopeNode(debugLabel: 'Practice')];
  final _messengers = [GlobalKey<ScaffoldMessengerState>(), GlobalKey<ScaffoldMessengerState>()];

  /// Shows [message] in the section on screen.
  void _toast(String message) => _messengers[_index].currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  @override
  void dispose() {
    for (final s in _scopes) {
      s.dispose();
    }
    super.dispose();
  }

  void _go(int index) {
    if (index == _index) return;
    setState(() => _index = index);
    // Keyboard shortcuts belong to the section on screen.
    _scopes[index].requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final rail = media.size.width >= _railBreakpoint;
    // The bar steps aside for the on-screen keyboard.
    final bar = !rail && media.viewInsets.bottom == 0;
    final pages = [LibraryPage(services: widget.services), PracticePage(services: widget.services)];
    // Opened from the shell's context: the cog's own is replaced when the layout flips.
    final settings = IconButton(
      tooltip: 'Settings',
      icon: const Icon(Icons.settings_outlined),
      onPressed: () => showSettings(this.context, widget.services, _toast),
    );

    final body = MediaQuery.removePadding(
      context: context,
      removeLeft: rail,
      removeBottom: bar,
      child: IndexedStack(
        key: _pagesKey,
        index: _index,
        children: [
          for (final (i, page) in pages.indexed)
            FocusScope(
              node: _scopes[i],
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                descendantsAreTraversable: i == _index,
                // Each section shows its own snack bars.
                child: ScaffoldMessenger(key: _messengers[i], child: page),
              ),
            ),
        ],
      ),
    );

    return PopScope(
      // Back from Practice returns to the library before leaving the app.
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // An open drawer closes first (this PopScope would otherwise swallow it).
        if (ModalRoute.of(context)?.willHandlePopInternally ?? false) {
          Navigator.of(context).pop();
        } else {
          _go(0);
        }
      },
      child: Material(
        child: rail
            ? Row(children: [
                NavigationRail(
                  labelType: NavigationRailLabelType.all,
                  selectedIndex: _index,
                  onDestinationSelected: _go,
                  trailing: Padding(padding: const EdgeInsets.only(bottom: 12), child: settings),
                  trailingAtBottom: true,
                  destinations: [
                    for (final d in _destinations)
                      NavigationRailDestination(
                        icon: Icon(d.icon),
                        selectedIcon: Icon(d.selectedIcon),
                        label: Text(d.label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: body),
              ])
            : Column(children: [
                Expanded(child: body),
                if (bar)
                  // The cog sits at the bar's left end, on the bar's own colour.
                  ColoredBox(
                    color: Theme.of(context).colorScheme.surfaceContainer,
                    child: Row(children: [
                      Padding(padding: const EdgeInsets.only(left: 8), child: settings),
                      Expanded(
                        child: NavigationBar(
                          backgroundColor: Colors.transparent,
                          selectedIndex: _index,
                          onDestinationSelected: _go,
                          destinations: [
                            for (final d in _destinations)
                              NavigationDestination(icon: Icon(d.icon), selectedIcon: Icon(d.selectedIcon), label: d.label),
                          ],
                        ),
                      ),
                    ]),
                  ),
              ]),
      ),
    );
  }
}
