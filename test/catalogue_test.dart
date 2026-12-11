import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/score/musicxml_parser.dart';

import 'private_songs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('public catalogue index lists bundled files that parse', () async {
    const dir = 'assets/catalogue/public';
    final index = jsonDecode(await rootBundle.loadString('$dir/index.json')) as List;
    expect(index.length, greaterThanOrEqualTo(100));
    final ids = <String>{};
    for (final e in index.cast<Map<String, dynamic>>()) {
      expect(ids.add(e['id'] as String), isTrue, reason: 'duplicate id ${e['id']}');
      expect((e['categories'] as List), isNotEmpty, reason: '${e['file']} has no category');
    }
    // Spot-check that a few entries load from the bundle.
    for (final e in index.take(5).cast<Map<String, dynamic>>()) {
      final bytes = (await rootBundle.load('$dir/${e['file']}')).buffer.asUint8List();
      expect(parseScoreBytes(bytes, fileName: e['file'] as String).measures.length, e['measures']);
    }
  });

  test('private song pack folders: every file parses and has a category', () {
    for (final dir in privateCatalogues) {
      final index = jsonDecode(File('$dir/index.json').readAsStringSync()) as List;
      expect(index.length, greaterThanOrEqualTo(30), reason: dir);
      for (final e in index.cast<Map<String, dynamic>>()) {
        expect((e['categories'] as List), isNotEmpty, reason: '${e['file']} has no category');
        final s = parseScoreBytes(File('$dir/${e['file']}').readAsBytesSync(), fileName: e['file'] as String);
        expect(s.measures.length, e['measures'], reason: e['file'] as String);
      }
    }
  }, skip: skipWithoutPrivateSongs);
}
