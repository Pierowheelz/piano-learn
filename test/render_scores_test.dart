// Renders bundled songs with ScorePainter to PNG files, for checking the
// engraving by eye. Skipped unless RENDER_DIR is set:
//
//   RENDER_DIR=/tmp/render RENDER_SONGS="public/mountain_king.mxl:58,public/twinkle.musicxml" flutter test test/render_scores_test.dart
//
// Each entry is <file under assets/catalogue>[:<bar number>], or an exercise
// id such as exercise=scale:F-major:both:2oct; five lines are drawn starting with
// the line that holds that bar (default: the first).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/exercises/exercises.dart';
import 'package:piano_learn/notation/glyphs.dart';
import 'package:piano_learn/notation/score_layout.dart';
import 'package:piano_learn/notation/score_painter.dart';
import 'package:piano_learn/score/musicxml_parser.dart';

void main() {
  final dir = Platform.environment['RENDER_DIR'];
  final songs = (Platform.environment['RENDER_SONGS'] ?? '').split(',').where((s) => s.isNotEmpty).toList();

  test('render songs', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final font = File('assets/fonts/Bravura.otf').readAsBytesSync();
    await (FontLoader('Bravura')..addFont(Future.value(ByteData.sublistView(font)))).load();
    Directory(dir!).createSync(recursive: true);
    for (final entry in songs) {
      final exercise = entry.startsWith('exercise=') ? ExerciseSpec.tryParse(entry.substring(9)) : null;
      final [file, ...rest] = exercise == null ? entry.split(':') : [entry.substring(9).replaceAll(':', '_')];
      final score = exercise?.build() ?? parseScoreBytes(File('assets/catalogue/$file').readAsBytesSync(), fileName: file);
      final sp = double.tryParse(Platform.environment['RENDER_SP'] ?? '') ?? 9.0;
      final lines = int.tryParse(Platform.environment['RENDER_LINES'] ?? '') ?? 5;
      final lineWidth = double.tryParse(Platform.environment['RENDER_WIDTH'] ?? '') ?? 120.0;
      final layout = ScoreLayout(score, lineWidth);
      final bar = rest.isEmpty ? null : rest.first;
      final mi = bar == null ? 0 : score.measures.indexWhere((m) => m.number == bar);
      final first = layout.lines.indexWhere((l) => l.first <= mi && l.last >= mi);
      final painter = ScorePainter(
        layout: layout,
        sp: sp,
        linePos: first.toDouble(),
        style: const ScoreStyle(
          ink: Color(0xFF000000),
          wrong: Color(0xFFFF0000),
          loopTint: Color(0x00000000),
          loopMarker: Color(0x00000000),
          labelBg: Color(0xFF000000),
          labelInk: Color(0xFFFFFFFF),
          labelAccent: Color(0xFFFFEB3B),
        ),
        colorFor: (_) => const Color(0xFF000000),
        wrongNotes: const [],
        loop: null,
        version: 0,
        glyphs: GlyphCache(),
        dynamics: const DynamicsOverlay(report: null, followed: Color(0xFF000000), notFollowed: Color(0xFF000000)),
      );
      final shown = layout.lines.skip(first).take(lines);
      final size = Size((lineWidth + ScorePainter.leftMargin + 1) * sp, shown.fold(0.0, (h, l) => h + l.step) * sp);
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..drawColor(const Color(0xFFFFFFFF), BlendMode.src);
      painter.paint(canvas, size);
      final image = await recorder.endRecording().toImage(size.width.ceil(), size.height.ceil());
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final name = '${file.split('/').last.split('.').first}_${bar ?? 'start'}.png';
      File('$dir/$name').writeAsBytesSync(png!.buffer.asUint8List());
    }
  }, skip: dir == null ? 'set RENDER_DIR to render' : false);
}
