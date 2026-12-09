// ignore_for_file: avoid_print
// Lists MusicXML elements and attributes used by the given files, ranked by
// how many files use them, so parser gaps can be prioritised. Elements the
// parser reads (or deliberately ignores) are listed in `handled` and hidden
// unless --all is passed.
//
//   dart run tool/audit_musicxml.dart [--all] assets/catalogue/public assets/catalogue/church ...
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// "parent/child" element keys (and "element@attr" attribute keys) that the
/// parser consumes or that don't affect playback or the page.
const handled = {
  // structure, metadata, layout and engraving hints we don't need
  'score-partwise', 'part-list', 'score-part', 'part', 'measure', 'work', 'work-title', 'movement-title',
  'identification', 'creator', 'credit', 'credit-type', 'credit-words', 'defaults', 'encoding', 'print',
  'part-name', 'divisions', 'key', 'fifths', 'mode', 'time', 'beats', 'beat-type', 'staves', 'clef', 'sign',
  'line', 'clef-octave-change', 'attributes', 'backup', 'forward', 'duration', 'direction', 'direction-type',
  'sound', 'metronome', 'per-minute', 'beat-unit', 'beat-unit-dot', 'barline', 'repeat', 'ending', 'note',
  'grace', 'chord', 'cue', 'staff', 'voice', 'type', 'dot', 'rest', 'display-step', 'display-octave', 'pitch',
  'step', 'alter', 'octave', 'tie', 'notations', 'fingering', 'accidental', 'stem', 'beam', 'technical',
  'octave-shift', 'slur', 'tuplet', 'tuplet-actual', 'tuplet-number', 'time-modification', 'actual-notes',
  'normal-notes', 'normal-type', 'articulations', 'staccato', 'staccatissimo', 'spiccato', 'accent',
  'strong-accent', 'tenuto', 'detached-legato', 'fermata', 'ornaments', 'trill-mark', 'mordent',
  'inverted-mordent', 'turn', 'inverted-turn', 'delayed-turn', 'arpeggiate', 'pedal', 'segno', 'coda', 'words', 'transpose',
  'diatonic', 'chromatic', 'octave-change',
  // presentation-only data with no musical effect
  'bar-style', 'software', 'encoding-date', 'supports', 'scaling', 'millimeters', 'tenths', 'page-layout',
  'page-height', 'page-width', 'page-margins', 'left-margin', 'right-margin', 'top-margin', 'bottom-margin',
  'system-layout', 'system-margins', 'system-distance', 'top-system-distance', 'staff-layout', 'staff-distance',
  'appearance', 'line-width', 'note-size', 'distance', 'glyph', 'other-appearance', 'music-font', 'word-font',
  'lyric-font', 'lyric-language', 'part-abbreviation', 'score-instrument', 'instrument-name', 'midi-instrument',
  'midi-channel', 'midi-program', 'volume', 'pan', 'midi-device', 'instrument', 'part-group', 'group-symbol',
  'group-barline', 'group-name', 'part-name-display', 'part-abbreviation-display', 'display-text',
  'instrument-sound', 'virtual-instrument', 'virtual-library', 'virtual-name', 'instrument-abbreviation',
  'rights', 'source', 'miscellaneous', 'miscellaneous-field', 'concert-score', 'credit-image', 'staff-details',
  'staff-lines', 'measure-layout', 'measure-distance', 'measure-numbering', 'system-dividers', 'left-divider',
  'right-divider', 'voice-name', 'bottom-system-distance', 'movement-number', 'work-number', 'credit-symbol',
  'staff-size', 'encoder', 'type-name', 'unpitched', 'offset', 'footnote',
  'level', 'editorial', 'notehead-text',
};

void main(List<String> args) {
  final all = args.contains('--all');
  final paths = <String>[
    for (final a in args.where((a) => !a.startsWith('--')))
      if (FileSystemEntity.isDirectorySync(a))
        ...Directory(a).listSync().whereType<File>().map((f) => f.path).where((p) => RegExp(r'\.(mxl|musicxml|xml)$').hasMatch(p))
      else
        a,
  ]..sort();
  final files = <String, Set<String>>{}; // key -> files using it
  final counts = <String, int>{};
  for (final path in paths) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(_text(File(path).readAsBytesSync()));
    } catch (e) {
      print('skip $path: $e');
      continue;
    }
    final name = path.split(RegExp(r'[/\\]')).last;
    for (final e in doc.descendantElements) {
      final key = e.name.local;
      (files[key] ??= {}).add(name);
      counts[key] = (counts[key] ?? 0) + 1;
      for (final a in e.attributes) {
        final k = '$key@${a.name.local}';
        if (_ignoredAttr.contains(a.name.local)) continue;
        final v = '$k=${a.value.length > 20 ? '…' : a.value}';
        (files[v] ??= {}).add(name);
        counts[v] = (counts[v] ?? 0) + 1;
      }
    }
  }
  final keys = files.keys.where((k) => all || !handled.contains(k.split('@').first) || _interesting(k)).toList()
    ..sort((a, b) => files[b]!.length - files[a]!.length);
  print('${paths.length} files');
  for (final k in keys) {
    final fs = files[k]!.toList()..sort();
    print('${fs.length.toString().padLeft(4)} files ${counts[k].toString().padLeft(7)}x  $k'
        '${fs.length <= 6 ? '   (${fs.join(', ')})' : ''}');
  }
}

/// Attributes of handled elements that still change the music.
bool _interesting(String k) => RegExp(r'^(sound@(?!tempo)|note@|repeat@(?!direction)|ending@|key@|time@|clef@|measure@(?!number|width|implicit)|barline@|attributes@|grace@|rest@|tie@|chord@|direction@)').hasMatch(k);

const _ignoredAttr = {
  'default-x', 'default-y', 'relative-x', 'relative-y', 'font-family', 'font-size', 'font-weight', 'font-style',
  'color', 'width', 'id', 'version', 'halign', 'valign', 'justify', 'enclosure', 'bezier-x',
  'bezier-y', 'bezier-x2', 'bezier-y2', 'page', 'new-system', 'new-page', 'xml:space', 'space', 'dynamics',
};

String _text(Uint8List b) {
  if (b.length > 4 && b[0] == 0x50 && b[1] == 0x4B) {
    final a = ZipDecoder().decodeBytes(b);
    final f = a.files.where((f) => f.isFile && !f.name.startsWith('META-INF') && f.name.endsWith('xml')).first;
    return String.fromCharCodes(f.content);
  }
  if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) {
    return String.fromCharCodes(Uint16List.view(b.buffer, b.offsetInBytes + 2, (b.length - 2) ~/ 2));
  }
  return String.fromCharCodes(b);
}
