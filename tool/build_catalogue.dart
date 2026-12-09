// ignore_for_file: avoid_print
// Builds index.json for a bundled catalogue folder, so the app can list
// songs without parsing every score at startup.
//
//   dart run tool/build_catalogue.dart assets/catalogue/public assets/catalogue/church assets/catalogue/soundtracks
//
// Each folder may have a catalogue.json: { "<file>": { "title", "composer",
// "categories": [..] or "category", "id", "difficulty", ... } }. Anything missing
// comes from the score itself. "difficulty" is the hand grade (1–5, see
// docs/DIFFICULTY.md); songs without one get the estimate from their notes.
import 'dart:convert';
import 'dart:io';

import 'package:piano_learn/score/musicxml_parser.dart';

void main(List<String> args) {
  var failed = 0;
  for (final dir in args) {
    final metaFile = File('$dir/catalogue.json');
    final meta = metaFile.existsSync()
        ? (jsonDecode(metaFile.readAsStringSync()) as Map<String, dynamic>)
        : <String, dynamic>{};
    final folder = dir.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty).last;
    final entries = <Map<String, Object?>>[];
    final files = Directory(dir)
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where((n) => RegExp(r'\.(mxl|musicxml)$').hasMatch(n))
        .toList()
      ..sort();
    for (final name in files) {
      try {
        final s = parseScoreBytes(File('$dir/$name').readAsBytesSync(), fileName: name);
        if (s.notes.isEmpty) throw const FormatException('no notes');
        final m = (meta[name] as Map<String, dynamic>?) ?? const {};
        final cats = m['categories'] ?? (m['category'] != null ? [m['category']] : const []);
        entries.add({
          'id': m['id'] ?? 'cat:$folder/$name',
          'file': name,
          'title': m['title'] ?? s.title,
          'composer': m['composer'] ?? s.composer,
          'categories': cats,
          'keyName': s.keyName,
          'difficulty': _grade(m['difficulty'], name) ?? s.difficulty,
          'measures': s.measures.length,
        });
      } catch (e) {
        failed++;
        stderr.writeln('FAIL $dir/$name: $e');
      }
    }
    File('$dir/index.json').writeAsStringSync(const JsonEncoder.withIndent(' ').convert(entries));
    print('$dir: ${entries.length} songs');
  }
  exit(failed == 0 ? 0 : 1);
}

int? _grade(Object? v, String name) {
  if (v == null) return null;
  if (v is int && v >= 1 && v <= 5) return v;
  throw FormatException('difficulty for $name must be 1-5, not $v');
}
