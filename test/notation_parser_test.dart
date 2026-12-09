import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/notation/score_layout.dart';
import 'package:piano_learn/score/musicxml_parser.dart';
import 'package:piano_learn/score/score.dart';

Score load(String path) => parseScoreBytes(File(path).readAsBytesSync(), fileName: path.split('/').last);

/// A one-part, one-staff score from measure bodies (divisions 1, 4/4).
Score scoreOf(List<String> measures, {String partList = '<score-part id="P1"/>', String? parts}) {
  final body = [
    for (var i = 0; i < measures.length; i++)
      '<measure number="${i + 1}">'
          '${i == 0 ? '<attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time></attributes>' : ''}'
          '${measures[i]}</measure>',
  ].join();
  return parseMusicXml('<score-partwise><part-list>$partList</part-list>${parts ?? '<part id="P1">$body</part>'}</score-partwise>');
}

String whole(String step, [int octave = 4]) =>
    '<note><pitch><step>$step</step><octave>$octave</octave></pitch><duration>4</duration><type>whole</type></note>';

void main() {
  group('notation fixture', () {
    final s = load('test/fixtures/notation.musicxml');
    final upper = s.notes.where((n) => n.staff == 0 && n.measure == 0).toList();

    test('8va: sounding pitch is scored, written an octave lower is drawn', () {
      expect(upper.map((n) => n.pitch.toString()), ['C6', 'E6', 'F6', 'G6', 'A6', 'C6']);
      expect(upper.map((n) => n.written.toString()), ['C5', 'E5', 'F5', 'G5', 'A5', 'C6']);
      expect(upper.map((n) => n.octaveShift), [1, 1, 1, 1, 1, 0]);
      expect(upper.first.midi, 84); // the key to press is still C6
    });

    test('grace note is drawn, never played', () {
      final g = s.graceNotes.single;
      expect(g.pitch.toString(), 'D6');
      expect(g.written.toString(), 'D5'); // under the 8va line too
      expect(g.slash, isTrue);
      expect(g.onset, ticksPerQuarter); // before the E
      expect(s.notes.where((n) => n.pitch.toString() == 'D6'), isEmpty);
    });

    test('slur, articulations, fermata, arpeggio', () {
      final slur = s.slurs.single;
      final byId = {for (final n in s.notes) n.id: n};
      expect(byId[slur.from]!.pitch.toString(), 'E6');
      expect(byId[slur.to]!.pitch.toString(), 'A6');
      expect(slur.above, isTrue);
      expect(upper[1].marks, {NoteMark.staccato});
      expect(upper.last.marks, {NoteMark.fermata, NoteMark.accent, NoteMark.tenuto});
      expect(s.notes.firstWhere((n) => n.pitch.toString() == 'C4').marks, {NoteMark.arpeggio});
    });

    test('marked and unmarked triplets', () {
      expect(s.tuplets, hasLength(2));
      final marked = s.tuplets.first, guessed = s.tuplets.last;
      expect((marked.start, marked.end, marked.number, marked.bracket), (2 * ticksPerQuarter, 2 * ticksPerQuarter + 640, 3, true));
      final m2 = s.measures[1].start;
      expect((guessed.start, guessed.end, guessed.number, guessed.bracket), (m2, m2 + 640, 3, null));
    });

    test('pedal with a change, mid-measure clef, hidden rest, common time', () {
      expect(s.pedals.map((p) => (p.start, p.end)), [(0, 2 * ticksPerQuarter), (2 * ticksPerQuarter, 4 * ticksPerQuarter)]);
      expect(s.clefAt(1, 2 * ticksPerQuarter), Clef.treble);
      expect(s.clefAt(1, 2 * ticksPerQuarter - 1), Clef.bass);
      expect(s.rests.where((r) => r.measure == 1 && r.staff == 0), isEmpty); // print-object="no"
      expect(s.measures.first.timeSymbol, 'common');
      final layout = ScoreLayout(s, 80);
      expect(layout.pads[2 * ticksPerQuarter]!.clef, greaterThan(0)); // room for the small clef
      expect(layout.pads[ticksPerQuarter]!.grace, greaterThan(0));
    });

    test('ties in two voices on the same key link within each voice', () {
      final m3 = s.notes.where((n) => n.measure == 2).toList();
      expect(m3, hasLength(2));
      for (final n in m3) {
        expect(n.tiedFrom, isNotNull);
        expect(n.tiedFrom!.voice, n.voice);
      }
    });
  });

  group('jumps', () {
    ({bool forward, bool backward, int times, List<int>? endings}) b({bool f = false, bool bk = false, List<int>? e}) =>
        (forward: f, backward: bk, times: 2, endings: e);
    final plain = [for (var i = 0; i < 6; i++) b()];

    test('D.C. plays from the top to the end', () {
      expect(playbackOrder(plain, [for (var i = 0; i < 6; i++) BarJumps(jump: i == 3 ? Jump.daCapo : null)]),
          [0, 1, 2, 3, 0, 1, 2, 3, 4, 5]);
    });

    test('D.C. al Fine stops at Fine (ignored the first time)', () {
      expect(
          playbackOrder(plain.sublist(0, 4), [
            const BarJumps(),
            const BarJumps(fine: true),
            const BarJumps(),
            const BarJumps(jump: Jump.daCapo),
          ]),
          [0, 1, 2, 3, 0, 1]);
    });

    test('D.S. al Coda: back to the segno, then To Coda jumps to the coda', () {
      // 0 [segno]1 2[To Coda] 3[D.S.] [coda]4 5
      expect(
          playbackOrder(plain, [
            const BarJumps(),
            const BarJumps(segno: true),
            const BarJumps(toCoda: true),
            const BarJumps(jump: Jump.dalSegno),
            const BarJumps(coda: true),
            const BarJumps(),
          ]),
          [0, 1, 2, 3, 1, 2, 4, 5]);
    });

    test('repeats are not taken again after the jump; the last volta is played', () {
      // |: 0 [1]1 :| [2]2 3[D.C.] 4
      final bars = [b(f: true), b(e: [1], bk: true), b(e: [2]), b(), b()];
      expect(playbackOrder(bars, [for (var i = 0; i < 5; i++) BarJumps(jump: i == 3 ? Jump.daCapo : null)]),
          [0, 1, 0, 2, 3, 0, 2, 3, 4]);
    });

    test('from sound attributes', () {
      final s = scoreOf([
        whole('C'),
        '${whole('D')}<direction><direction-type><words>Fine</words></direction-type><sound fine="yes"/></direction>',
        '${whole('E')}<direction><direction-type><words>D.C. al Fine</words></direction-type><sound dacapo="yes"/></direction>',
      ]);
      expect(s.measures.map((m) => m.number), ['1', '2', '3', '1', '2']);
      expect(s.markers.map((m) => (m.measure, m.text, m.atEnd)), [(1, 'Fine', true), (2, 'D.C. al Fine', true), (4, 'Fine', true)]);
    });

    test('from words and signs alone (D.S. al Coda)', () {
      String dir(String inner) => '<direction><direction-type>$inner</direction-type></direction>';
      final s = scoreOf([
        whole('C'),
        '${dir('<segno/>')}${whole('D')}',
        '${whole('E')}${dir('<coda/>')}',
        '${whole('F')}${dir('<words>D.S. al Coda</words>')}',
        '${dir('<coda/>')}${whole('G')}',
      ]);
      expect(s.measures.map((m) => m.number), ['1', '2', '3', '4', '2', '3', '5']);
    });

    test('"al Fine" with no Fine ends at the double barline', () {
      const doubleBar = '<barline location="right"><bar-style>light-light</bar-style></barline>';
      final s = scoreOf([
        whole('C'),
        '${whole('D')}$doubleBar',
        whole('E'),
        '${whole('F')}<direction><direction-type><words>D.C. al Fine</words></direction-type></direction>',
      ]);
      expect(s.measures.map((m) => m.number), ['1', '2', '3', '4', '1', '2']);
    });

    test('"3x" by a repeat sign plays it three times', () {
      final s = scoreOf([
        '<barline location="left"><repeat direction="forward"/></barline>${whole('C')}',
        '${whole('D')}<direction><direction-type><words>3x</words></direction-type></direction>'
            '<barline location="right"><repeat direction="backward"/></barline>',
      ]);
      expect(s.measures.map((m) => m.number), ['1', '2', '1', '2', '1', '2']);
    });

    test('bundled songs with D.C. al Fine', () {
      final swing = load('assets/catalogue/public/swing_low.mxl');
      expect(swing.measures.map((m) => m.number), [for (var i = 1; i <= 16; i++) '$i', for (var i = 1; i <= 8; i++) '$i']);
      final tell = load('assets/catalogue/public/william_tell.mxl');
      expect(tell.measures.map((m) => m.number), [for (var i = 1; i <= 18; i++) '$i', for (var i = 1; i <= 9; i++) '$i']);
    });
  });

  test('cross-staff slur whose stop comes first in the file still pairs', () {
    // Upper staff (stop on beat 3) is written before the lower staff (start on beat 1).
    final s = scoreOf(['<attributes><staves>2</staves></attributes>'
        '<note><rest/><duration>2</duration><type>half</type><staff>1</staff></note>'
        '<note><pitch><step>E</step><octave>5</octave></pitch><duration>2</duration><type>half</type><staff>1</staff>'
        '<notations><slur type="stop" number="1"/></notations></note>'
        '<backup><duration>4</duration></backup>'
        '<note><pitch><step>C</step><octave>3</octave></pitch><duration>2</duration><type>half</type><staff>2</staff>'
        '<notations><slur type="start" number="1"/></notations></note>'
        '<note><rest/><duration>2</duration><type>half</type><staff>2</staff></note>']);
    final byId = {for (final n in s.notes) n.id: n};
    final slur = s.slurs.single;
    expect((byId[slur.from]!.pitch.toString(), byId[slur.to]!.pitch.toString()), ('C3', 'E5'));
  });

  test('same-number slurs on both staves at once stay on their staves', () {
    String n(String step, int oct, int staff, String slur) =>
        '<note><pitch><step>$step</step><octave>$oct</octave></pitch><duration>2</duration><type>half</type>'
        '<staff>$staff</staff><notations><slur type="$slur" number="1"/></notations></note>';
    final s = scoreOf(['<attributes><staves>2</staves></attributes>'
        '${n('D', 4, 1, 'start')}${n('C', 4, 1, 'stop')}<backup><duration>4</duration></backup>'
        '${n('F', 3, 2, 'start')}${n('E', 3, 2, 'stop')}']);
    final byId = {for (final n in s.notes) n.id: n};
    expect(s.slurs.map((sl) => (byId[sl.from]!.pitch.toString(), byId[sl.to]!.pitch.toString())), [('D4', 'C4'), ('F3', 'E3')]);
  });

  test('transposing part: written pitch is drawn, sounding pitch is played', () {
    final s = scoreOf(['<attributes><transpose><diatonic>0</diatonic><chromatic>0</chromatic><octave-change>-1</octave-change></transpose></attributes>'
        '${whole('E', 3)}']);
    expect(s.notes.single.pitch.toString(), 'E2');
    expect(s.notes.single.written.toString(), 'E3');
    final bflat = scoreOf(['<attributes><transpose><diatonic>-1</diatonic><chromatic>-2</chromatic></transpose></attributes>'
        '${whole('D')}']);
    expect(bflat.notes.single.pitch.toString(), 'C4'); // B♭ instrument: written D sounds C
  });

  test('ensemble score: the two single-staff piano parts make the grand staff', () {
    String part(String id, String step, int octave) => '<part id="$id"><measure number="1"><attributes><divisions>1</divisions>'
        '<time><beats>4</beats><beat-type>4</beat-type></time></attributes>${whole(step, octave)}</measure></part>';
    final s = parseMusicXml('<score-partwise><part-list>'
        '<score-part id="V"><part-name>Violin</part-name></score-part>'
        '<score-part id="R"><part-name>Piano</part-name></score-part>'
        '<score-part id="L"><part-name>Piano</part-name></score-part>'
        '</part-list>${part('V', 'A', 5)}${part('R', 'E', 5)}${part('L', 'C', 3)}</score-partwise>');
    expect(s.staffCount, 2);
    expect(s.notes.map((n) => (n.pitch.toString(), n.staff)), [('C3', 1), ('E5', 0)]);
  });

  test('hymn: treble tune part + bass/bass part become right hand and a folded left hand', () {
    const attrs = '<divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time>';
    String n(String step, int oct, int staff, int voice) => '<note><pitch><step>$step</step><octave>$oct</octave></pitch>'
        '<duration>4</duration><voice>$voice</voice><type>whole</type><stem>down</stem><staff>$staff</staff></note>';
    final s = parseMusicXml('<score-partwise><part-list>'
        '<score-part id="P1"><part-name>Piano</part-name></score-part>'
        '<score-part id="P2"><part-name>Piano</part-name></score-part></part-list>'
        '<part id="P1"><measure number="1"><attributes>$attrs<clef><sign>G</sign><line>2</line></clef></attributes>'
        '${whole('A')}</measure></part>'
        '<part id="P2"><measure number="1"><attributes>$attrs<staves>2</staves>'
        '<clef number="1"><sign>F</sign><line>4</line></clef><clef number="2"><sign>F</sign><line>4</line></clef></attributes>'
        '${n('C', 4, 1, 1)}<backup><duration>4</duration></backup>${n('F', 3, 2, 5)}</measure>'
        '<measure number="2"><attributes><clef number="1"><sign>G</sign><line>2</line></clef></attributes>'
        '${n('E', 4, 1, 1)}<backup><duration>4</duration></backup>${n('G', 3, 2, 5)}</measure></part>'
        '</score-partwise>');
    expect(s.staffCount, 2);
    final first = s.notes.where((n) => n.measure == 0);
    expect(first.map((n) => (n.pitch.toString(), n.staff, n.staff == 1 ? n.stem : null)).toSet(),
        {('A4', 0, null), ('C4', 1, StemDir.up), ('F3', 1, StemDir.down)}); // tenor up, bass down
    expect(s.clefAt(0, 0), Clef.treble);
    expect(s.clefAt(1, s.notes.last.onset), Clef.bass); // the tenor's treble clef isn't the folded staff's
  });
}
