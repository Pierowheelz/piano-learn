import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import 'library_page.dart';
import 'practice_page.dart';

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
                child: ScaffoldMessenger(child: page),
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
                  NavigationBar(
                    selectedIndex: _index,
                    onDestinationSelected: _go,
                    destinations: [
                      for (final d in _destinations)
                        NavigationDestination(icon: Icon(d.icon), selectedIcon: Icon(d.selectedIcon), label: d.label),
                    ],
                  ),
              ]),
      ),
    );
  }
}
