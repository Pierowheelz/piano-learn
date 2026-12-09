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
  // two single-staff parts (right hand / left hand), else the first part.
  final twoStaff = parts.where((p) => staves(p) >= 2).toList();
  final List<List<_SrcMeasure>> sources;
  if (twoStaff.isNotEmpty) {
    final piano = twoStaff.firstWhere(
      (p) => (partNames[p.getAttribute('id')] ?? '').contains('piano'),
      orElse: () => twoStaff.first,
    );
    sources = [_parsePart(piano, 0)];
  } else if (parts.length == 2) {
    sources = [_parsePart(parts[0], 0), _parsePart(parts[1], 1)];
  } else {
    sources = [_parsePart(parts.first, 0)];
  }
  final src = sources.length == 1 ? sources.first : _mergeParts(sources[0], sources[1]);
  _borrowHarmonies(src, parts);
  final staffCount = sources.length == 2 || twoStaff.isNotEmpty ? 2 : 1;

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
  });
  final Pitch pitch;
  final int onset, duration, staff, voice, dots;
  final NoteValue value;
  final bool tieStart, tieStop;
  final Accidental? accidental;
  final StemDir? stem;
  final List<BeamType> beams;
  final int? fingering;
}

class _SrcRest {
  _SrcRest(this.onset, this.duration, this.staff, this.voice, this.value, this.dots, this.wholeMeasure, this.displayStep);
  final int onset, duration, staff, voice, dots;
  final NoteValue value;
  final bool wholeMeasure;
  final int? displayStep;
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
  List<int>? endings;
  final harmonies = <(int tick, HarmonyData chord)>[];
}

List<_SrcMeasure> _parsePart(XmlElement part, int staffOffset) {
  final result = <_SrcMeasure>[];
  var divisions = 1;
  int? beats, beatType;
  List<int>? activeEnding;

  int ticks(String? text) {
    final d = double.tryParse(text?.trim() ?? '') ?? 0;
    return (d * ticksPerQuarter / divisions).round();
  }

  for (final m in part.findElements('measure')) {
    final sm = _SrcMeasure()
      ..number = m.getAttribute('number') ?? '${result.length + 1}'
      ..implicit = m.getAttribute('implicit') == 'yes';
    var pos = 0, maxPos = 0, lastOnset = 0;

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
            }
          }
          for (final c in e.findElements('clef')) {
            final staff = (int.tryParse(c.getAttribute('number') ?? '1') ?? 1) - 1 + staffOffset;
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
          _directionDynamics(e, pos + ticks(e.getElement('offset')?.innerText), staffOffset, sm);
        case 'harmony':
          final chord = parseHarmony(e);
          final at = pos + ticks(e.getElement('offset')?.innerText);
          if (chord != null) sm.harmonies.add((at < 0 ? 0 : at, chord));
        case 'sound':
          final t = double.tryParse(e.getAttribute('tempo') ?? '');
          if (t != null && t > 0) sm.tempos.add((pos, t));
        case 'barline':
          final repeat = e.getElement('repeat');
          if (repeat != null) {
            if (repeat.getAttribute('direction') == 'forward') sm.repeatForward = true;
            if (repeat.getAttribute('direction') == 'backward') {
              sm.repeatBackward = true;
              sm.repeatTimes = int.tryParse(repeat.getAttribute('times') ?? '') ?? 2;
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
        case 'note':
          if (e.getElement('grace') != null) continue; // ornamental, not scored
          final isChord = e.getElement('chord') != null;
          final dur = ticks(e.getElement('duration')?.innerText);
          final onset = isChord ? lastOnset : pos;
          if (!isChord) {
            lastOnset = pos;
            pos += dur;
            if (pos > maxPos) maxPos = pos;
          }
          if (e.getElement('cue') != null) continue;
          final staff = ((int.tryParse(e.getElement('staff')?.innerText.trim() ?? '1') ?? 1) - 1 + staffOffset);
          if (staff > 1) continue;
          final voice = int.tryParse(e.getElement('voice')?.innerText.trim() ?? '1') ?? 1;
          final typeText = e.getElement('type')?.innerText.trim();
          var dots = e.findElements('dot').length;
          var value = typeText == null ? null : NoteValue.fromMusicXml(typeText);
          if (value == null) {
            final guess = NoteValue.fromTicks(dur);
            value = guess.$1;
            dots = guess.$2;
          }

          final rest = e.getElement('rest');
          if (rest != null) {
            final ds = rest.getElement('display-step')?.innerText.trim();
            final dOct = int.tryParse(rest.getElement('display-octave')?.innerText.trim() ?? '');
            final displayStep =
                ds != null && dOct != null ? Pitch(Pitch.stepFromLetter(ds), 0, dOct).diatonic : null;
            sm.rests.add(_SrcRest(onset, dur, staff, voice, value, dots, rest.getAttribute('measure') == 'yes', displayStep));
            continue;
          }
          final p = e.getElement('pitch');
          if (p == null) continue; // unpitched percussion
          final step = Pitch.stepFromLetter(p.getElement('step')?.innerText.trim() ?? 'C');
          final alter = (double.tryParse(p.getElement('alter')?.innerText.trim() ?? '0') ?? 0).round();
          final octave = int.tryParse(p.getElement('octave')?.innerText.trim() ?? '4') ?? 4;
          final ties = e.findElements('tie').map((t) => t.getAttribute('type')).toSet();
          final fingering = int.tryParse(
              e.getElement('notations')?.findAllElements('fingering').firstOrNull?.innerText.trim() ?? '');
          sm.notes.add(_SrcNote(
            pitch: Pitch(step < 0 ? 0 : step, alter, octave),
            onset: onset,
            duration: dur,
            staff: staff,
            voice: voice,
            value: value,
            dots: dots,
            tieStart: ties.contains('start'),
            tieStop: ties.contains('stop'),
            accidental: _accidental(e.getElement('accidental')?.innerText.trim()),
            stem: switch (e.getElement('stem')?.innerText.trim()) {
              'up' => StemDir.up,
              'down' => StemDir.down,
              _ => null,
            },
            beams: _beams(e),
            fingering: fingering,
          ));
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

/// Dynamics marks and hairpin ends in a `<direction>` (see dynamics.dart).
void _directionDynamics(XmlElement direction, int tick, int staffOffset, _SrcMeasure sm) {
  final staff = (int.tryParse(direction.getElement('staff')?.innerText.trim() ?? '1') ?? 1) - 1 + staffOffset;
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

List<int> playbackOrder(List<({bool forward, bool backward, int times, List<int>? endings})> m) {
  final order = <int>[];
  final taken = <int, int>{};
  var i = 0, repeatStart = 0, pass = 1;
  var jumped = false;
  while (i < m.length && order.length < m.length * 8) {
    final cur = m[i];
    if (cur.forward && !jumped) {
      repeatStart = i;
      pass = 1;
    }
    jumped = false;
    if (cur.endings != null && !cur.endings!.contains(pass)) {
      i++;
      continue;
    }
    order.add(i);
    if (cur.endings == null && pass > 1 && i > 0 && m[i - 1].endings != null && !_insideRepeat(m, i)) {
      // Left the last volta section: later repeats start here. (A "1st time
      // only" bar inside a repeat is followed by more of the same repeat.)
      repeatStart = i;
      pass = 1;
    }
    if (cur.backward) {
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
    i++;
  }
  return order;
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
  var fifths = 0, beats = 4, beatType = 4;
  var clefs = [Clef.treble, staffCount == 1 ? Clef.treble : Clef.bass];
  bool? minor;
  for (final m in src) {
    fifths = m.fifths ?? fifths;
    beats = m.beats ?? beats;
    beatType = m.beatType ?? beatType;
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
  ]);

  final measures = <Measure>[];
  final notes = <ScoreNote>[];
  final rests = <ScoreRest>[];
  final tempos = <TempoChange>[];
  final clefChanges = <ClefChange>[];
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
      ));
    }
    for (final (tick, h) in m.harmonies) {
      if (chords.any((c) => c.tick == start + tick)) continue; // one per moment (e.g. written on both staves)
      chords.add(ChordSymbol(
          tick: start + tick, measure: index, root: h.root, suffix: h.suffix, intervals: h.intervals, bass: h.bass));
    }
    for (final r in m.rests) {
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
  final open = <int, ScoreNote>{}; // midi -> note waiting for its continuation
  for (final n in notes) {
    if (n.tieStop) {
      final from = open.remove(n.midi);
      if (from != null && (n.onset - from.end).abs() <= 10) n.tiedFrom = from;
    }
    if (n.tieStart) open[n.midi] = n;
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
      final current = state[n.staff][n.pitch.diatonic] ?? key[n.pitch.step];
      if (n.tieStop && n.tiedFrom != null) {
        state[n.staff][n.pitch.diatonic] = n.pitch.alter;
        continue;
      }
      if (n.pitch.alter != current) n.accidental = accidentalForAlter(n.pitch.alter);
      state[n.staff][n.pitch.diatonic] = n.pitch.alter;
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
    final hi = notes.map((n) => n.pitch.diatonic).reduce((a, b) => a > b ? a : b);
    final lo = notes.map((n) => n.pitch.diatonic).reduce((a, b) => a < b ? a : b);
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
