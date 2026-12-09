import '../score/musicxml_parser.dart';
import '../score/score.dart';
import 'keys.dart';

/// One thing played (or a rest, with no pitches) on one staff, lasting [ticks].
class Ev {
  const Ev(this.pitches, this.ticks, [this.fingers = const []]);
  Ev.note(Pitch p, this.ticks, [int? finger])
      : pitches = [p],
        fingers = [finger];
  const Ev.rest(this.ticks)
      : pitches = const [],
        fingers = const [];

  final List<Pitch> pitches;
  final int ticks;
  final List<int?> fingers; // per pitch, null = let the app suggest one

  bool get isRest => pitches.isEmpty;
}

const int sixteenth = ticksPerQuarter ~/ 4;
const int eighth = ticksPerQuarter ~/ 2;
const int quarter = ticksPerQuarter;
const int half = ticksPerQuarter * 2;
const int whole = ticksPerQuarter * 4;

/// Builds a grand-staff [Score] from two streams of events (upper = right
/// hand, lower = left hand). Barlines are inserted automatically: notes that
/// cross one are split and tied, and the last bar is filled out with rests.
///
/// It writes MusicXML and runs it through the normal parser, so generated
/// exercises get exactly the same accidentals, beams and stems as songs.
class ScoreBuilder {
  ScoreBuilder({required this.title, required this.key, this.beats = 4, this.beatType = 4, this.bpm = 80, this.subtitle});

  final String title;
  final String? subtitle;
  final MusicKey key;
  final int beats, beatType;
  final double bpm;
  final upper = <Ev>[];
  final lower = <Ev>[];

  int get barTicks => beats * ticksPerQuarter * 4 ~/ beatType;

  Score build() => parseMusicXml(toMusicXml());

  String toMusicXml() {
    int total(List<Ev> evs) => evs.fold(0, (a, e) => a + e.ticks);
    final length = [total(upper), total(lower), 1].reduce((a, b) => a > b ? a : b);
    final bars = (length + barTicks - 1) ~/ barTicks;
    final up = _bars(upper, bars), down = _bars(lower, bars);

    final b = StringBuffer('<?xml version="1.0" encoding="UTF-8"?><score-partwise version="4.0">')
      ..write('<work><work-title>${_esc(title)}</work-title></work>');
    if (subtitle != null) b.write('<identification><creator type="composer">${_esc(subtitle!)}</creator></identification>');
    b.write('<part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list><part id="P1">');
    for (var i = 0; i < bars; i++) {
      b.write('<measure number="${i + 1}">');
      if (i == 0) {
        b.write('<attributes><divisions>$ticksPerQuarter</divisions>'
            '<key><fifths>${key.fifths}</fifths><mode>${key.minor ? 'minor' : 'major'}</mode></key>'
            '<time><beats>$beats</beats><beat-type>$beatType</beat-type></time><staves>2</staves>'
            '<clef number="1"><sign>G</sign><line>2</line></clef><clef number="2"><sign>F</sign><line>4</line></clef>'
            '</attributes><direction placement="above"><direction-type><metronome><beat-unit>quarter</beat-unit>'
            '<per-minute>${bpm.round()}</per-minute></metronome></direction-type><sound tempo="$bpm"/></direction>');
      }
      _writeBar(b, up[i], 1);
      b.write('<backup><duration>$barTicks</duration></backup>');
      _writeBar(b, down[i], 2);
      if (i == bars - 1) b.write('<barline location="right"><bar-style>light-heavy</bar-style></barline>');
      b.write('</measure>');
    }
    b.write('</part></score-partwise>');
    return b.toString();
  }

  /// Splits a stream into bars of written pieces: (event, ticks, tieStart, tieStop).
  List<List<(Ev, int, bool, bool)>> _bars(List<Ev> evs, int bars) {
    final out = List.generate(bars, (_) => <(Ev, int, bool, bool)>[]);
    var pos = 0;
    for (final e in evs) {
      var left = e.ticks;
      var first = true;
      while (left > 0) {
        final bar = pos ~/ barTicks;
        final room = barTicks - pos % barTicks;
        final chunk = left < room ? left : room;
        final pieces = _split(chunk);
        for (var j = 0; j < pieces.length; j++) {
          final last = left - chunk == 0 && j == pieces.length - 1;
          out[bar].add((e, pieces[j], !e.isRest && !last, !e.isRest && !first));
          first = false;
        }
        pos += chunk;
        left -= chunk;
      }
    }
    // Fill out the last bar (and any empty bars) with rests.
    final end = bars * barTicks;
    if (pos < end) {
      for (final (i, bar) in out.indexed) {
        final used = bar.fold(0, (a, p) => a + p.$2);
        if (used == 0) {
          bar.add((const Ev.rest(-1), barTicks, false, false)); // whole-bar rest
        } else if (used < barTicks && i == pos ~/ barTicks) {
          for (final t in _split(barTicks - used)) {
            bar.add((Ev.rest(t), t, false, false));
          }
        }
      }
    }
    return out;
  }

  /// Breaks a length into written note values, longest first.
  static List<int> _split(int ticks) {
    const sizes = [whole * 3 ~/ 2, whole, half * 3 ~/ 2, half, quarter * 3 ~/ 2, quarter, eighth * 3 ~/ 2, eighth, sixteenth];
    final out = <int>[];
    var left = ticks;
    while (left > 0) {
      final s = sizes.firstWhere((s) => s <= left, orElse: () => left);
      out.add(s);
      left -= s;
    }
    return out;
  }

  void _writeBar(StringBuffer b, List<(Ev, int, bool, bool)> pieces, int staff) {
    for (final (e, ticks, tieStart, tieStop) in pieces) {
      if (e.isRest) {
        final whole = e.ticks == -1;
        final (value, dots) = NoteValue.fromTicks(ticks);
        b.write('<note><rest${whole ? ' measure="yes"' : ''}/><duration>$ticks</duration><voice>$staff</voice>');
        if (!whole) b.write('<type>${_type(value)}</type>${'<dot/>' * dots}');
        b.write('<staff>$staff</staff></note>');
        continue;
      }
      final (value, dots) = NoteValue.fromTicks(ticks);
      for (final (i, p) in e.pitches.indexed) {
        final finger = i < e.fingers.length && !tieStop ? e.fingers[i] : null;
        b
          ..write('<note>${i > 0 ? '<chord/>' : ''}<pitch><step>${'CDEFGAB'[p.step]}</step>')
          ..write(p.alter != 0 ? '<alter>${p.alter}</alter>' : '')
          ..write('<octave>${p.octave}</octave></pitch><duration>$ticks</duration>')
          ..write(tieStop ? '<tie type="stop"/>' : '')
          ..write(tieStart ? '<tie type="start"/>' : '')
          ..write('<voice>$staff</voice><type>${_type(value)}</type>${'<dot/>' * dots}<staff>$staff</staff>');
        if (finger != null || tieStart || tieStop) {
          b.write('<notations>');
          if (tieStop) b.write('<tied type="stop"/>');
          if (tieStart) b.write('<tied type="start"/>');
          if (finger != null) b.write('<technical><fingering>$finger</fingering></technical>');
          b.write('</notations>');
        }
        b.write('</note>');
      }
    }
  }

  static String _type(NoteValue v) => switch (v) {
        NoteValue.breve => 'breve',
        NoteValue.whole => 'whole',
        NoteValue.half => 'half',
        NoteValue.quarter => 'quarter',
        NoteValue.eighth => 'eighth',
        NoteValue.sixteenth => '16th',
        NoteValue.thirtySecond => '32nd',
        NoteValue.sixtyFourth => '64th',
      };

  static String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
}
