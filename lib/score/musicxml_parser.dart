import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'chord_symbol.dart';
import 'score.dart';

class ScoreFormatException implements Exception {
  ScoreFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Parses MusicXML (.musicxml/.xml) or compressed MusicXML (.mxl) bytes.
Score parseScoreBytes(Uint8List bytes, {String? fileName}) {
  final isZip = bytes.length > 4 && bytes[0] == 0x50 && bytes[1] == 0x4B;
  return parseMusicXml(isZip ? _unzipMxl(bytes) : _decodeText(bytes), fileName: fileName);
}

String _decodeText(Uint8List b) {
  if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) {
    return String.fromCharCodes(Uint16List.view(b.buffer, b.offsetInBytes + 2, (b.length - 2) ~/ 2));
  }
  if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
    final codes = [for (var i = 2; i + 1 < b.length; i += 2) (b[i] << 8) | b[i + 1]];
    return String.fromCharCodes(codes);
  }
  return utf8.decode(b, allowMalformed: true);
}

String _unzipMxl(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  String? root;
  final container = archive.findFile('META-INF/container.xml');
  if (container != null) {
    final doc = XmlDocument.parse(_decodeText(container.content));
    root = doc.findAllElements('rootfile').firstOrNull?.getAttribute('full-path');
  }
  final file = root != null
      ? archive.findFile(root)
      : archive.files.where((f) => f.isFile && !f.name.startsWith('META-INF') && f.name.endsWith('xml')).firstOrNull;
  if (file == null) throw ScoreFormatException('No MusicXML file inside the .mxl archive');
  return _decodeText(file.content);
}

Score parseMusicXml(String xml, {String? fileName}) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(xml);
  } on XmlException catch (e) {
    throw ScoreFormatException('Not valid XML: ${e.message}');
  }
  final root = doc.rootElement;
  if (root.name.local == 'score-timewise') {
    throw ScoreFormatException('Timewise MusicXML is not supported; export as partwise');
  }
  if (root.name.local != 'score-partwise') throw ScoreFormatException('Not a MusicXML score');

  final parts = root.findElements('part').toList();
  if (parts.isEmpty) throw ScoreFormatException('Score has no parts');
  final partNames = {
    for (final sp in root.findAllElements('score-part'))
      sp.getAttribute('id'): sp.getElement('part-name')?.innerText.toLowerCase() ?? '',
  };

  int staves(XmlElement p) =>
      p.findAllElements('staves').map((e) => int.tryParse(e.innerText.trim()) ?? 1).fold(1, (a, b) => a > b ? a : b);

  // Pick the piano part: a 2-staff part (prefer one named piano), else merge
  // two single-staff parts (right hand / left hand: the only two, or in an
  // ensemble score the two named piano), else the first part.
  bool isPiano(XmlElement p) =>
      RegExp(r'piano|klavier|pno', caseSensitive: false).hasMatch(partNames[p.getAttribute('id')] ?? '');
  final twoStaff = parts.where((p) => staves(p) >= 2).toList();
  final pianoPair = parts.where(isPiano).toList();
  final piano = twoStaff.where(isPiano).firstOrNull ?? twoStaff.firstOrNull;
  // Hymn layout: soprano and alto on a treble staff of their own, tenor and
  // bass on a two-staff part with both staves in bass clef. Played as the
  // tune in the right hand and tenor + bass folded onto the left hand's staff.
  final tune = piano != null && staves(piano) == 2 && _openingClef(piano, 1) == 'F' && _openingClef(piano, 2) == 'F'
      ? parts.where((p) => p != piano && staves(p) == 1 && _openingClef(p, 1) == 'G').firstOrNull
      : null;
  final List<List<_SrcMeasure>> sources;
  if (tune != null) {
    sources = [_hideCoveredRests(_parsePart(tune, 0)), _hideCoveredRests(_parsePart(piano!, 1, fold: true))];
  } else if (piano != null) {
    sources = [_parsePart(piano, 0)];
  } else if (parts.length > 2 && pianoPair.length == 2) {
    sources = [_parsePart(pianoPair[0], 0), _parsePart(pianoPair[1], 1)];
  } else if (parts.length == 2) {
    sources = [_parsePart(parts[0], 0), _parsePart(parts[1], 1)];
  } else {
    sources = [_parsePart(parts.first, 0)];
  }
  final src = sources.length == 1 ? sources.first : _mergeParts(sources[0], sources[1]);
  _borrowHarmonies(src, parts);
  final staffCount = sources.length == 2 || twoStaff.isNotEmpty ? 2 : 1;
  _resolveCodas(src);

  final title = _firstText(root, ['work/work-title', 'movement-title']) ??
      root
          .findAllElements('credit')
          .where((c) => c.getElement('credit-type')?.innerText == 'title')
          .map((c) => c.getElement('credit-words')?.innerText.trim())
          .nonNulls
          .firstOrNull ??
      (fileName?.replaceAll(RegExp(r'\.(musicxml|xml|mxl)$', caseSensitive: false), '') ?? 'Untitled');
  final composer = root
      .findAllElements('creator')
      .where((c) => c.getAttribute('type') == 'composer')
      .map((c) => c.innerText.trim())
      .where((s) => s.isNotEmpty)
      .firstOrNull;

  final hasExplicitAccidentals = src.any((m) => m.notes.any((n) => n.accidental != null));
  final hasBeams = src.any((m) => m.notes.any((n) => n.beams.isNotEmpty));
  return _assemble(src, title.trim(), composer, staffCount,
      computeAccidentals: !hasExplicitAccidentals, computeBeams: !hasBeams);
}

/// Hides a voice's rests while another voice on its staff is sounding, and
/// all but one of several voices resting together, as a hymn written for
/// piano does (voices that had a staff each would otherwise draw rests over
/// each other's notes).
List<_SrcMeasure> _hideCoveredRests(List<_SrcMeasure> src) {
  for (final m in src) {
    for (var i = 0; i < m.rests.length; i++) {
      final r = m.rests[i];
      if (r.hidden) continue;
      final end = r.onset + r.duration;
      bool overlaps(int onset, int duration) => onset < end && onset + duration > r.onset;
      final covered = m.notes.any((n) => n.staff == r.staff && n.voice != r.voice && overlaps(n.onset, n.duration)) ||
          m.rests.take(i).any((o) => !o.hidden && o.staff == r.staff && o.voice != r.voice && overlaps(o.onset, o.duration));
      if (covered) {
        m.rests[i] = _SrcRest(r.onset, r.duration, r.staff, r.voice, r.value, r.dots, r.wholeMeasure, r.displayStep, true);
      }
    }
  }
  return src;
}

/// The sign (G, F, C) of the first clef written for [staff] (1-based) in a part.
String? _openingClef(XmlElement part, int staff) => part
    .findAllElements('clef')
    .where((c) => (int.tryParse(c.getAttribute('number') ?? '1') ?? 1) == staff)
    .firstOrNull
    ?.getElement('sign')
    ?.innerText
    .trim();

String? _firstText(XmlElement root, List<String> paths) {
  for (final path in paths) {
    XmlElement? e = root;
    for (final seg in path.split('/')) {
      e = e?.getElement(seg);
    }
    final t = e?.innerText.trim();
    if (t != null && t.isNotEmpty) return t;
  }
  return null;
}

// ---------------------------------------------------------------------------
// Source measures (as written, before repeats are unrolled)

class _SrcNote {
  _SrcNote({
    required this.pitch,
    required this.onset,
    required this.duration,
    required this.staff,
    required this.voice,
    required this.value,
    required this.dots,
    required this.tieStart,
    required this.tieStop,
    required this.accidental,
    required this.stem,
    required this.beams,
    required this.fingering,
    this.written,
    this.marks = const {},
    this.slurs = const [],
  });
  final Pitch pitch; // sounding
  final int onset, duration, staff, voice, dots;
  final NoteValue value;
  final bool tieStart, tieStop;
  final Accidental? accidental;
  final StemDir? stem;
  final List<BeamType> beams;
  final int? fingering;
  final Pitch? written; // as written, before any octave line (transposing parts)
  final Set<NoteMark> marks;
  final List<_SlurEnd> slurs;
  int octaveShift = 0; // set once the measure's octave lines are known

  /// Where the note is drawn: the written pitch moved by the octave line.
  Pitch? get shown {
    final base = written ?? pitch;
    if (octaveShift == 0) return written;
    return Pitch(base.step, base.alter, base.octave - octaveShift);
  }
}

class _SlurEnd {
  const _SlurEnd(this.start, this.number, this.above, this.dashed);
  final bool start; // else stop
  final int number;
  final bool? above;
  final bool dashed;
}

class _SrcGrace {
  _SrcGrace(this.pitch, this.written, this.onset, this.order, this.staff, this.voice, this.value, this.slash,
      this.accidental);
  final Pitch pitch;
  final Pitch? written;
  final int onset, order, staff, voice;
  final NoteValue value;
  final bool slash;
  final Accidental? accidental;
  int octaveShift = 0;
  Pitch? get shown {
    final base = written ?? pitch;
    if (octaveShift == 0) return written;
    return Pitch(base.step, base.alter, base.octave - octaveShift);
  }
}

class _SrcRest {
  _SrcRest(this.onset, this.duration, this.staff, this.voice, this.value, this.dots, this.wholeMeasure, this.displayStep,
      [this.hidden = false]);
  final int onset, duration, staff, voice, dots;
  final NoteValue value;
  final bool wholeMeasure;
  final int? displayStep;
  final bool hidden; // print-object="no": keeps time, not drawn
}

class _SrcMeasure {
  String number = '';
  int length = 0;
  bool implicit = false;
  final notes = <_SrcNote>[];
  final rests = <_SrcRest>[];
  int? fifths;
  bool? minor;
  int? beats, beatType;
  final clefs = <(int tick, int staff, Clef clef)>[];
  final tempos = <(int tick, double bpm)>[];
  final dynamics = <DynamicMark>[]; // ticks within the measure
  final wedges = <({int tick, int staff, String type, int number, bool below, int part})>[];
  bool repeatForward = false, repeatBackward = false;
  int repeatTimes = 2;
  int? timesFromWords; // "3x" written by a repeat that has no times attribute
  List<int>? endings;
  String? timeSymbol;
  final graces = <_SrcGrace>[];
  final tuplets = <(int staff, int voice, int start, int end, int number, bool? bracket, bool showNumber)>[];
  final pedals = <(int tick, String type, bool line)>[];
  final shifts = <(int tick, int staff, int octaves)>[]; // octave lines starting/stopping here
  // Navigation (see [BarJumps]); codaSign is a coda glyph not yet known to be
  // the coda itself or a "To Coda" mark.
  bool segno = false, coda = false, codaSign = false, fine = false, toCoda = false, alFine = false;
  bool doubleBar = false; // light-light or light-heavy barline at the end
  Jump? jump;
  final markers = <(MarkerKind kind, String text, bool atEnd)>[];
  final harmonies = <(int tick, HarmonyData chord)>[];
}

/// [fold] puts all of the part's staves on staff [staffOffset]: its upper
/// staff's notes stem up, the rest stem down, and only the bottom staff's
/// clefs are kept.
List<_SrcMeasure> _parsePart(XmlElement part, int staffOffset, {bool fold = false}) {
  final result = <_SrcMeasure>[];
  int staffOf(int number) => fold ? staffOffset : number - 1 + staffOffset;
  final bottom = part.findAllElements('staves').map((e) => int.tryParse(e.innerText.trim()) ?? 1).fold(1, (a, b) => a > b ? a : b);
  var divisions = 1;
  int? beats, beatType;
  List<int>? activeEnding;
  var transpose = (steps: 0, semitones: 0); // written -> sounding
  final shiftCarry = [0, 0]; // octave line in force per staff at the start of a bar

  int ticks(String? text) {
    final d = double.tryParse(text?.trim() ?? '') ?? 0;
    return (d * ticksPerQuarter / divisions).round();
  }

  int? intOf(XmlElement? e) => int.tryParse(e?.innerText.trim() ?? '');

  /// Sounding and written pitch of a <pitch> element (written only if it differs).
  (Pitch, Pitch?) pitchOf(XmlElement p) {
    final step = Pitch.stepFromLetter(p.getElement('step')?.innerText.trim() ?? 'C');
    final alter = (double.tryParse(p.getElement('alter')?.innerText.trim() ?? '0') ?? 0).round();
    final octave = intOf(p.getElement('octave')) ?? 4;
    final written = Pitch(step < 0 ? 0 : step, alter, octave);
    if (transpose.steps == 0 && transpose.semitones == 0) return (written, null);
    final d = written.step + transpose.steps;
    final newStep = d % 7, newOctave = written.octave + (d - newStep) ~/ 7;
    final natural = Pitch(newStep, 0, newOctave).midi;
    return (Pitch(newStep, written.midi + transpose.semitones - natural, newOctave), written);
  }

  for (final m in part.findElements('measure')) {
    final sm = _SrcMeasure()
      ..number = m.getAttribute('number') ?? '${result.length + 1}'
      ..implicit = m.getAttribute('implicit') == 'yes';
    var pos = 0, maxPos = 0, lastOnset = 0;
    final graceCount = <(int, int, int), int>{}; // (staff, voice, pos) -> graces so far
    final openTuplets = <(int, int), (int staff, int start, int number, bool? bracket, bool show)>{};
    final inferred = <(int, int), _TupletGuess>{}; // (staff, voice) -> tuplet without <tuplet> marks

    void flushGuess((int, int) lane) {
      final g = inferred.remove(lane);
      if (g != null && g.members > 1) sm.tuplets.add((lane.$1, lane.$2, g.start, g.last, g.actual, null, true));
    }

    // Tuplet brackets: explicit <tuplet> start/stop, else guessed from
    // consecutive notes with the same <time-modification>.
    void tupletItem(XmlElement e, int onset, int dur, int staff, int voice, NoteValue value) {
      final tm = e.getElement('time-modification');
      final actual = intOf(tm?.getElement('actual-notes'));
      final normal = intOf(tm?.getElement('normal-notes'));
      final marks = e.findElements('notations').expand((n) => n.findElements('tuplet')).toList();
      for (final t in marks.where((t) => t.getAttribute('type') == 'start')) {
        final number = int.tryParse(t.getAttribute('number') ?? '1') ?? 1;
        final shown = intOf(t.getElement('tuplet-actual')?.getElement('tuplet-number')) ?? actual ?? 3;
        final bracket = switch (t.getAttribute('bracket')) { 'yes' => true, 'no' => false, _ => null };
        openTuplets[(voice, number)] = (staff, onset, shown, bracket, t.getAttribute('show-number') != 'none');
      }
      final lane = (staff, voice);
      final covered = openTuplets.keys.any((k) => k.$1 == voice);
      if (covered || tm == null || actual == null || normal == null || actual == normal) {
        flushGuess(lane);
      } else {
        var g = inferred[lane];
        if (g == null || g.next != onset || g.actual != actual || g.normal != normal) {
          flushGuess(lane);
          g = inferred[lane] = _TupletGuess(onset, actual, normal);
        }
        final unit = (NoteValue.fromMusicXml(tm.getElement('normal-type')?.innerText.trim() ?? '') ?? value).quarters;
        g.add(onset, dur, (unit * ticksPerQuarter).round());
        if (g.complete) flushGuess(lane);
      }
      for (final t in marks.where((t) => t.getAttribute('type') == 'stop')) {
        final o = openTuplets.remove((voice, int.tryParse(t.getAttribute('number') ?? '1') ?? 1));
        if (o != null) sm.tuplets.add((o.$1, voice, o.$2, onset, o.$3, o.$4, o.$5));
      }
    }

    for (final e in m.childElements) {
      switch (e.name.local) {
        case 'attributes':
          final div = int.tryParse(e.getElement('divisions')?.innerText.trim() ?? '');
          if (div != null && div > 0) divisions = div;
          final key = e.getElement('key');
          final fifths = int.tryParse(key?.getElement('fifths')?.innerText.trim() ?? '');
          if (fifths != null) sm.fifths = fifths;
          final mode = key?.getElement('mode')?.innerText.trim();
          if (mode != null) sm.minor = mode == 'minor';
          final time = e.getElement('time');
          if (time != null) {
            final b = time.findElements('beats').map((x) => x.innerText.split('+').map((s) => int.tryParse(s.trim()) ?? 0).fold(0, (a, c) => a + c)).fold(0, (a, c) => a + c);
            final bt = int.tryParse(time.getElement('beat-type')?.innerText.trim() ?? '');
            if (b > 0 && bt != null) {
              beats = sm.beats = b;
              beatType = sm.beatType = bt;
              final symbol = time.getAttribute('symbol');
              sm.timeSymbol = symbol == 'common' || symbol == 'cut' ? symbol : null;
            }
          }
          final tr = e.getElement('transpose');
          if (tr != null) {
            final oct = intOf(tr.getElement('octave-change')) ?? 0;
            transpose = (
              steps: (intOf(tr.getElement('diatonic')) ?? 0) + 7 * oct,
              semitones: (intOf(tr.getElement('chromatic')) ?? 0) + 12 * oct,
            );
          }
          for (final c in e.findElements('clef')) {
            final number = int.tryParse(c.getAttribute('number') ?? '1') ?? 1;
            if (fold && number != bottom) continue;
            final staff = staffOf(number);
            final sign = switch (c.getElement('sign')?.innerText.trim()) {
              'G' => ClefSign.g,
              'F' => ClefSign.f,
              'C' => ClefSign.c,
              _ => null,
            };
            if (sign == null || staff > 1) continue;
            final line = int.tryParse(c.getElement('line')?.innerText.trim() ?? '') ??
                switch (sign) { ClefSign.g => 2, ClefSign.f => 4, ClefSign.c => 3 };
            final oct = int.tryParse(c.getElement('clef-octave-change')?.innerText.trim() ?? '') ?? 0;
            sm.clefs.add((pos, staff, Clef(sign, line, oct)));
          }
        case 'backup':
          pos -= ticks(e.getElement('duration')?.innerText);
          if (pos < 0) pos = 0;
        case 'forward':
          pos += ticks(e.getElement('duration')?.innerText);
          if (pos > maxPos) maxPos = pos;
        case 'direction':
          final tempo = _tempoOf(e);
          if (tempo != null) sm.tempos.add((pos, tempo));
          final staff = staffOf(intOf(e.getElement('staff')) ?? 1);
          final types = e.findElements('direction-type').expand((t) => t.childElements).toList();
          for (final t in types) {
            switch (t.name.local) {
              case 'octave-shift':
                final size = int.tryParse(t.getAttribute('size') ?? '8') ?? 8;
                final k = (size - 1) ~/ 7;
                final octaves = switch (t.getAttribute('type')) { 'down' => k, 'up' => -k, 'stop' => 0, _ => null };
                if (octaves != null && staff <= 1) sm.shifts.add((pos, staff, octaves));
              case 'pedal':
                final type = t.getAttribute('type') ?? '';
                sm.pedals.add((pos, type, t.getAttribute('line') == 'yes'));
            }
          }
          final words = types.where((t) => t.name.local == 'words').map((t) => t.innerText.trim()).join(' ').trim();
          final times = int.tryParse(_timesWords.firstMatch(words)?.group(1) ?? '');
          if (times != null && times > 1 && times < 10) {
            sm.timesFromWords = times;
            if (sm.repeatBackward && sm.repeatTimes == 2) sm.repeatTimes = times;
          }
          _navigation(sm, e.getElement('sound'), words,
              segnoSign: types.any((t) => t.name.local == 'segno'), codaSign: types.any((t) => t.name.local == 'coda'));
          _directionDynamics(e, pos + ticks(e.getElement('offset')?.innerText), staff, staffOffset, sm);
        case 'harmony':
          final chord = parseHarmony(e);
          final at = pos + ticks(e.getElement('offset')?.innerText);
          if (chord != null) sm.harmonies.add((at < 0 ? 0 : at, chord));
        case 'sound':
          final t = double.tryParse(e.getAttribute('tempo') ?? '');
          if (t != null && t > 0) sm.tempos.add((pos, t));
          _navigation(sm, e, '');
        case 'barline':
          final repeat = e.getElement('repeat');
          if (repeat != null) {
            if (repeat.getAttribute('direction') == 'forward') sm.repeatForward = true;
            if (repeat.getAttribute('direction') == 'backward') {
              sm.repeatBackward = true;
              sm.repeatTimes = int.tryParse(repeat.getAttribute('times') ?? '') ?? sm.timesFromWords ?? 2;
            }
          }
          final ending = e.getElement('ending');
          if (ending != null) {
            final type = ending.getAttribute('type');
            final numbers = RegExp(r'\d+')
                .allMatches(ending.getAttribute('number') ?? '1')
                .map((x) => int.parse(x.group(0)!))
                .toList();
            if (type == 'start') activeEnding = numbers;
            sm.endings = activeEnding ?? numbers;
            if (type == 'stop' || type == 'discontinue') activeEnding = null;
          }
          final style = e.getElement('bar-style')?.innerText.trim();
          if (e.getAttribute('location') != 'left' && (style == 'light-light' || style == 'light-heavy')) {
            sm.doubleBar = true;
          }
          _navigation(sm, null, '',
              segnoSign: e.getElement('segno') != null || e.getAttribute('segno') != null,
              codaSign: e.getElement('coda') != null || e.getAttribute('coda') != null);
        case 'note':
          final isChord = e.getElement('chord') != null;
          final number = int.tryParse(e.getElement('staff')?.innerText.trim() ?? '1') ?? 1;
          final staff = staffOf(number);
          final voice = int.tryParse(e.getElement('voice')?.innerText.trim() ?? '1') ?? 1;
          final typeText = e.getElement('type')?.innerText.trim();
          if (e.getElement('grace') != null) {
            // Ornamental: drawn before the next note, never played or scored.
            final p = e.getElement('pitch');
            if (p == null || staff > 1 || e.getAttribute('print-object') == 'no' || e.getElement('cue') != null) continue;
            final (sounding, written) = pitchOf(p);
            final key = (staff, voice, pos);
            final count = graceCount[key] ?? 0;
            if (!isChord || count == 0) graceCount[key] = count + 1;
            sm.graces.add(_SrcGrace(
              sounding,
              written,
              pos,
              isChord && count > 0 ? count - 1 : count,
              staff,
              voice,
              NoteValue.fromMusicXml(typeText ?? '') ?? NoteValue.eighth,
              e.getElement('grace')!.getAttribute('slash') == 'yes',
              _accidental(e.getElement('accidental')?.innerText.trim()),
            ));
            continue;
          }
          final dur = ticks(e.getElement('duration')?.innerText);
          final onset = isChord ? lastOnset : pos;
          if (!isChord) {
            lastOnset = pos;
            pos += dur;
            if (pos > maxPos) maxPos = pos;
          }
          if (e.getElement('cue') != null) continue;
          if (staff > 1) continue;
          var dots = e.findElements('dot').length;
          var value = typeText == null ? null : NoteValue.fromMusicXml(typeText);
          if (value == null) {
            final guess = NoteValue.fromTicks(dur);
            value = guess.$1;
            dots = guess.$2;
          }
          if (!isChord) tupletItem(e, onset, dur, staff, voice, value);

          final rest = e.getElement('rest');
          if (rest != null) {
            final ds = rest.getElement('display-step')?.innerText.trim();
            final dOct = int.tryParse(rest.getElement('display-octave')?.innerText.trim() ?? '');
            final displayStep =
                ds != null && dOct != null ? Pitch(Pitch.stepFromLetter(ds), 0, dOct).diatonic : null;
            sm.rests.add(_SrcRest(onset, dur, staff, voice, value, dots, rest.getAttribute('measure') == 'yes',
                displayStep, e.getAttribute('print-object') == 'no'));
            continue;
          }
          final p = e.getElement('pitch');
          if (p == null) continue; // unpitched percussion
          final (sounding, written) = pitchOf(p);
          final ties = e.findElements('tie').map((t) => t.getAttribute('type')).toSet();
          final fingering = int.tryParse(
              e.getElement('notations')?.findAllElements('fingering').firstOrNull?.innerText.trim() ?? '');
          sm.notes.add(_SrcNote(
            pitch: sounding,
            written: written,
            onset: onset,
            duration: dur,
            staff: staff,
            voice: voice,
            value: value,
            dots: dots,
            tieStart: ties.contains('start'),
            tieStop: ties.contains('stop'),
            accidental: _accidental(e.getElement('accidental')?.innerText.trim()),
            stem: fold
                ? (number == 1 ? StemDir.up : StemDir.down)
                : switch (e.getElement('stem')?.innerText.trim()) {
                    'up' => StemDir.up,
                    'down' => StemDir.down,
                    _ => null,
                  },
            beams: _beams(e),
            fingering: fingering,
            marks: _marks(e),
            // Folded staves' slurs keep apart (each staff numbers its own from 1).
            slurs: _slurs(e, staffOffset * 100 + (fold ? number * 10 : 0)),
          ));
      }
    }
    for (final lane in [...inferred.keys]) {
      flushGuess(lane);
    }

    // Octave lines: each note takes the last line started or stopped on its
    // staff at or before its onset (MusicXML pitches are the sounding ones).
    final shifts = [
      for (final (_, e) in (sm.shifts.indexed.toList()..sort((a, b) => a.$2.$1 != b.$2.$1 ? a.$2.$1 - b.$2.$1 : a.$1 - b.$1))) e,
    ]; // by tick, document order at equal ticks
    int shiftAt(int staff, int tick) {
      var v = shiftCarry[staff];
      for (final (t, s, octaves) in shifts) {
        if (t > tick) break;
        if (s == staff) v = octaves;
      }
      return v;
    }

    if (shifts.isNotEmpty || shiftCarry.any((s) => s != 0)) {
      for (final n in sm.notes) {
        n.octaveShift = shiftAt(n.staff, n.onset);
      }
      for (final g in sm.graces) {
        g.octaveShift = shiftAt(g.staff, g.onset);
      }
      for (var s = 0; s < 2; s++) {
        shiftCarry[s] = shiftAt(s, 1 << 30);
      }
    }

    sm.endings ??= activeEnding; // middle bars of a 3+ bar volta
    final expected = beats != null && beatType != null ? beats * ticksPerQuarter * 4 ~/ beatType : 0;
    sm.length = sm.implicit && maxPos > 0 ? maxPos : (maxPos > expected ? maxPos : expected);
    if (sm.length == 0) sm.length = ticksPerQuarter * 4;
    result.add(sm);
  }
  return result;
}

/// Consecutive notes sharing a time modification, collected until they fill
/// [normal] notes of the smallest value seen (3 eighths in the time of 2).
class _TupletGuess {
  _TupletGuess(this.start, this.actual, this.normal) : last = start, next = start;
  final int start, actual, normal;
  int last, next, sum = 0, members = 0, unit = 1 << 30;

  void add(int onset, int dur, int unitTicks) {
    last = onset;
    next = onset + dur;
    sum += dur;
    members++;
    if (unitTicks < unit) unit = unitTicks;
  }

  bool get complete => sum >= normal * unit;
}

final _daCapo = RegExp(r'\bD\.\s*C\.|\bda\s+capo\b', caseSensitive: false);
final _dalSegno = RegExp(r'\bD\.\s*S\.|\bdal\s+segno\b', caseSensitive: false);
final _alFine = RegExp(r'\bal\s+fine\b', caseSensitive: false);
final _toCoda = RegExp(r'\bto\s+coda\b', caseSensitive: false);
final _timesWords = RegExp(r'^(?:play\s+)?(\d+)\s*(?:x|×|times)$', caseSensitive: false);
final _fineWord = RegExp(r'^fine\.?$', caseSensitive: false);
final _codaWord = RegExp(r'^coda\.?$', caseSensitive: false);

/// Reads segno, coda, Fine, To Coda, D.C. and D.S. from a `<sound>` element's
/// attributes or, when it has none, from the direction's words and signs.
void _navigation(_SrcMeasure sm, XmlElement? sound, String words, {bool segnoSign = false, bool codaSign = false}) {
  String? attr(String name) => sound?.getAttribute(name);
  final fromSound = ['segno', 'coda', 'tocoda', 'dacapo', 'dalsegno', 'fine'].any((a) => attr(a) != null);
  var segno = false, coda = false, toCoda = false, fine = false;
  Jump? jump;
  if (fromSound) {
    segno = attr('segno') != null;
    coda = attr('coda') != null;
    toCoda = attr('tocoda') != null;
    fine = attr('fine') != null;
    if (attr('dacapo') == 'yes') jump = Jump.daCapo;
    if (attr('dalsegno') != null) jump = Jump.dalSegno;
  } else {
    segno = segnoSign;
    toCoda = _toCoda.hasMatch(words);
    if (_daCapo.hasMatch(words)) jump = Jump.daCapo;
    if (_dalSegno.hasMatch(words)) jump = Jump.dalSegno;
    fine = _fineWord.hasMatch(words);
    if (_codaWord.hasMatch(words)) coda = true;
    if (codaSign && !toCoda && !coda) sm.codaSign = true;
  }
  if (jump != null && _alFine.hasMatch(words)) sm.alFine = true;
  sm.segno |= segno;
  sm.coda |= coda;
  sm.toCoda |= toCoda;
  sm.fine |= fine;
  sm.jump ??= jump;

  // What to draw.
  if (segno || segnoSign) sm.markers.add((MarkerKind.segno, '', false));
  if (codaSign || (coda && !_codaWord.hasMatch(words))) sm.markers.add((MarkerKind.coda, '', toCoda));
  final text = words.isNotEmpty && (jump != null || fine || toCoda || coda)
      ? words
      : switch ((jump, fine, toCoda)) {
          (Jump.daCapo, _, _) => 'D.C.',
          (Jump.dalSegno, _, _) => 'D.S.',
          (_, true, _) => 'Fine',
          (_, _, true) => 'To Coda',
          _ => '',
        };
  if (text.isNotEmpty) sm.markers.add((MarkerKind.text, text, jump != null || fine || toCoda));
}

/// Settles coda signs that weren't labelled (the last one is the coda, earlier
/// ones mean "To Coda"), and an "al Fine" with no Fine marked, which ends at
/// the last double barline before the jump.
void _resolveCodas(List<_SrcMeasure> src) {
  final signs = [for (var i = 0; i < src.length; i++) if (src[i].codaSign) i];
  if (signs.isNotEmpty) {
    final hasCoda = src.any((m) => m.coda);
    for (final i in signs) {
      if (!hasCoda && i == signs.last) {
        src[i].coda = true;
      } else if (!hasCoda || i < src.indexWhere((m) => m.coda)) {
        src[i].toCoda = true;
      }
    }
  }
  if (!src.any((m) => m.fine)) {
    final j = src.indexWhere((m) => m.jump != null && m.alFine);
    if (j > 0) {
      final k = src.sublist(0, j).lastIndexWhere((m) => m.doubleBar);
      if (k >= 0) src[k].fine = true;
    }
  }
}

/// Dynamics marks and hairpin ends in a `<direction>` (see dynamics.dart).
void _directionDynamics(XmlElement direction, int tick, int staff, int staffOffset, _SrcMeasure sm) {
  if (staff > 1 || staff < 0) return;
  final below = direction.getAttribute('placement') != 'above';
  for (final type in direction.findElements('direction-type')) {
    for (final d in type.findElements('dynamics')) {
      for (final mark in d.childElements) {
        if (dynamicElementNames.contains(mark.name.local)) {
          sm.dynamics.add(DynamicMark(tick: tick < 0 ? 0 : tick, staff: staff, text: mark.name.local, below: below));
        }
      }
    }
    for (final w in type.findElements('wedge')) {
      final kind = w.getAttribute('type');
      if (kind != 'crescendo' && kind != 'diminuendo' && kind != 'stop') continue;
      final number = int.tryParse(w.getAttribute('number') ?? '1') ?? 1;
      sm.wedges.add((tick: tick < 0 ? 0 : tick, staff: staff, type: kind!, number: number, below: below, part: staffOffset));
    }
  }
}

Set<NoteMark> _marks(XmlElement note) {
  final out = <NoteMark>{};
  for (final n in note.findElements('notations')) {
    for (final a in n.findElements('articulations').expand((a) => a.childElements)) {
      switch (a.name.local) {
        case 'staccato':
          out.add(NoteMark.staccato);
        case 'staccatissimo' || 'spiccato':
          out.add(NoteMark.staccatissimo);
        case 'accent':
          out.add(NoteMark.accent);
        case 'strong-accent':
          out.add(NoteMark.strongAccent);
        case 'tenuto':
          out.add(NoteMark.tenuto);
        case 'detached-legato':
          out.addAll([NoteMark.tenuto, NoteMark.staccato]);
      }
    }
    for (final f in n.findElements('fermata')) {
      out.add(f.getAttribute('type') == 'inverted' ? NoteMark.fermataBelow : NoteMark.fermata);
    }
    for (final o in n.findElements('ornaments').expand((o) => o.childElements)) {
      switch (o.name.local) {
        case 'trill-mark':
          out.add(NoteMark.trill);
        case 'mordent':
          out.add(NoteMark.mordent);
        case 'inverted-mordent':
          out.add(NoteMark.invertedMordent);
        case 'turn' || 'inverted-turn' || 'delayed-turn':
          out.add(NoteMark.turn);
        case 'tremolo' when (o.getAttribute('type') ?? 'single') == 'single':
          final strokes = int.tryParse(o.innerText.trim()) ?? 3;
          out.add([NoteMark.tremolo1, NoteMark.tremolo2, NoteMark.tremolo3][strokes.clamp(1, 3) - 1]);
      }
    }
    if (n.findElements('arpeggiate').isNotEmpty) out.add(NoteMark.arpeggio);
  }
  return out;
}

List<_SlurEnd> _slurs(XmlElement note, int numberOffset) => [
      for (final s in note.findElements('notations').expand((n) => n.findElements('slur')))
        if (s.getAttribute('type') == 'start' || s.getAttribute('type') == 'stop')
          _SlurEnd(
            s.getAttribute('type') == 'start',
            numberOffset + (int.tryParse(s.getAttribute('number') ?? '1') ?? 1),
            switch (s.getAttribute('placement') ?? s.getAttribute('orientation')) {
              'above' || 'over' => true,
              'below' || 'under' => false,
              _ => null,
            },
            s.getAttribute('line-type') == 'dashed' || s.getAttribute('line-type') == 'dotted',
          ),
    ];

double? _tempoOf(XmlElement direction) {
  final sound = direction.getElement('sound');
  final t = double.tryParse(sound?.getAttribute('tempo') ?? '');
  if (t != null && t > 0) return t;
  final metro = direction.findAllElements('metronome').firstOrNull;
  final perMinute = double.tryParse(metro?.getElement('per-minute')?.innerText.trim() ?? '');
  final unit = NoteValue.fromMusicXml(metro?.getElement('beat-unit')?.innerText.trim() ?? '');
  if (perMinute == null || unit == null) return null;
  final dotted = metro!.getElement('beat-unit-dot') != null;
  return perMinute * unit.quarters * (dotted ? 1.5 : 1);
}

Accidental? _accidental(String? text) => switch (text) {
      'sharp' || 'natural-sharp' => Accidental.sharp,
      'flat' || 'natural-flat' => Accidental.flat,
      'natural' => Accidental.natural,
      'double-sharp' || 'sharp-sharp' => Accidental.doubleSharp,
      'flat-flat' || 'double-flat' => Accidental.doubleFlat,
      _ => null,
    };

List<BeamType> _beams(XmlElement note) {
  final byLevel = <int, BeamType>{};
  for (final b in note.findElements('beam')) {
    final level = int.tryParse(b.getAttribute('number') ?? '1') ?? 1;
    final type = switch (b.innerText.trim()) {
      'begin' => BeamType.begin,
      'continue' => BeamType.continued,
      'end' => BeamType.end,
      'forward hook' => BeamType.forwardHook,
      'backward hook' => BeamType.backwardHook,
      _ => null,
    };
    if (type != null) byLevel[level] = type;
  }
  if (byLevel.isEmpty) return const [];
  final maxLevel = byLevel.keys.reduce((a, b) => a > b ? a : b);
  return [for (var l = 1; l <= maxLevel; l++) byLevel[l] ?? BeamType.continued];
}

List<_SrcMeasure> _mergeParts(List<_SrcMeasure> upper, List<_SrcMeasure> lower) {
  for (var i = 0; i < upper.length && i < lower.length; i++) {
    final u = upper[i], l = lower[i];
    u.notes.addAll(l.notes);
    u.rests.addAll(l.rests);
    u.clefs.addAll(l.clefs);
    u.graces.addAll(l.graces);
    u.tuplets.addAll(l.tuplets);
    u.pedals.addAll(l.pedals);
    u.segno |= l.segno;
    u.coda |= l.coda;
    u.codaSign |= l.codaSign;
    u.fine |= l.fine;
    u.toCoda |= l.toCoda;
    u.alFine |= l.alFine;
    u.doubleBar |= l.doubleBar;
    u.jump ??= l.jump;
    for (final mk in l.markers) {
      if (!u.markers.contains(mk)) u.markers.add(mk);
    }
    u.dynamics.addAll(l.dynamics);
    u.wedges.addAll(l.wedges);
    u.harmonies.addAll(l.harmonies);
    if (l.length > u.length) u.length = l.length;
  }
  return upper;
}

/// Chord symbols written in another part (a vocal line or a chords-only
/// staff) when the piano part has none of its own.
void _borrowHarmonies(List<_SrcMeasure> src, List<XmlElement> parts) {
  if (src.any((m) => m.harmonies.isNotEmpty)) return;
  for (final part in parts) {
    if (!part.findAllElements('harmony').any((h) => parseHarmony(h) != null)) continue;
    final other = _parsePart(part, 0);
    for (var i = 0; i < src.length && i < other.length; i++) {
      src[i].harmonies.addAll(other[i].harmonies);
    }
    return;
  }
}

// ---------------------------------------------------------------------------
// Unroll repeats and build the final score

enum Jump { daCapo, dalSegno }

/// Navigation marks of one written bar, for [playbackOrder].
class BarJumps {
  const BarJumps({this.segno = false, this.coda = false, this.fine = false, this.toCoda = false, this.jump});
  final bool segno; // D.S. goes back to the start of this bar
  final bool coda; // "To Coda" goes to the start of this bar
  final bool fine; // after a D.C./D.S. the piece ends with this bar
  final bool toCoda; // after a D.C./D.S. go to the coda after this bar
  final Jump? jump; // D.C. or D.S. after this bar
  static const none = BarJumps();
}

/// Written bar indices in the order they are played: repeats and voltas
/// unrolled, then D.C./D.S. jumps from [jumps]. Each jump is taken once, and
/// after it repeats are not taken again (the last volta is played), as is
/// conventional; Fine and To Coda only apply after a jump.
List<int> playbackOrder(List<({bool forward, bool backward, int times, List<int>? endings})> m,
    [List<BarJumps>? jumps]) {
  BarJumps j(int i) => jumps?[i] ?? BarJumps.none;
  final order = <int>[];
  final taken = <int, int>{};
  final jumpsTaken = <int>{};
  var i = 0, repeatStart = 0, pass = 1;
  var jumped = false, afterJump = false;
  while (i < m.length && order.length < m.length * 8) {
    final cur = m[i];
    if (cur.forward && !jumped) {
      repeatStart = i;
      pass = 1;
    }
    jumped = false;
    if (cur.endings != null && !cur.endings!.contains(afterJump ? _lastEnding(m, i) : pass)) {
      i++;
      continue;
    }
    order.add(i);
    if (!afterJump && cur.endings == null && pass > 1 && i > 0 && m[i - 1].endings != null && !_insideRepeat(m, i)) {
      // Left the last volta section: later repeats start here. (A "1st time
      // only" bar inside a repeat is followed by more of the same repeat.)
      repeatStart = i;
      pass = 1;
    }
    if (cur.backward && !afterJump) {
      final t = taken[i] ?? 0;
      if (t < cur.times - 1) {
        taken[i] = t + 1;
        pass++;
        i = repeatStart;
        jumped = true;
        continue;
      }
      taken.remove(i);
      repeatStart = i + 1;
    }
    if (afterJump && j(i).fine) break;
    if (afterJump && j(i).toCoda) {
      final coda = [for (var k = i + 1; k < m.length; k++) if (j(k).coda) k].firstOrNull;
      if (coda != null) {
        i = coda;
        jumped = true;
        continue;
      }
    }
    final jump = j(i).jump;
    if (jump != null && jumpsTaken.add(i)) {
      var target = 0;
      if (jump == Jump.dalSegno) {
        final segnos = [for (var k = 0; k < m.length; k++) if (j(k).segno) k];
        target = segnos.lastWhere((k) => k <= i, orElse: () => segnos.firstOrNull ?? 0);
      }
      afterJump = true;
      i = repeatStart = target;
      pass = 1;
      jumped = true;
      continue;
    }
    i++;
  }
  return order;
}

/// Highest ending number in the run of volta bars around [i] (the volta
/// played on the last time through).
int _lastEnding(List<({bool forward, bool backward, int times, List<int>? endings})> m, int i) {
  var a = i, b = i;
  while (a > 0 && m[a - 1].endings != null) {
    a--;
  }
  while (b + 1 < m.length && m[b + 1].endings != null) {
    b++;
  }
  return [for (var k = a; k <= b; k++) ...m[k].endings!].reduce((x, y) => x > y ? x : y);
}

/// Whether the ending bars just before [i] are a "1st time only" style
/// ending inside a repeat (no backward repeat of their own, and the repeat's
/// backward barline is still ahead), so leaving them doesn't end the repeat.
bool _insideRepeat(List<({bool forward, bool backward, int times, List<int>? endings})> m, int i) {
  for (var j = i - 1; j >= 0 && m[j].endings != null; j--) {
    if (m[j].backward) return false;
  }
  for (var j = i; j < m.length; j++) {
    if (m[j].backward) return true;
    if (m[j].forward && j > i) return false;
  }
  return false;
}

Score _assemble(List<_SrcMeasure> src, String title, String? composer, int staffCount,
    {required bool computeAccidentals, required bool computeBeams}) {
  // Attribute state at the start of each source measure (in written order).
  final fifthsAt = <int>[], beatsAt = <int>[], beatTypeAt = <int>[];
  final clefsAt = <List<Clef>>[];
  final symbolAt = <String?>[];
  var fifths = 0, beats = 4, beatType = 4;
  String? symbol;
  var clefs = [Clef.treble, staffCount == 1 ? Clef.treble : Clef.bass];
  bool? minor;
  for (final m in src) {
    fifths = m.fifths ?? fifths;
    beats = m.beats ?? beats;
    beatType = m.beatType ?? beatType;
    if (m.beats != null) symbol = m.timeSymbol;
    symbolAt.add(symbol);
    minor ??= m.minor;
    final startClefs = [...clefs];
    for (final (tick, staff, clef) in m.clefs) {
      if (tick == 0) startClefs[staff] = clef;
    }
    fifthsAt.add(fifths);
    beatsAt.add(beats);
    beatTypeAt.add(beatType);
    clefsAt.add(startClefs);
    clefs = [...startClefs];
    for (final (tick, staff, clef) in m.clefs) {
      if (tick > 0) clefs[staff] = clef;
    }
  }

  final order = playbackOrder([
    for (final m in src) (forward: m.repeatForward, backward: m.repeatBackward, times: m.repeatTimes, endings: m.endings),
  ], [
    for (final m in src) BarJumps(segno: m.segno, coda: m.coda, fine: m.fine, toCoda: m.toCoda, jump: m.jump),
  ]);

  final measures = <Measure>[];
  final notes = <ScoreNote>[];
  final rests = <ScoreRest>[];
  final tempos = <TempoChange>[];
  final clefChanges = <ClefChange>[];
  final graces = <GraceNote>[];
  final slurs = <Slur>[];
  final openSlurs = <int, (int id, bool? above, bool dashed)>{};
  final tuplets = <Tuplet>[];
  final pedalEvents = <(int, String, bool)>[];
  final markers = <ScoreMarker>[];
  final dynamics = <DynamicMark>[];
  final hairpins = <Hairpin>[];
  final openWedges = <(int, int), ({int tick, int staff, bool crescendo, bool below, int barEnd})>{}; // by part and wedge number
  final chords = <ChordSymbol>[];
  final currentClef = <Clef?>[null, null];
  var start = 0;
  var id = 0;
  for (final si in order) {
    final m = src[si];
    final index = measures.length;
    final prev = measures.lastOrNull;
    measures.add(Measure(
      index: index,
      number: m.number,
      start: start,
      length: m.length,
      beats: beatsAt[si],
      beatType: beatTypeAt[si],
      fifths: fifthsAt[si],
      clefs: clefsAt[si],
      showTime: prev == null || prev.beats != beatsAt[si] || prev.beatType != beatTypeAt[si],
      timeSymbol: symbolAt[si],
    ));
    void setClef(int tick, int staff, Clef clef) {
      if (currentClef[staff] == clef) return;
      currentClef[staff] = clef;
      clefChanges.add(ClefChange(tick, staff, clef));
    }

    for (var s = 0; s < staffCount; s++) {
      setClef(start, s, clefsAt[si][s]);
    }
    for (final (tick, staff, clef) in m.clefs) {
      if (tick > 0) setClef(start + tick, staff, clef);
    }
    for (final (tick, bpm) in m.tempos) {
      if (tempos.lastOrNull?.bpm != bpm) tempos.add(TempoChange(start + tick, bpm));
    }
    final slurEnds = <(int onset, int id, _SlurEnd e)>[];
    for (final d in m.dynamics) {
      dynamics.add(DynamicMark(tick: start + d.tick, staff: d.staff, text: d.text, below: d.below));
    }
    // Hairpins are paired in playback order, so one inside a repeat is drawn
    // (and judged) on every pass.
    for (final w in [...m.wedges]..sort((a, b) => a.tick - b.tick)) {
      final open = openWedges.remove((w.part, w.number));
      if (open != null && (w.type == 'stop' || open.tick < start + w.tick)) {
        hairpins.add(Hairpin(start: open.tick, end: start + w.tick, staff: open.staff, crescendo: open.crescendo, below: open.below));
      }
      if (w.type != 'stop') {
        openWedges[(w.part, w.number)] = (tick: start + w.tick, staff: w.staff, crescendo: w.type == 'crescendo', below: w.below, barEnd: start + m.length);
      }
    }
    for (final n in m.notes) {
      for (final e in n.slurs) {
        slurEnds.add((n.onset, id, e));
      }
      notes.add(ScoreNote(
        id: id++,
        pitch: n.pitch,
        onset: start + n.onset,
        duration: n.duration,
        staff: n.staff,
        voice: n.voice,
        value: n.value,
        dots: n.dots,
        measure: index,
        tieStart: n.tieStart,
        tieStop: n.tieStop,
        accidental: n.accidental,
        stem: n.stem,
        beams: n.beams,
        fingering: n.fingering,
        writtenPitch: n.shown,
        octaveShift: n.octaveShift,
        marks: n.marks,
      ));
    }
    // Slurs pair up by number in document order, stops before starts on the
    // same note (one can end and the next begin there). A cross-staff slur's
    // stop can come first in the file: it waits for a start earlier in time.
    final waiting = <int, (int onset, int id)>{};
    for (var i = 0; i < slurEnds.length;) {
      final noteId = slurEnds[i].$2;
      final ends = [for (; i < slurEnds.length && slurEnds[i].$2 == noteId; i++) slurEnds[i]];
      for (final (onset, _, e) in ends.where((x) => !x.$3.start)) {
        final from = openSlurs.remove(e.number);
        if (from != null) {
          slurs.add(Slur(from.$1, noteId, above: from.$2 ?? e.above, dashed: from.$3));
        } else {
          waiting[e.number] = (onset, noteId);
        }
      }
      for (final (onset, _, e) in ends.where((x) => x.$3.start)) {
        final stop = waiting[e.number];
        if (stop != null && onset < stop.$1) {
          waiting.remove(e.number);
          slurs.add(Slur(noteId, stop.$2, above: e.above, dashed: e.dashed));
        } else {
          openSlurs[e.number] = (noteId, e.above, e.dashed);
        }
      }
    }
    for (final g in m.graces) {
      final shown = g.shown ?? g.pitch;
      final keyAlter = keyAlterations(fifthsAt[si])[shown.step];
      graces.add(GraceNote(
        pitch: g.pitch,
        writtenPitch: g.shown,
        onset: start + g.onset,
        order: g.order,
        staff: g.staff,
        voice: g.voice,
        value: g.value,
        measure: index,
        slash: g.slash,
        accidental: computeAccidentals
            ? (shown.alter != keyAlter ? accidentalForAlter(shown.alter) : null)
            : g.accidental,
      ));
    }
    for (final (staff, voice, a, b, number, bracket, show) in m.tuplets) {
      tuplets.add(Tuplet(
          staff: staff, voice: voice, start: start + a, end: start + b, number: number, measure: index,
          bracket: bracket, showNumber: show));
    }
    for (final (tick, type, line) in [...m.pedals]..sort((a, b) => a.$1 - b.$1)) {
      pedalEvents.add((start + tick, type, line));
    }
    for (final (kind, text, atEnd) in m.markers) {
      markers.add(ScoreMarker(index, kind, text: text, atEnd: atEnd));
    }
    for (final (tick, h) in m.harmonies) {
      if (chords.any((c) => c.tick == start + tick)) continue; // one per moment (e.g. written on both staves)
      chords.add(ChordSymbol(
          tick: start + tick, measure: index, root: h.root, suffix: h.suffix, intervals: h.intervals, bass: h.bass));
    }
    for (final r in m.rests.where((r) => !r.hidden)) {
      rests.add(ScoreRest(
        onset: start + r.onset,
        duration: r.wholeMeasure ? m.length : r.duration,
        staff: r.staff,
        voice: r.voice,
        value: r.value,
        dots: r.dots,
        measure: index,
        wholeMeasure: r.wholeMeasure,
        displayStep: r.displayStep,
      ));
    }
    start += m.length;
  }

  for (final open in openWedges.values) {
    // Never stopped: end it with its bar.
    hairpins.add(Hairpin(start: open.tick, end: open.barEnd, staff: open.staff, crescendo: open.crescendo, below: open.below));
  }
  notes.sort((a, b) => a.onset != b.onset ? a.onset - b.onset : a.midi - b.midi);
  dynamics.sort((a, b) => a.tick - b.tick);
  hairpins.sort((a, b) => a.start - b.start);
  clefChanges.sort((a, b) => a.tick - b.tick);
  chords.sort((a, b) => a.tick - b.tick);
  tempos.sort((a, b) => a.tick - b.tick);
  if (tempos.isEmpty || tempos.first.tick > 0) {
    tempos.insert(0, TempoChange(0, tempos.isEmpty ? 100 : tempos.first.bpm));
  }

  // Sustain pedal spans.
  final pedals = <PedalMark>[];
  int? down;
  var downLine = true;
  void lift(int tick) {
    if (down != null && tick > down!) pedals.add(PedalMark(down!, tick, line: downLine));
    down = null;
  }

  for (final (tick, type, line) in pedalEvents) {
    switch (type) {
      case 'start' || 'resume':
        lift(tick);
        down = tick;
        downLine = line;
      case 'change':
        final wasLine = downLine;
        lift(tick);
        down = tick;
        downLine = wasLine;
      case 'stop' || 'discontinue':
        lift(tick);
    }
  }
  lift(start);

  _linkTies(notes);
  final score = Score(
    title: title,
    composer: composer,
    staffCount: staffCount,
    measures: measures,
    notes: notes,
    rests: rests,
    tempos: tempos,
    clefChanges: clefChanges,
    minor: minor ?? false,
    graceNotes: graces,
    slurs: slurs,
    tuplets: tuplets,
    pedals: pedals,
    markers: markers,
    dynamics: dynamics,
    hairpins: hairpins,
    chords: chords,
  );
  if (computeAccidentals) _computeAccidentals(score);
  if (computeBeams) _computeBeams(score);
  _computeStems(score);
  return score;
}

void _linkTies(List<ScoreNote> notes) {
  final open = <int, List<ScoreNote>>{}; // midi -> notes waiting for their continuation
  for (final n in notes) {
    if (n.tieStop) {
      // The tied note must end where this one starts; prefer the same voice
      // and staff when two voices hold the same key.
      final candidates = open[n.midi]?.where((f) => (n.onset - f.end).abs() <= 10).toList() ?? const [];
      ScoreNote? pick(bool Function(ScoreNote) test) => candidates.where(test).firstOrNull;
      final from = pick((f) => f.voice == n.voice && f.staff == n.staff) ?? pick((f) => f.voice == n.voice) ?? candidates.firstOrNull;
      if (from != null) {
        n.tiedFrom = from;
        open[n.midi]!.remove(from);
      }
    }
    if (n.tieStart) {
      final waiting = open[n.midi] ??= [];
      waiting.removeWhere((f) => f.end < n.onset - 10); // never continued
      waiting.add(n);
    }
  }
}

/// Key-signature alteration of each step (C..B) for a number of fifths.
List<int> keyAlterations(int fifths) {
  final alters = List.filled(7, 0);
  const sharpOrder = [3, 0, 4, 1, 5, 2, 6]; // F C G D A E B
  const flatOrder = [6, 2, 5, 1, 4, 0, 3]; // B E A D G C F
  for (var i = 0; i < fifths.abs() && i < 7; i++) {
    if (fifths > 0) {
      alters[sharpOrder[i]] = 1;
    } else {
      alters[flatOrder[i]] = -1;
    }
  }
  return alters;
}

void _computeAccidentals(Score score) {
  final byMeasure = <int, List<ScoreNote>>{};
  for (final n in score.notes) {
    (byMeasure[n.measure] ??= []).add(n);
  }
  for (final MapEntry(key: mi, value: ns) in byMeasure.entries) {
    final key = keyAlterations(score.measures[mi].fifths);
    final state = [<int, int>{}, <int, int>{}]; // per staff: diatonic -> alter
    for (final n in ns) {
      final w = n.written;
      final current = state[n.staff][w.diatonic] ?? key[w.step];
      if (n.tieStop && n.tiedFrom != null) {
        state[n.staff][w.diatonic] = w.alter;
        continue;
      }
      if (w.alter != current) n.accidental = accidentalForAlter(w.alter);
      state[n.staff][w.diatonic] = w.alter;
    }
  }
}

/// Groups notes into chords: same staff, voice and onset.
Map<(int, int, int), List<ScoreNote>> chordsOf(Iterable<ScoreNote> notes) {
  final chords = <(int, int, int), List<ScoreNote>>{};
  for (final n in notes) {
    (chords[(n.staff, n.voice, n.onset)] ??= []).add(n);
  }
  return chords;
}

void _computeBeams(Score score) {
  final chords = chordsOf(score.notes);
  // Per (staff, voice), chords in time order.
  final lanes = <(int, int), List<List<ScoreNote>>>{};
  for (final MapEntry(:key, :value) in chords.entries) {
    (lanes[(key.$1, key.$2)] ??= []).add(value);
  }
  final restOnsets = {for (final r in score.rests) (r.staff, r.voice, r.onset)};
  for (final lane in lanes.values) {
    lane.sort((a, b) => a.first.onset - b.first.onset);
    var group = <List<ScoreNote>>[];
    void flush() {
      if (group.length >= 2) {
        for (var i = 0; i < group.length; i++) {
          final level1 = i == 0 ? BeamType.begin : (i == group.length - 1 ? BeamType.end : BeamType.continued);
          for (final n in group[i]) {
            final levels = <BeamType>[level1];
            for (var l = 2; l <= n.value.beams; l++) {
              bool has(int j) => j >= 0 && j < group.length && group[j].first.value.beams >= l;
              final prev = has(i - 1), next = has(i + 1);
              levels.add(prev && next
                  ? BeamType.continued
                  : prev
                      ? BeamType.end
                      : next
                          ? BeamType.begin
                          : (i == 0 ? BeamType.forwardHook : BeamType.backwardHook));
            }
            n.beams = levels;
          }
        }
      }
      group = [];
    }

    for (final chord in lane) {
      final n = chord.first;
      final m = score.measures[n.measure];
      final beat = m.beatTicks;
      final groupIndex = (n.onset - m.start) ~/ beat;
      final beamable = n.value.beams > 0;
      if (group.isNotEmpty) {
        final g = group.first.first;
        final sameBeat = g.measure == n.measure && (g.onset - m.start) ~/ beat == groupIndex;
        final restBetween = restOnsets.any((r) =>
            r.$1 == n.staff && r.$2 == n.voice && r.$3 > group.last.first.onset && r.$3 < n.onset);
        if (!beamable || !sameBeat || restBetween) flush();
      }
      if (beamable) group.add(chord);
    }
    flush();
  }
}

void _computeStems(Score score) {
  final chords = chordsOf(score.notes.where((n) => n.value.quarters < 4));
  // Voices present per staff per measure, to decide up/down for polyphony.
  final voices = <(int, int), Set<int>>{};
  for (final n in score.notes) {
    (voices[(n.measure, n.staff)] ??= {}).add(n.voice);
  }
  StemDir naturalDir(List<ScoreNote> notes) {
    final clef = score.clefAt(notes.first.staff, notes.first.onset);
    final middle = clef.bottomLine + 4;
    final hi = notes.map((n) => n.written.diatonic).reduce((a, b) => a > b ? a : b);
    final lo = notes.map((n) => n.written.diatonic).reduce((a, b) => a < b ? a : b);
    return (hi - middle) > (middle - lo) ? StemDir.down : StemDir.up;
  }

  final beamGroups = <List<ScoreNote>>[];
  final openByLane = <(int, int), List<ScoreNote>>{};
  final sortedChords = chords.values.toList()..sort((a, b) => a.first.onset - b.first.onset);
  for (final chord in sortedChords) {
    final n = chord.first;
    if (chord.every((c) => c.stem != null)) continue;
    final vs = (voices[(n.measure, n.staff)] ?? {n.voice}).toList()..sort();
    final dir = vs.length > 1 ? (n.voice == vs.first ? StemDir.up : StemDir.down) : naturalDir(chord);
    for (final c in chord) {
      c.stem ??= dir;
    }
    // Track beam groups so all stems in a group point the same way.
    if (vs.length == 1 && n.beams.isNotEmpty) {
      final lane = (n.staff, n.voice);
      if (n.beams.first == BeamType.begin) {
        openByLane[lane] = [...chord];
      } else {
        openByLane[lane]?.addAll(chord);
      }
      if (n.beams.first == BeamType.end) {
        final group = openByLane.remove(lane);
        if (group != null) beamGroups.add(group);
      }
    }
  }
  for (final g in beamGroups) {
    final dir = naturalDir(g);
    for (final n in g) {
      n.stem = dir;
    }
  }
}
