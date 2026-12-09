import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/score/fingering.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';

/// Quarter notes like 'C4', 'F#4', chords as 'C4+E4+G4', optional file
/// fingering as 'C4/3'. [lh] goes on a second staff.
Score song(List<String> rh, {List<String>? lh}) {
  String notes(List<String> xs, int staff) {
    final b = StringBuffer();
    for (final x in xs) {
      final keys = x.split('+');
      for (var i = 0; i < keys.length; i++) {
        final [name, ...fing] = keys[i].split('/');
        final m = RegExp(r'^([A-G])(#|b)?(\d)$').firstMatch(name)!;
        final alter = switch (m[2]) { '#' => '<alter>1</alter>', 'b' => '<alter>-1</alter>', _ => '' };
        b.write('<note>${i > 0 ? '<chord/>' : ''}<pitch><step>${m[1]}</step>$alter<octave>${m[3]}</octave></pitch>'
            '<duration>1</duration><type>quarter</type><staff>$staff</staff>'
            '${fing.isEmpty ? '' : '<notations><technical><fingering>${fing.first}</fingering></technical></notations>'}</note>');
      }
    }
    return b.toString();
  }

  final staves = lh == null ? '' : '<staves>2</staves>';
  final back = lh == null ? '' : '<backup><duration>${rh.length}</duration></backup>${notes(lh, 2)}';
  return parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
      '<measure number="1"><attributes><divisions>1</divisions>$staves'
      '<time><beats>${rh.length}</beats><beat-type>4</beat-type></time></attributes>'
      '${notes(rh, 1)}$back</measure></part></score-partwise>');
}

List<int> fingers(Score s, {int staff = 0}) {
  final f = suggestFingering(s);
  final ns = s.notes.where((n) => n.staff == staff).toList()..sort((a, b) => a.onset != b.onset ? a.onset - b.onset : a.midi - b.midi);
  return [for (final n in ns) f[n.id] ?? 0];
}

const scale = ['C4', 'D4', 'E4', 'F4', 'G4', 'A4', 'B4', 'C5'];

void main() {
  test('right hand C major scale up and down', () {
    expect(fingers(song(scale)), [1, 2, 3, 1, 2, 3, 4, 5]);
    expect(fingers(song(scale.reversed.toList())), [5, 4, 3, 2, 1, 3, 2, 1]);
  });

  test('left hand C major scale up and down', () {
    final low = [for (final n in scale) n.replaceAll('4', '3').replaceAll('5', '4')];
    final s = song(List.filled(8, 'C5'), lh: low);
    expect(fingers(s, staff: 1), [5, 4, 3, 2, 1, 3, 2, 1]);
    final down = song(List.filled(8, 'C5'), lh: low.reversed.toList());
    expect(fingers(down, staff: 1), [1, 2, 3, 1, 2, 3, 4, 5]);
  });

  test('scales with black keys cross where teachers do', () {
    expect(fingers(song(['G4', 'A4', 'B4', 'C5', 'D5', 'E5', 'F#5', 'G5'])), [1, 2, 3, 1, 2, 3, 4, 5]);
    expect(fingers(song(['F4', 'G4', 'A4', 'Bb4', 'C5', 'D5', 'E5', 'F5'])), [1, 2, 3, 4, 1, 2, 3, 4]); // 4 on B♭
    expect(fingers(song(['D4', 'E4', 'F#4', 'G4', 'A4', 'B4', 'C#5', 'D5'])), [1, 2, 3, 1, 2, 3, 4, 5]);
  });

  test('five-note position stays put', () {
    expect(fingers(song(['C4', 'D4', 'E4', 'F4', 'G4', 'F4', 'E4', 'D4'])), [1, 2, 3, 4, 5, 4, 3, 2]);
    expect(fingers(song(['E4', 'E4', 'F4', 'G4', 'G4', 'F4', 'E4', 'D4', 'C4', 'C4', 'D4', 'E4', 'E4', 'D4', 'D4'])),
        [3, 3, 4, 5, 5, 4, 3, 2, 1, 1, 2, 3, 3, 2, 2]);
  });

  test('arpeggio within the hand does not cross', () {
    expect(fingers(song(['C4', 'E4', 'G4', 'C5', 'G4', 'E4', 'C4'])), [1, 2, 3, 5, 3, 2, 1]);
  });

  test('triads: 1-3-5 in the right hand, 5-3-1 in the left', () {
    final s = song(['C4+E4+G4'], lh: ['C3+E3+G3']);
    expect(fingers(s), [1, 3, 5]);
    expect(fingers(s, staff: 1), [5, 3, 1]); // listed low to high
  });

  test('fingering in the file wins and steers the rest', () {
    // Starting on 2 forces a different but consistent run.
    final f = fingers(song(['C4/2', 'D4', 'E4']));
    expect(f, [2, 3, 4]);
  });

  test('tie continuations get no finger', () {
    final s = parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
        '<measure number="1"><attributes><divisions>1</divisions><time><beats>2</beats><beat-type>4</beat-type></time></attributes>'
        '<note><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration><tie type="start"/><type>quarter</type></note>'
        '<note><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration><tie type="stop"/><type>quarter</type></note>'
        '</measure></part></score-partwise>');
    final f = suggestFingering(s);
    expect(f.length, 1);
    expect(f.containsKey(s.notes.firstWhere((n) => n.tiedFrom == null).id), isTrue);
  });

  test('a held key keeps its finger while another voice moves', () {
    String n(String step, int dur, int voice) =>
        '<note><pitch><step>$step</step><octave>4</octave></pitch><duration>$dur</duration><voice>$voice</voice><type>quarter</type></note>';
    final s = parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
        '<measure number="1"><attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time></attributes>'
        '${n('C', 4, 1)}<backup><duration>4</duration></backup>${n('D', 1, 2)}${n('E', 1, 2)}${n('F', 1, 2)}${n('G', 1, 2)}'
        '</measure></part></score-partwise>');
    final f = suggestFingering(s);
    final held = f[s.notes.firstWhere((x) => x.voice == 1).id];
    final moving = [for (final x in s.notes.where((x) => x.voice == 2)) f[x.id]];
    expect(fingers(song(['D4', 'E4', 'F4', 'G4'])), contains(held)); // what it would pick with nothing held
    expect(moving, isNot(contains(held)));
  });

  test('a bass held far below does not pin the moving voice', () {
    String n(String step, int octave, int dur, int voice) =>
        '<note><pitch><step>$step</step><octave>$octave</octave></pitch><duration>$dur</duration><voice>$voice</voice><type>quarter</type></note>';
    final s = parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
        '<measure number="1"><attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time></attributes>'
        '${n('C', 2, 4, 1)}<backup><duration>4</duration></backup>${n('G', 2, 1, 2)}${n('C', 3, 1, 2)}${n('E', 3, 1, 2)}${n('G', 3, 1, 2)}'
        '</measure></part></score-partwise>');
    final f = suggestFingering(s);
    final moving = [for (final x in s.notes.where((x) => x.voice == 2)) f[x.id]];
    for (var i = 1; i < moving.length; i++) {
      expect(moving[i], isNot(moving[i - 1]), reason: '$moving');
    }
  });

  test('clashing file marks: marked keys kept, the rest left blank', () {
    expect(fingers(song(['C4/2+E4+G4/3'])), [2, 0, 3]);
  });

  test('fingers every bundled song', () {
    final files = Directory('assets/catalogue').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.musicxml') || f.path.endsWith('.mxl'));
    expect(files, isNotEmpty);
    for (final file in files) {
      final s = parseScoreBytes(file.readAsBytesSync(), fileName: file.path);
      final f = suggestFingering(s);
      // Chords of more than five keys on one staff are for both hands: left blank.
      final keysAt = <(int, int), Set<int>>{};
      for (final n in s.notes) {
        (keysAt[(n.staff, n.onset)] ??= {}).add(n.midi);
      }
      final struck = s.notes.where((n) => n.tiedFrom == null && keysAt[(n.staff, n.onset)]!.length <= 5);
      expect(struck.where((n) => !f.containsKey(n.id)).length, lessThan(struck.length ~/ 50 + 1), reason: file.path);
      expect(f.values.every((x) => x >= 1 && x <= 5), isTrue);
    }
  });
}
