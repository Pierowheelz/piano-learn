import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../exercises/exercise_progress.dart';
import '../progress/progress_store.dart';
import 'song_library.dart';

// A library export or song pack is a .zip holding piano-learn.json and the song files it lists:
//
//   {
//     "format": 1,
//     "songs": [{"id", "file": "songs/…", "title", "composer", "difficulty", "fixedDifficulty", "categories"}],
//     "details": {…},   // optional: SongLibrary.detailsJson()
//     "history": {"songs": {…}, "exercises": {…}}   // optional: ProgressStore and ExerciseProgress toJson()
//   }
//
// Song ids travel with the songs, so importing an updated pack replaces its songs and keeps their
// history. tool/make_pack.dart writes the same format, songs only, from catalogue folders.

/// The parts of a library export; the export and import dialogs have a checkbox for each.
enum TransferPart { songs, details, history }

const manifestName = 'piano-learn.json';
const transferFormat = 1;

/// Zips up the [parts] chosen. Songs are the imported ones (bundled songs are in every build);
/// details and history cover every song.
Future<Uint8List> exportLibrary({
  required SongLibrary library,
  required ProgressStore progress,
  required ExerciseProgress exercises,
  required Set<TransferPart> parts,
}) async {
  final archive = Archive();
  final songs = <Map<String, Object?>>[];
  if (parts.contains(TransferPart.songs)) {
    for (final s in library.songs.where((s) => !s.bundled)) {
      final Uint8List bytes;
      try {
        bytes = await File(s.path).readAsBytes();
      } on FileSystemException {
        continue; // its file is gone, so there's nothing to send
      }
      final file = 'songs/${songs.length + 1}.${s.path.toLowerCase().endsWith('.mxl') ? 'mxl' : 'musicxml'}';
      archive.addFile(ArchiveFile.bytes(file, bytes));
      songs.add({
        'id': s.id,
        'file': file,
        'title': s.title,
        'composer': s.composer,
        'difficulty': s.difficulty,
        if (s.fixedDifficulty) 'fixedDifficulty': true,
        if (s.builtInCategories.isNotEmpty) 'categories': s.builtInCategories,
      });
    }
  }
  final manifest = {
    'format': transferFormat,
    'songs': songs,
    if (parts.contains(TransferPart.details)) 'details': library.detailsJson(),
    if (parts.contains(TransferPart.history)) 'history': {'songs': progress.toJson(), 'exercises': exercises.toJson()},
  };
  archive.addFile(ArchiveFile.bytes(manifestName, utf8.encode(jsonEncode(manifest))));
  return ZipEncoder().encodeBytes(archive);
}

/// A library export or song pack, read and checked but not yet imported.
class LibraryPack {
  LibraryPack._(this.songs, this.details, this.history);

  final List<PackSong> songs;
  final Map<String, dynamic>? details;
  final Map<String, dynamic>? history;

  Set<TransferPart> get parts => {
        if (songs.isNotEmpty) TransferPart.songs,
        if (details != null) TransferPart.details,
        if (history != null) TransferPart.history,
      };

  /// Songs [details] has data for.
  int get detailCount => (details?['songs'] as Map?)?.length ?? 0;

  /// Songs with runs in [history].
  int get historyCount => ((history?['songs'] as Map?)?['runs'] as Map?)?.length ?? 0;

  static LibraryPack decode(Uint8List bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('Not a zip file');
    }
    final manifest = archive.findFile(manifestName);
    if (manifest == null) throw const FormatException('Not a Piano Learn library export or song pack');
    final m = jsonDecode(utf8.decode(manifest.content)) as Map<String, dynamic>;
    if ((m['format'] as int? ?? 0) > transferFormat) {
      throw const FormatException('Made by a newer version of Piano Learn. Update the app to import it');
    }
    final songs = [
      for (final e in (m['songs'] as List? ?? const []).cast<Map<String, dynamic>>())
        PackSong(
          id: e['id'] as String,
          fileName: e['file'] as String,
          bytes: (archive.findFile(e['file'] as String) ?? (throw FormatException('${e['file']} is missing'))).content,
          title: e['title'] as String?,
          composer: e['composer'] as String?,
          difficulty: e['difficulty'] as int?,
          fixedDifficulty: e['fixedDifficulty'] as bool? ?? false,
          categories: [...?(e['categories'] as List?)?.cast<String>()],
        ),
    ];
    return LibraryPack._(songs, m['details'] as Map<String, dynamic>?, m['history'] as Map<String, dynamic>?);
  }
}

/// What an import did, for the message afterwards.
class ImportResult {
  int added = 0, replaced = 0, detailed = 0;
  bool history = false;
  List<String> failed = [];

  String get summary => [
        if (added > 0) 'Added ${_songs(added)}',
        if (replaced > 0) 'Updated ${_songs(replaced)}',
        if (detailed > 0) 'Details for ${_songs(detailed)}',
        if (history) 'Practice history added',
        if (failed.isNotEmpty) '${_songs(failed.length)} failed',
      ].join('. ').ifEmpty('Nothing to import');

  static String _songs(int n) => '$n ${n == 1 ? 'song' : 'songs'}';
}

/// Imports the [parts] chosen from [pack]. Songs go first, so details for them apply too.
/// Nothing that isn't in [parts] is touched.
Future<ImportResult> importLibrary(
  LibraryPack pack,
  Set<TransferPart> parts, {
  required SongLibrary library,
  required ProgressStore progress,
  required ExerciseProgress exercises,
}) async {
  final result = ImportResult();
  if (parts.contains(TransferPart.songs)) {
    final r = await library.addPackSongs(pack.songs);
    result
      ..added = r.added
      ..replaced = r.replaced
      ..failed = r.failed;
  }
  if (parts.contains(TransferPart.details) && pack.details != null) {
    result.detailed = await library.applyDetails(pack.details!);
  }
  final history = pack.history;
  if (parts.contains(TransferPart.history) && history != null) {
    await progress.merge(history['songs'] as Map<String, dynamic>? ?? {});
    exercises.merge(history['exercises'] as Map<String, dynamic>? ?? {});
    result.history = true;
  }
  return result;
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
