// ignore_for_file: avoid_print
// Parses MusicXML/MXL files with the app's parser and prints a summary line
// per file. Exits 1 if any file fails or has no notes.
//
//   dart run tool/check_scores.dart file1.musicxml file2.mxl ...
import 'dart:io';

import 'package:piano_learn/score/musicxml_parser.dart';

void main(List<String> args) {
  var failed = 0;
  final paths = [
    for (final a in args)
      if (FileSystemEntity.isDirectorySync(a))
        ...(Directory(a).listSync().whereType<File>().map((f) => f.path).where((p) => RegExp(r'\.(mxl|musicxml|xml)$').hasMatch(p)).toList()..sort())
      else
        a,
  ];
  for (final path in paths) {
    try {
      final s = parseScoreBytes(File(path).readAsBytesSync(), fileName: path.split(RegExp(r'[/\\]')).last);
      if (s.notes.isEmpty) throw const FormatException('no notes');
      final staves = s.notes.map((n) => n.staff).toSet().length;
      print('OK   $path | ${s.title} | ${s.composer ?? '-'} | ${s.keyName} | '
          'diff ${s.difficulty} | ${s.measures.length} bars | ${s.notes.length} notes | $staves staves');
    } catch (e) {
      failed++;
      print('FAIL $path | $e');
    }
  }
  exit(failed == 0 ? 0 : 1);
}
