/// Timed, playback-ordered score model. Repeats are already unrolled, so
/// measures and notes are in the order they are played.
library;

/// Time unit: ticks. One quarter note = 960 ticks (divisible by 2, 3, 4, 5...).
const int ticksPerQuarter = 960;

enum NoteValue {
  breve(8),
  whole(4),
  half(2),
  quarter(1),
  eighth(0.5),
  sixteenth(0.25),
  thirtySecond(0.125),
  sixtyFourth(0.0625);

  const NoteValue(this.quarters);
  final double quarters;

  /// Number of beams/flags (0 for quarter and longer).
  int get beams => switch (this) {
        eighth => 1,
        sixteenth => 2,
        thirtySecond => 3,
        sixtyFourth => 4,
        _ => 0,
      };

  static NoteValue? fromMusicXml(String type) => switch (type) {
        'breve' => breve,
        'whole' => whole,
        'half' => half,
        'quarter' => quarter,
        'eighth' => eighth,
        '16th' => sixteenth,
        '32nd' => thirtySecond,
        '64th' => sixtyFourth,
        _ => null,
      };

  /// Best guess from a duration in ticks (used when `type` is missing).
  static (NoteValue, int dots) fromTicks(int ticks) {
    for (final v in values) {
      final base = (v.quarters * ticksPerQuarter).round();
      if (ticks == base) return (v, 0);
      if (ticks == base * 3 ~/ 2) return (v, 1);
      if (ticks == base * 7 ~/ 4) return (v, 2);
    }
    for (final v in values) {
      if (ticks >= v.quarters * ticksPerQuarter) return (v, 0);
    }
    return (sixtyFourth, 0);
  }
}

enum Accidental { doubleFlat, flat, natural, sharp, doubleSharp }

Accidental accidentalForAlter(int alter) => switch (alter) {
      <= -2 => Accidental.doubleFlat,
      -1 => Accidental.flat,
      0 => Accidental.natural,
      1 => Accidental.sharp,
      _ => Accidental.doubleSharp,
    };

enum StemDir { up, down }

/// Notation-only marks on a note: articulations, fermatas, ornaments.
enum NoteMark {
  staccato,
  staccatissimo,
  accent,
  strongAccent,
  tenuto,
  fermata,
  fermataBelow,
  trill,
  mordent,
  invertedMordent,
  turn,
  arpeggio,
  tremolo1,
  tremolo2,
  tremolo3,
}

enum BeamType { begin, continued, end, forwardHook, backwardHook }

class Pitch {
  const Pitch(this.step, this.alter, this.octave);

  /// 0 = C ... 6 = B.
  final int step;
  final int alter;
  final int octave;

  static const _semitones = [0, 2, 4, 5, 7, 9, 11];

  int get midi => (octave + 1) * 12 + _semitones[step] + alter;

  /// One per staff line/space; matches notation/pitch.dart (C4 = 35).
  int get diatonic => (octave + 1) * 7 + step;

  /// Letter name with accidentals and no octave, e.g. C♯ or B♭.
  String get name => '${'CDEFGAB'[step]}${alter > 0 ? '♯' * alter : '♭' * -alter}';

  static int stepFromLetter(String l) => 'CDEFGAB'.indexOf(l.toUpperCase());

  @override
  String toString() => '${'CDEFGAB'[step]}${alter > 0 ? '#' * alter : 'b' * -alter}$octave';
}

enum ClefSign { g, f, c }

class Clef {
  const Clef(this.sign, this.line, [this.octaveChange = 0]);
  final ClefSign sign;
  final int line; // staff line the clef sits on, 1 = bottom
  final int octaveChange;

  static const treble = Clef(ClefSign.g, 2);
  static const bass = Clef(ClefSign.f, 4);

  /// Diatonic number of the bottom staff line.
  int get bottomLine {
    final ref = switch (sign) {
      ClefSign.g => const Pitch(4, 0, 4).diatonic, // G4
      ClefSign.f => const Pitch(3, 0, 3).diatonic, // F3
      ClefSign.c => const Pitch(0, 0, 4).diatonic, // C4
    };
    return ref - (line - 1) * 2 + octaveChange * 7;
  }

  @override
  bool operator ==(Object other) =>
      other is Clef && other.sign == sign && other.line == line && other.octaveChange == octaveChange;

  @override
  int get hashCode => Object.hash(sign, line, octaveChange);
}

class ScoreNote {
  ScoreNote({
    required this.id,
    required this.pitch,
    required this.onset,
    required this.duration,
    required this.staff,
    required this.voice,
    required this.value,
    required this.dots,
    required this.measure,
    this.tieStart = false,
    this.tieStop = false,
    this.accidental,
    this.stem,
    this.beams = const [],
    this.fingering,
    this.writtenPitch,
    this.octaveShift = 0,
    this.marks = const {},
  });

  final int id;
  final Pitch pitch;
  final int onset; // ticks from start of (unrolled) piece
  final int duration; // ticks
  final int staff; // 0 = upper, 1 = lower
  final int voice;
  final NoteValue value;
  final int dots;
  final int measure; // index into Score.measures
  final bool tieStart;
  final bool tieStop;
  Accidental? accidental; // displayed accidental, null = none
  StemDir? stem;
  List<BeamType> beams; // index 0 = primary beam
  final int? fingering;

  /// Pitch as written on the staff when it differs from the sounding [pitch]
  /// (under an 8va/8vb line, or in a transposing part).
  final Pitch? writtenPitch;

  /// Octave line over this note: 1 = 8va, 2 = 15ma, -1 = 8vb, -2 = 15mb.
  final int octaveShift;

  /// Articulations and other marks drawn on the note (not scored).
  final Set<NoteMark> marks;

  /// Where the note is drawn; [pitch] is what sounds and what is scored.
  Pitch get written => writtenPitch ?? pitch;

  /// For a tied continuation: the note this one is tied from.
  ScoreNote? tiedFrom;

  int get midi => pitch.midi;

  /// A new key press is expected (tied continuations just keep sounding).
  bool get playable => !tieStop || tiedFrom == null;

  /// First note of the tie chain (itself if not tied from anything).
  ScoreNote get tieRoot {
    var n = this;
    while (n.tiedFrom != null) {
      n = n.tiedFrom!;
    }
    return n;
  }

  int get end => onset + duration;
}

class ScoreRest {
  ScoreRest({
    required this.onset,
    required this.duration,
    required this.staff,
    required this.voice,
    required this.value,
    required this.dots,
    required this.measure,
    this.wholeMeasure = false,
    this.displayStep,
  });

  final int onset, duration, staff, voice, dots, measure;
  final NoteValue value;
  final bool wholeMeasure;
  final int? displayStep; // diatonic position from the file, if given
}

class Measure {
  Measure({
    required this.index,
    required this.number,
    required this.start,
    required this.length,
    required this.beats,
    required this.beatType,
    required this.fifths,
    required this.clefs,
    required this.showTime,
    this.timeSymbol,
  });

  final int index;
  final String number; // label from the file
  final int start; // ticks
  final int length; // ticks
  final int beats, beatType;
  final int fifths; // key signature: + sharps, - flats
  final List<Clef> clefs; // clef per staff at the start of the measure
  final bool showTime; // time signature changes here (or first measure)
  final String? timeSymbol; // 'common' (C) or 'cut' (alla breve), else digits

  int get end => start + length;

  /// Ticks per metronome click (dotted quarter in compound time like 6/8).
  int get beatTicks {
    final unit = ticksPerQuarter * 4 ~/ beatType;
    return (beatType >= 8 && beats % 3 == 0 && beats > 3) ? unit * 3 : unit;
  }

  /// One full bar of this time signature (a pickup bar is shorter than this).
  int get fullBarTicks => beats * ticksPerQuarter * 4 ~/ beatType;

  /// Count-in length: one full bar of this time signature, at least two clicks.
  int get countInTicks => fullBarTicks > beatTicks ? fullBarTicks : 2 * beatTicks;
}

class ClefChange {
  const ClefChange(this.tick, this.staff, this.clef);
  final int tick, staff;
  final Clef clef;
}

/// A grace note, drawn small before the note at [onset]. It has no time of
/// its own, so it is never played or scored.
class GraceNote {
  GraceNote({
    required this.pitch,
    required this.onset,
    required this.order,
    required this.staff,
    required this.voice,
    required this.value,
    required this.measure,
    this.slash = false,
    this.accidental,
    this.writtenPitch,
  });
  final Pitch pitch;
  final int onset; // tick of the note it leads into
  final int order; // 0 = first of the graces before that note (chord notes share it)
  final int staff, voice, measure;
  final NoteValue value;
  final bool slash; // acciaccatura
  final Accidental? accidental; // shown accidental
  final Pitch? writtenPitch;
  Pitch get written => writtenPitch ?? pitch;
}

/// A slur from one note to another (by [ScoreNote.id]).
class Slur {
  const Slur(this.from, this.to, {this.above, this.dashed = false});
  final int from, to;
  final bool? above; // null = decide from the stems
  final bool dashed;
}

/// A tuplet group: notes and rests of one staff and voice from [start] to
/// [end] (onset of the last member).
class Tuplet {
  const Tuplet({
    required this.staff,
    required this.voice,
    required this.start,
    required this.end,
    required this.number,
    required this.measure,
    this.bracket,
    this.showNumber = true,
  });
  final int staff, voice, start, end, number, measure;
  final bool? bracket; // null = only when the notes aren't beamed together
  final bool showNumber;
}

/// Sustain pedal held from [start] to [end] (ticks).
class PedalMark {
  const PedalMark(this.start, this.end, {this.line = true});
  final int start, end;
  final bool line; // bracket line, else "Ped." … "*"
}

enum MarkerKind { segno, coda, text }

/// A navigation mark above the music: a segno or coda sign, or jump text
/// such as "D.C. al Fine" ([atEnd] = drawn at the end of the bar).
class ScoreMarker {
  const ScoreMarker(this.measure, this.kind, {this.text = '', this.atEnd = false});
  final int measure;
  final MarkerKind kind;
  final String text;
  final bool atEnd;
}

class TempoChange {
  const TempoChange(this.tick, this.bpm);
  final int tick;
  final double bpm; // quarter notes per minute
}

class Score {
  Score({
    required this.title,
    required this.composer,
    required this.staffCount,
    required this.measures,
    required this.notes,
    required this.rests,
    required this.tempos,
    required this.clefChanges,
    this.minor = false,
    this.graceNotes = const [],
    this.slurs = const [],
    this.tuplets = const [],
    this.pedals = const [],
    this.markers = const [],
  });

  final String title;
  final String? composer;
  final int staffCount;
  final List<Measure> measures;
  final List<ScoreNote> notes; // sorted by onset, then pitch
  final List<ScoreRest> rests;
  final List<TempoChange> tempos; // sorted, first at tick 0
  final List<ClefChange> clefChanges; // sorted by tick (includes initial clefs)
  final bool minor;
  final List<GraceNote> graceNotes; // drawn only: never played or scored
  final List<Slur> slurs;
  final List<Tuplet> tuplets;
  final List<PedalMark> pedals; // sustain pedal, sorted by start
  final List<ScoreMarker> markers; // segno, coda, D.C./D.S./Fine text

  int get length => measures.isEmpty ? 0 : measures.last.end;

  /// Empty beats before a pickup: the missing start of a short first bar.
  int get pickupGap {
    if (measures.isEmpty) return 0;
    final gap = measures.first.fullBarTicks - measures.first.length;
    return gap > 0 ? gap : 0;
  }

  /// Tick where bar [index]'s beat grid starts (before 0 for a pickup bar).
  int barOrigin(int index) => measures[index].start - (index == 0 ? pickupGap : 0);

  Clef clefAt(int staff, int tick) {
    Clef clef = staff == 0 ? Clef.treble : Clef.bass;
    for (final c in clefChanges) {
      if (c.tick > tick) break;
      if (c.staff == staff) clef = c.clef;
    }
    return clef;
  }

  double tempoAt(int tick) {
    var bpm = tempos.first.bpm;
    for (final t in tempos) {
      if (t.tick > tick) break;
      bpm = t.bpm;
    }
    return bpm;
  }

  int measureAt(int tick) {
    // Binary search: last measure whose start <= tick.
    var lo = 0, hi = measures.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (measures[mid].start <= tick) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// e.g. "E♭ major", "A minor".
  String get keyName {
    final fifths = measures.isEmpty ? 0 : measures.first.fifths;
    const majors = ['C♭', 'G♭', 'D♭', 'A♭', 'E♭', 'B♭', 'F', 'C', 'G', 'D', 'A', 'E', 'B', 'F♯', 'C♯'];
    const minors = ['A♭', 'E♭', 'B♭', 'F', 'C', 'G', 'D', 'A', 'E', 'B', 'F♯', 'C♯', 'G♯', 'D♯', 'A♯'];
    final i = (fifths + 7).clamp(0, 14);
    return minor ? '${minors[i]} minor' : '${majors[i]} major';
  }

  /// Rough 1–5 difficulty from note density, chords, range and accidentals.
  int get difficulty {
    final playable = notes.where((n) => n.playable).toList();
    if (playable.isEmpty || length == 0) return 1;
    final seconds = secondsAt(length.toDouble());
    final onsets = playable.map((n) => n.onset).toSet().length;
    final onsetsPerSecond = onsets / seconds; // how fast things happen
    final chordiness = playable.length / onsets; // avg notes per onset
    final accidentals = playable.where((n) => n.pitch.alter != 0).length / playable.length;
    final fifths = measures.first.fifths.abs();
    final lowerStaff = playable.where((n) => n.staff == 1).length / playable.length;
    final score = 1 +
        (onsetsPerSecond - 1).clamp(0, 10) * 0.6 +
        (chordiness - 1) * 0.5 +
        accidentals * 3 +
        fifths * 0.15 +
        lowerStaff * 0.5;
    return score.round().clamp(1, 5);
  }

  /// Wall-clock seconds at a tick at full tempo, honouring tempo changes.
  double secondsAt(double tick) {
    var seconds = 0.0;
    for (var i = 0; i < tempos.length; i++) {
      final start = tempos[i].tick;
      if (start >= tick) break;
      final end = i + 1 < tempos.length ? tempos[i + 1].tick.toDouble() : tick;
      final segEnd = end < tick ? end : tick;
      seconds += (segEnd - start) / ticksPerQuarter * 60 / tempos[i].bpm;
    }
    return seconds;
  }
}
