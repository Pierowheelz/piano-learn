import 'package:flutter/rendering.dart';

/// SMuFL code points (Bravura).
abstract final class G {
  static const brace = '';
  static const gClef = '';
  static const cClef = '';
  static const fClef = '';
  static const timeSig0 = 0xE080;
  static const noteheadDoubleWhole = '';
  static const noteheadWhole = '';
  static const noteheadHalf = '';
  static const noteheadBlack = '';
  static const augmentationDot = '';
  static const flagsUp = ['', '', '', ''];
  static const flagsDown = ['', '', '', ''];
  static const flat = '';
  static const natural = '';
  static const sharp = '';
  static const doubleSharp = '';
  static const doubleFlat = '';
  static const restWhole = '';
  static const restHalf = '';
  static const restQuarter = '';
  static const rest8th = '';
  static const rest16th = '';
  static const rest32nd = '';
  static const rest64th = '';

  static const timeSigCommon = '\uE08A';
  static const timeSigCut = '\uE08B';
  static const segno = '\uE047';
  static const coda = '\uE048';
  static const tuplet0 = 0xE880;
  static const accentAbove = '\uE4A0', accentBelow = '\uE4A1';
  static const staccatoAbove = '\uE4A2', staccatoBelow = '\uE4A3';
  static const tenutoAbove = '\uE4A4', tenutoBelow = '\uE4A5';
  static const staccatissimoAbove = '\uE4A6', staccatissimoBelow = '\uE4A7';
  static const marcatoAbove = '\uE4AC', marcatoBelow = '\uE4AD';
  static const fermataAbove = '\uE4C0', fermataBelow = '\uE4C1';
  static const trill = '\uE566';
  static const turn = '\uE567';
  static const shortTrill = '\uE56C'; // MusicXML inverted-mordent
  static const mordent = '\uE56D';
  static const ottavaAlta = '\uE511', ottavaBassaVb = '\uE51C'; // "8va", "8vb"
  static const quindicesimaAlta = '\uE515', quindicesimaBassaMb = '\uE51D';
  static const ventiduesimaAlta = '\uE518', ventiduesimaBassaMb = '\uE51E';
  static const pedalPed = '\uE650';
  static const pedalUp = '\uE655';

  static String timeSigDigits(int n) => String.fromCharCodes('$n'.codeUnits.map((c) => timeSig0 + c - 48));
  static String tupletDigits(int n) => String.fromCharCodes('$n'.codeUnits.map((c) => tuplet0 + c - 48));
}

/// Caches laid-out glyphs; painting music re-uses the same few dozen shapes.
class GlyphCache {
  final _cache = <(String, double, Color), TextPainter>{};

  TextPainter get(String glyph, double fontSize, Color color) {
    final key = (glyph, fontSize, color);
    final cached = _cache[key];
    if (cached != null) return cached;
    if (_cache.length > 400) _cache.clear();
    final tp = TextPainter(
      text: TextSpan(
        text: glyph,
        style: TextStyle(fontFamily: 'Bravura', fontSize: fontSize, color: color, height: 1),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    return _cache[key] = tp;
  }

  /// Paints [glyph] with its SMuFL origin (left, baseline) at [at].
  /// [fontSize] is 4 staff spaces for normal-size music.
  double paint(Canvas canvas, String glyph, Offset at, double fontSize, Color color, {bool center = false}) {
    final tp = get(glyph, fontSize, color);
    final baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    tp.paint(canvas, Offset(at.dx - (center ? tp.width / 2 : 0), at.dy - baseline));
    return tp.width;
  }
}
