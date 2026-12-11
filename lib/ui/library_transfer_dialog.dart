import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../library/library_transfer.dart';

const _titles = {
  TransferPart.songs: 'Songs',
  TransferPart.details: 'Favourites, categories and scores',
  TransferPart.history: 'Practice history',
};

/// Asks which parts to export or import, all ticked to start with. [options] gives the parts on
/// offer, each with a line saying what it holds. Null if cancelled.
Future<Set<TransferPart>?> chooseTransferParts(
  BuildContext context, {
  required String title,
  required String action,
  required Map<TransferPart, String> options,
}) =>
    showDialog<Set<TransferPart>>(
      context: context,
      builder: (_) => _TransferDialog(title: title, action: action, options: options),
    );

class _TransferDialog extends StatefulWidget {
  const _TransferDialog({required this.title, required this.action, required this.options});
  final String title;
  final String action;
  final Map<TransferPart, String> options;

  @override
  State<_TransferDialog> createState() => _TransferDialogState();
}

class _TransferDialogState extends State<_TransferDialog> {
  late final _ticked = {...widget.options.keys};

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final MapEntry(key: part, value: detail) in widget.options.entries)
              CheckboxListTile(
                title: Text(_titles[part]!),
                subtitle: Text(detail),
                value: _ticked.contains(part),
                onChanged: (v) => setState(() => v == true ? _ticked.add(part) : _ticked.remove(part)),
              ),
          ])),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: _ticked.isEmpty ? null : () => Navigator.pop(context, _ticked),
            child: Text(widget.action),
          ),
        ],
      );
}

String _count(int n, String one) => '$n $one${n == 1 ? '' : 's'}';

/// Export library: choose the parts, then where to save the .zip. Returns a message to show, or
/// null if cancelled.
Future<String?> exportLibraryFlow(BuildContext context, AppServices services) async {
  final imported = services.library.songs.where((s) => !s.bundled).length;
  final parts = await chooseTransferParts(context, title: 'Export library', action: 'Export', options: {
    if (imported > 0) TransferPart.songs: '${_count(imported, 'imported song')}, with their titles and sections',
    TransferPart.details: 'Favourites, your categories, hidden songs, best scores and play counts',
    TransferPart.history: 'Every run, trouble bars, practice time and exercise scores',
  });
  if (parts == null) return null;
  final bytes = await exportLibrary(
    library: services.library,
    progress: services.progress,
    exercises: services.exercises,
    parts: parts,
  );
  final saved = await FilePicker.saveFile(
    dialogTitle: 'Export library',
    fileName: 'piano-learn-${DateTime.now().toIso8601String().substring(0, 10)}.zip',
    bytes: bytes,
    mimeType: 'application/zip',
    allowedExtensions: ['zip'],
  );
  return saved == null ? null : 'Library exported';
}

/// Import library: pick a library export or song pack, then [importPackFlow].
Future<String?> importLibraryFlow(BuildContext context, AppServices services) async {
  final file = await FilePicker.pickFile(
    dialogTitle: 'Import library',
    type: Platform.isAndroid ? FileType.any : FileType.custom,
    allowedExtensions: Platform.isAndroid ? null : ['zip'],
  );
  if (file == null) return null;
  final bytes = await file.xFile.readAsBytes();
  if (!context.mounted) return null;
  return importPackFlow(context, services, bytes);
}

/// Import a library export or song pack: choose which of its parts to bring in. Returns a message
/// to show (with any songs that failed), or null if cancelled.
Future<String?> importPackFlow(BuildContext context, AppServices services, Uint8List bytes) async {
  final pack = LibraryPack.decode(bytes);
  if (pack.parts.isEmpty) return 'Nothing to import in that file';
  final parts = await chooseTransferParts(context, title: 'Import library', action: 'Import', options: {
    if (pack.songs.isNotEmpty) TransferPart.songs: '${_count(pack.songs.length, 'song')}; ones already here are updated',
    if (pack.details != null)
      TransferPart.details: 'Favourites, categories, hidden songs and scores for ${_count(pack.detailCount, 'song')}',
    if (pack.history != null)
      TransferPart.history: 'Runs, trouble bars, practice time and exercise scores, added to what\'s here',
  });
  if (parts == null) return null;
  final result = await importLibrary(
    pack,
    parts,
    library: services.library,
    progress: services.progress,
    exercises: services.exercises,
  );
  return [result.summary, ...result.failed].join('\n');
}
