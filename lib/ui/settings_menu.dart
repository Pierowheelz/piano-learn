import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import 'library_transfer_dialog.dart';

typedef _Flow = Future<String?> Function(BuildContext context, AppServices services);

/// Dark mode, and exporting or importing the library. [onMessage] shows how an export or import went.
Future<void> showSettings(BuildContext context, AppServices services, ValueChanged<String> onMessage) async {
  final chosen = await showDialog<(String, _Flow)>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Settings'),
      children: [
        SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ValueListenableBuilder(
                valueListenable: services.themeMode,
                builder: (context, mode, _) => SwitchListTile(
                  secondary: const Icon(Icons.dark_mode_outlined),
                  title: const Text('Dark mode'),
                  value:
                      mode == ThemeMode.dark ||
                      (mode == ThemeMode.system && MediaQuery.platformBrightnessOf(context) == Brightness.dark),
                  onChanged: (on) => services.setThemeMode(on ? ThemeMode.dark : ThemeMode.light),
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.upload_outlined),
                title: const Text('Export library'),
                subtitle: const Text('Back up or share your songs, favourites and practice history'),
                onTap: () => Navigator.pop(context, ('Export', exportLibraryFlow)),
              ),
              ListTile(
                leading: const Icon(Icons.download_outlined),
                title: const Text('Import library'),
                subtitle: const Text('From a library export or a song pack'),
                onTap: () => Navigator.pop(context, ('Import', importLibraryFlow)),
              ),
            ],
          ),
        ),
      ],
    ),
  );
  if (chosen == null || !context.mounted) return;
  final (verb, flow) = chosen;
  try {
    final message = await flow(context, services);
    if (message != null) onMessage(message);
  } catch (e) {
    onMessage('$verb failed: $e');
  }
}
