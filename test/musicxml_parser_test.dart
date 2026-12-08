import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';

Score load(String path) => parseScoreBytes(File(path).readAsBytesSync(), fileName: path.split('/').last);

void main() {
  group('feature fixture', () {
    final s = load('test/fixtures/features.musicxml');

    test('metadata', () {
      expect(s.title, 'Feature Test');
      expect(s.composer, 'Test');
      expect(s.staffCount, 2);
      expect(s.keyName, 'B♭ major');
      expect(s.tempos.single.bpm, 90);
    });

    test('repeat with 1st/2nd endings unrolls to 1 2 3 4 | 1 2 3 5', () {
      expect(s.measures.map((m) => m.number), ['1', '2', '3', '4', '1', '2', '3', '5']);
      expect(s.measures.map((m) => m.start), [for (var i = 0; i < 8; i++) i * 3 * ticksPerQuarter]);
      expect(s.measures.first.showTime, isTrue);
      expect(s.measures[1].showTime, isFalse);
    });

    test('tie across the barline links the continuation', () {
      final d5 = s.notes.where((n) => n.pitch.toString() == 'D5' && n.measure == 1).first;
      expect(d5.tieStop, isTrue);
      expect(d5.tiedFrom, isNotNull);
      expect(d5.playable, isFalse);
      expect(d5.tiedFrom!.measure, 0);
    });

    test('accidentals computed against the key signature', () {
      final m2 = s.notes.where((n) => n.measure == 1 && n.staff == 0).toList();
      final eb = m2.firstWhere((n) => n.pitch.toString() == 'Eb5');
      final en = m2.firstWhere((n) => n.pitch.toString() == 'E5');
      expect(eb.accidental, isNull); // E♭ is in the key
      expect(en.accidental, Accidental.natural);
      final bb = s.notes.firstWhere((n) => n.pitch.toString() == 'Bb4');
      expect(bb.accidental, isNull);
    });

    test('two voices get opposite stems', () {
      final m3 = s.notes.where((n) => n.measure == 2 && n.staff == 0);
      expect(m3.where((n) => n.voice == 1).every((n) => n.stem == StemDir.up), isTrue);
      expect(m3.where((n) => n.voice == 2).every((n) => n.stem == StemDir.down), isTrue);
    });

    test('16ths are beamed, clef change applies in the 2nd ending', () {
      final m4 = s.notes.where((n) => n.measure == 3 && n.staff == 0 && n.value == NoteValue.sixteenth).toList();
      expect(m4.map((n) => n.beams.first), [BeamType.begin, BeamType.continued, BeamType.continued, BeamType.end]);
      expect(s.clefAt(1, s.measures[7].start), Clef.treble);
      expect(s.clefAt(1, s.measures[6].start), Clef.bass);
    });
  });

  test('Für Elise: pickup, repeat back to bar 1, D♯ and natural', () {
    final s = load('assets/catalogue/public/fur_elise.musicxml');
    expect(s.measures.first.length, ticksPerQuarter ~/ 2); // two 16ths
    expect(s.measures.map((m) => m.number).toList(),
        ['0', '1', '2', '3', '4', '5', '6', '7', '8', '1', '2', '3', '4', '5', '6', '7', '9']);
    expect(s.keyName, 'A minor');
    final bar1 = s.notes.where((n) => n.measure == 1).toList();
    expect(bar1.map((n) => n.accidental), [null, Accidental.sharp, null, null, Accidental.natural, null]);
    expect(s.measures[1].beatTicks, ticksPerQuarter ~/ 2); // 3/8 clicks on eighths
  });

  test('all samples parse with sensible difficulty', () {
    for (final f in ['twinkle', 'ode_to_joy', 'fur_elise']) {
      final s = load('assets/catalogue/public/$f.musicxml');
      expect(s.notes, isNotEmpty);
      expect(s.difficulty, inInclusiveRange(1, 5));
    }
    expect(load('assets/catalogue/public/twinkle.musicxml').difficulty,
        lessThan(load('assets/catalogue/public/fur_elise.musicxml').difficulty));
  });
  test('a 3-bar first ending skips all its bars on the second pass', () {
    String bar(int n, [String barlines = '']) =>
        '<measure number="$n">$barlines<note><pitch><step>C</step><octave>4</octave></pitch>'
        '<duration>4</duration><type>whole</type></note></measure>';
    const fwd = '<barline location="left"><repeat direction="forward"/></barline>';
    const e1 = '<barline location="left"><ending number="1" type="start"/></barline>';
    const e1end = '<barline location="right"><ending number="1" type="stop"/><repeat direction="backward"/></barline>';
    const e2 = '<barline location="left"><ending number="2" type="start"/></barline>'
        '<barline location="right"><ending number="2" type="stop"/></barline>';
    final s = parseMusicXml('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
        '<measure number="1"><attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time></attributes>'
        '$fwd<note><pitch><step>C</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note></measure>'
        '${bar(2, e1)}${bar(3)}${bar(4, e1end)}${bar(5, e2)}</part></score-partwise>');
    expect(s.measures.map((m) => m.number), ['1', '2', '3', '4', '1', '5']);
  });

  group('playbackOrder', () {
    ({bool forward, bool backward, int times, List<int>? endings}) b(
            {bool f = false, bool bk = false, List<int>? e}) =>
        (forward: f, backward: bk, times: 2, endings: e);

    test('1st/2nd endings then a later repeat', () {
      // |: 0 [1]1 :| [2]2  3 |: 4 :|
      expect(playbackOrder([b(f: true), b(e: [1], bk: true), b(e: [2]), b(), b(f: true, bk: true)]),
          [0, 1, 0, 2, 3, 4, 4]);
    });

    test('a 1st-time-only bar inside a repeat keeps the pass count', () {
      // |: 0 [1]1 2 [1]3 :| [2]4
      expect(playbackOrder([b(f: true), b(e: [1]), b(), b(e: [1], bk: true), b(e: [2])]),
          [0, 1, 2, 3, 0, 2, 4]);
    });

    test('backward repeat with no forward after a volta repeats from the volta exit', () {
      // |: 0 [1]1 :| [2]2  3 :|
      expect(playbackOrder([b(f: true), b(e: [1], bk: true), b(e: [2]), b(bk: true)]),
          [0, 1, 0, 2, 3, 3]);
    });
  });
}
