// ignore_for_file: avoid_print
// Builds a song pack: a .zip of catalogue folders that the app imports like a
// library export (Import, then pick the .zip). For songs that can't be bundled
// in the public app, such as a private collection.
//
//   dart run tool/build_catalogue.dart <folder>...      # writes each folder's index.json
//   dart run tool/make_pack.dart -o my-songs.zip <folder>...
//
// Songs keep their catalogue ids (cat:<folder>/<file>), so importing a newer
// pack updates them and keeps their history. The format is described in
// lib/library/library_transfer.dart.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

void main(List<String> args) {
  final o = args.indexOf('-o');
  if (o < 0 || o + 1 >= args.length || args.length < 3) {
    stderr.writeln('usage: dart run tool/make_pack.dart -o <pack.zip> <catalogue folder>...');
    exit(64);
  }
  final out = args[o + 1];
  final dirs = [...args.sublist(0, o), ...args.sublist(o + 2)];
  final archive = Archive();
  final songs = <Map<String, Object?>>[];
  for (final dir in dirs) {
    final indexFile = File('$dir/index.json');
    if (!indexFile.existsSync()) {
      stderr.writeln('$dir has no index.json: run tool/build_catalogue.dart on it first');
      exit(1);
    }
    final folder = dir.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty).last;
    final index = (jsonDecode(indexFile.readAsStringSync()) as List).cast<Map<String, dynamic>>();
    for (final e in index) {
      final file = 'songs/$folder/${e['file']}';
      archive.addFile(ArchiveFile.bytes(file, File('$dir/${e['file']}').readAsBytesSync()));
      songs.add({
        'id': e['id'],
        'file': file,
        'title': e['title'],
        'composer': e['composer'],
        'difficulty': e['difficulty'],
        'fixedDifficulty': true,
        'categories': e['categories'],
      });
    }
    print('$dir: ${index.length} songs');
  }
  archive.addFile(ArchiveFile.bytes('piano-learn.json', utf8.encode(jsonEncode({'format': 1, 'songs': songs}))));
  File(out)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
  print('Wrote $out: ${songs.length} songs');
}
