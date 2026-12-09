import '../score/score.dart';
import 'keys.dart';
import 'score_builder.dart';

/// Which hand(s) an exercise is written for.
enum HandChoice {
  right('Right hand'),
  left('Left hand'),
  both('Hands together');

  const HandChoice(this.label);
  final String label;
}

/// Which form of the minor scale to play (ignored for major keys).
enum MinorForm {
  natural('Natural'),
  harmonic('Harmonic'),
  melodic('Melodic');

  const MinorForm(this.label);
  final String label;
}

/// The kinds of technical exercise, with what can be chosen for each.
enum ExerciseKind {
  scale('Scale', 'Up and down, with standard fingering', group: ExerciseGroup.scales, octaves: true, minorForm: true),
  arpeggio('Arpeggio', 'The tonic chord, one note at a time', group: ExerciseGroup.scales, octaves: true),
  contrary('Contrary motion', 'Hands start an octave apart and move away from each other', group: ExerciseGroup.scales, hands: false),
  chromatic('Chromatic scale', 'Every key, black and white, from the tonic', group: ExerciseGroup.scales, octaves: true),
  fiveFinger('Five-finger pattern', 'One finger per key, up and back down', group: ExerciseGroup.warmups),
  hanon('Hanon No. 1', 'The classic finger-independence warm-up over one octave, in any key', group: ExerciseGroup.warmups),
  cadence('Chord cadence', 'I – IV – V – I in close position', group: ExerciseGroup.warmups, hands: false);

  const ExerciseKind(this.label, this.description,
      {required this.group, this.hands = true, this.octaves = false, this.minorForm = false});
  final String label, description;
  final ExerciseGroup group;
  final bool hands; // can be practised hands separately
  final bool octaves; // 1 or 2 octaves
  final bool minorForm; // natural / harmonic / melodic minor
}

enum ExerciseGroup {
  scales('Scales & arpeggios'),
  warmups('Warm-ups');

  const ExerciseGroup(this.label);
  final String label;
}

/// One concrete exercise: a kind plus the choices made for it.
class ExerciseSpec {
  const ExerciseSpec({
    required this.kind,
    required this.key,
    this.hands = HandChoice.both,
    this.octaves = 1,
    this.minorForm = MinorForm.harmonic,
  });

  final ExerciseKind kind;
  final MusicKey key;
  final HandChoice hands;
  final int octaves;
  final MinorForm minorForm;

  HandChoice get _hands => kind.hands ? hands : HandChoice.both;
  int get _octaves => kind.octaves ? octaves : 1;
  bool get _usesMinorForm => kind.minorForm && key.minor;

  /// Stable id for remembering the best score.
  String get id => [
        kind.name,
        key.id,
        _hands.name,
        if (kind.octaves) '${_octaves}oct',
        if (_usesMinorForm) minorForm.name,
      ].join(':');

  /// The spec an [id] was made from, or null if it isn't one.
  static ExerciseSpec? tryParse(String id) {
    final parts = id.split(':');
    if (parts.length < 3) return null;
    final kind = ExerciseKind.values.asNameMap()[parts[0]];
    final key = MusicKey.byId(parts[1]);
    final hands = HandChoice.values.asNameMap()[parts[2]];
    if (kind == null || key == null || hands == null) return null;
    final rest = parts.skip(3);
    final spec = ExerciseSpec(
      kind: kind,
      key: key,
      hands: hands,
      octaves: rest.contains('2oct') ? 2 : 1,
      minorForm: rest.map((p) => MinorForm.values.asNameMap()[p]).nonNulls.firstOrNull ?? MinorForm.harmonic,
    );
    return spec.id == id ? spec : null;
  }

  /// e.g. "D major scale", "A harmonic minor scale", "Chromatic scale from E♭".
  String get title => switch (kind) {
        ExerciseKind.chromatic => 'Chromatic scale from ${key.tonicName}',
        ExerciseKind.hanon => 'Hanon No. 1 in ${key.name}',
        ExerciseKind.cadence => 'Cadence in ${key.name}',
        ExerciseKind.fiveFinger => '${key.name} five-finger pattern',
        ExerciseKind.contrary => '${key.name} scale, contrary motion',
        _ => '${key.tonicName} ${_usesMinorForm ? '${minorForm.label.toLowerCase()} ' : ''}'
            '${key.minor ? 'minor' : 'major'} ${kind.label.toLowerCase()}',
      };

  /// e.g. "Hands together · 2 octaves".
  String get subtitle => [_hands.label, if (kind.octaves) '$_octaves octave${_octaves > 1 ? 's' : ''}'].join(' · ');

  Score build() {
    final b = ScoreBuilder(
      title: title,
      subtitle: subtitle,
      key: kind == ExerciseKind.chromatic ? const MusicKey(0, 0, 0) : key,
      beats: kind == ExerciseKind.hanon ? 2 : 4,
      bpm: switch (kind) { ExerciseKind.hanon => 60, ExerciseKind.cadence => 72, _ => 80 },
    );
    switch (kind) {
      case ExerciseKind.scale:
        _scale(b);
      case ExerciseKind.arpeggio:
        _arpeggio(b);
      case ExerciseKind.contrary:
        _contrary(b);
      case ExerciseKind.chromatic:
        _chromatic(b);
      case ExerciseKind.fiveFinger:
        _fiveFinger(b);
      case ExerciseKind.hanon:
        _hanon(b);
      case ExerciseKind.cadence:
        _cadence(b);
    }
    return b.build();
  }

  bool get _rh => _hands != HandChoice.left;
  bool get _lh => _hands != HandChoice.right;

  // Where each hand sits: the tonic in this MIDI range (keeps ledger lines down).
  int get _rhOctave => key.octaveFrom(_octaves == 2 ? 55 : 60);
  int get _lhOctave => key.octaveFrom(_octaves == 2 ? 36 : 43);

  /// Runs of eighth notes ending on a long note that fills the last bar.
  static List<Ev> _run(ScoreBuilder b, List<Pitch> pitches, List<int?> fingers) {
    final out = <Ev>[];
    for (var i = 0; i < pitches.length; i++) {
      final last = i == pitches.length - 1;
      final used = (i * eighth) % b.barTicks;
      out.add(Ev.note(pitches[i], last ? b.barTicks - used : eighth, i < fingers.length ? fingers[i] : null));
    }
    return out;
  }

  /// Ascending then descending scale pitches from [octave].
  List<Pitch> _scalePitches(int octave) {
    final top = 7 * _octaves;
    final minor = key.minor;
    final up = [
      for (var d = 0; d <= top; d++)
        key.degree(d, octave,
            raiseLeading: minor && (minorForm == MinorForm.harmonic || minorForm == MinorForm.melodic),
            raiseSixth: minor && minorForm == MinorForm.melodic),
    ];
    final down = [
      for (var d = top - 1; d >= 0; d--)
        key.degree(d, octave, raiseLeading: minor && minorForm == MinorForm.harmonic),
    ];
    return [...up, ...down];
  }

  /// Fingers for a scale going up [octaves] octaves and back down.
  static List<int?> _scaleFingers(List<int>? oneOctave, int octaves, {required bool left}) {
    if (oneOctave == null) return const [];
    final f = oneOctave;
    final middle = left ? f[7] : f[0]; // finger on a tonic in the middle of the run
    final top = 7 * octaves;
    final up = [
      for (var i = 0; i <= top; i++) i == 0 ? f[0] : i == top ? f[7] : (i % 7 == 0 ? middle : f[i % 7]),
    ];
    return [...up, ...up.reversed.skip(1)];
  }

  void _scale(ScoreBuilder b) {
    final table = key.minor ? _minorFingers : _majorFingers;
    final fingers = table[key.tonicPitchClass];
    var rh = _scaleFingers(fingers?.$1, _octaves, left: false);
    // F♯ and C♯ melodic minor move the right thumb going up; coming down is the natural minor.
    final melodicUp = key.minor && minorForm == MinorForm.melodic ? _melodicMinorRhUp[key.tonicPitchClass] : null;
    if (melodicUp != null) {
      final top = 7 * _octaves;
      // The top note keeps the descent's finger, so the turn doesn't repeat one.
      rh = [..._scaleFingers(melodicUp, _octaves, left: false).take(top), ...rh.skip(top)];
    }
    if (_rh) b.upper.addAll(_run(b, _scalePitches(_rhOctave), rh));
    if (_lh) b.lower.addAll(_run(b, _scalePitches(_lhOctave), _scaleFingers(fingers?.$2, _octaves, left: true)));
  }

  void _contrary(ScoreBuilder b) {
    final table = key.minor ? _minorFingers : _majorFingers;
    final fingers = table[key.tonicPitchClass];
    final rh = key.octaveFrom(60), lh = key.octaveFrom(48) - 1;
    final raise = key.minor; // harmonic minor
    final up = [for (var d = 0; d <= 7; d++) key.degree(d, rh, raiseLeading: raise)];
    final down = [for (var d = 7; d >= 0; d--) key.degree(d, lh, raiseLeading: raise)];
    final rf = fingers == null ? const <int?>[] : _scaleFingers(fingers.$1, 1, left: false);
    final lf = fingers == null ? const <int?>[] : _scaleFingers(fingers.$2, 1, left: true);
    // LH starts at the top of its octave and goes down: its fingering read backwards.
    b.upper.addAll(_run(b, [...up, ...up.reversed.skip(1)], rf));
    b.lower.addAll(_run(b, [...down, ...down.reversed.skip(1)], [...lf.skip(7), ...lf.skip(1).take(7)]));
  }

  void _arpeggio(ScoreBuilder b) {
    final top = 3 * _octaves;
    List<Pitch> pitches(int octave) {
      final up = [for (var i = 0; i <= top; i++) key.degree((i ~/ 3) * 7 + const [0, 2, 4][i % 3], octave)];
      return [...up, ...up.reversed.skip(1)];
    }

    final (rh2, lh2) = (key.minor ? _minorArpeggio : _majorArpeggio)[key.tonicPitchClass]!;
    // One octave: the right hand keeps its top finger, the left hand its bottom one.
    final rh = _octaves == 2 ? rh2 : [...rh2.take(3), rh2.last];
    final lh = _octaves == 2 ? lh2 : [lh2.first, ...lh2.skip(4)];
    if (_rh) b.upper.addAll(_run(b, pitches(_rhOctave), [...rh, ...rh.reversed.skip(1)]));
    if (_lh) b.lower.addAll(_run(b, pitches(_lhOctave), [...lh, ...lh.reversed.skip(1)]));
  }

  void _chromatic(ScoreBuilder b) {
    final start = key.tonicPitchClass;
    // Sharps going up, flats coming down.
    const sharps = [(0, 0), (0, 1), (1, 0), (1, 1), (2, 0), (3, 0), (3, 1), (4, 0), (4, 1), (5, 0), (5, 1), (6, 0)];
    const flats = [(0, 0), (1, -1), (1, 0), (2, -1), (2, 0), (3, 0), (4, -1), (4, 0), (5, -1), (5, 0), (6, -1), (6, 0)];
    List<Pitch> pitches(int baseMidi) {
      final n = 12 * _octaves;
      Pitch at(int i, List<(int, int)> spelling) {
        final midi = baseMidi + i;
        final (step, alter) = spelling[midi % 12];
        return Pitch(step, alter, midi ~/ 12 - 1);
      }

      return [for (var i = 0; i <= n; i++) at(i, sharps), for (var i = n - 1; i >= 0; i--) at(i, flats)];
    }

    // Black keys 3, white keys 1; 2 where two white keys sit together
    // (RH: F and C, LH: E and B).
    List<int> fingers(List<Pitch> ps, {required bool left}) => [
          for (final (i, p) in ps.indexed)
            p.alter != 0
                ? 3
                : (left ? (p.midi % 12 == 4 || p.midi % 12 == 11) : (p.midi % 12 == 5 || p.midi % 12 == 0))
                    ? (!left && (i == 0 || i == ps.length - 1) ? 1 : 2)
                    : 1,
        ];

    final rhBase = (_octaves == 2 ? 55 : 60) + (start - (_octaves == 2 ? 55 : 60)) % 12;
    final lhBase = rhBase - (_octaves == 2 ? 24 : 12);
    if (_rh) {
      final ps = pitches(rhBase);
      b.upper.addAll(_run(b, ps, fingers(ps, left: false)));
    }
    if (_lh) {
      final ps = pitches(lhBase);
      b.lower.addAll(_run(b, ps, fingers(ps, left: true)));
    }
  }

  void _fiveFinger(ScoreBuilder b) {
    const degrees = [0, 1, 2, 3, 4, 3, 2, 1, 0];
    List<Ev> line(int octave, int Function(int degree) finger) => [
          for (final (i, d) in degrees.indexed) Ev.note(key.degree(d, octave), i == degrees.length - 1 ? whole : quarter, finger(d)),
        ];
    if (_rh) b.upper.addAll(line(key.octaveFrom(60), (d) => d + 1));
    if (_lh) b.lower.addAll(line(key.octaveFrom(48), (d) => 5 - d));
  }

  void _hanon(ScoreBuilder b) {
    const upShape = [0, 2, 3, 4, 5, 4, 3, 2], downShape = [0, -2, -3, -4, -5, -4, -3, -2];
    const rhUp = [1, 2, 3, 4, 5, 4, 3, 2], lhUp = [5, 4, 3, 2, 1, 2, 3, 4];
    List<Ev> line(int octave, {required bool left}) => [
          for (var k = 0; k < 7; k++)
            for (final (i, d) in upShape.indexed) Ev.note(key.degree(k + d, octave), sixteenth, (left ? lhUp : rhUp)[i]),
          // Like the original, the descent starts on the top note just reached.
          for (var j = 0; j < 8; j++)
            for (final (i, d) in downShape.indexed)
              Ev.note(key.degree(11 - j + d, octave), sixteenth, (left ? rhUp : lhUp)[i]),
          Ev.note(key.degree(0, octave), half, left ? 5 : 1),
        ];
    if (_rh) b.upper.addAll(line(key.octaveFrom(60), left: false));
    if (_lh) b.lower.addAll(line(key.octaveFrom(48), left: true));
  }

  void _cadence(ScoreBuilder b) {
    final rh = key.octaveFrom(60), lh = key.octaveFrom(43);
    Pitch p(int d, int o) => key.degree(d, o, raiseLeading: key.minor);
    // I, IV (2nd inversion), V (1st inversion), I.
    const chords = [
      ([0, 2, 4], [1, 3, 5], 0),
      ([0, 3, 5], [1, 2, 5], 3),
      ([-1, 1, 4], [1, 2, 5], -3),
      ([0, 2, 4], [1, 3, 5], 0),
    ];
    for (final (i, (degrees, fingers, root)) in chords.indexed) {
      final last = i == chords.length - 1;
      for (var r = 0; r < (last ? 1 : 2); r++) {
        b.upper.add(Ev([for (final d in degrees) p(d, rh)], last ? whole : half, fingers));
        b.lower.add(Ev([p(root - 7, lh), p(root, lh)], last ? whole : half, const [5, 1]));
      }
    }
  }
}

// Standard one-octave fingerings (ascending, 8 notes), keyed by the tonic's
// pitch class: (right hand, left hand).
const Map<int, (List<int>, List<int>)> _majorFingers = {
  0: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // C
  7: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // G
  2: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // D
  9: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // A
  4: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // E
  11: ([1, 2, 3, 1, 2, 3, 4, 5], [4, 3, 2, 1, 4, 3, 2, 1]), // B
  6: ([2, 3, 4, 1, 2, 3, 1, 2], [4, 3, 2, 1, 3, 2, 1, 4]), // F♯
  1: ([2, 3, 1, 2, 3, 4, 1, 2], [3, 2, 1, 4, 3, 2, 1, 3]), // D♭
  8: ([3, 4, 1, 2, 3, 1, 2, 3], [3, 2, 1, 4, 3, 2, 1, 3]), // A♭
  3: ([3, 1, 2, 3, 4, 1, 2, 3], [3, 2, 1, 4, 3, 2, 1, 3]), // E♭
  10: ([4, 1, 2, 3, 1, 2, 3, 4], [3, 2, 1, 4, 3, 2, 1, 3]), // B♭
  5: ([1, 2, 3, 4, 1, 2, 3, 4], [5, 4, 3, 2, 1, 3, 2, 1]), // F
};

// Standard root-position arpeggio fingerings, two octaves ascending (7 notes),
// keyed by the tonic's pitch class: (right hand, left hand). The thumb stays on
// white keys; the left hand uses 3 rather than 4 when the third is a black key
// above a white root (D, A, E, B major).
const Map<int, (List<int>, List<int>)> _majorArpeggio = {
  0: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // C
  7: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // G
  5: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // F
  2: ([1, 2, 3, 1, 2, 3, 5], [5, 3, 2, 1, 3, 2, 1]), // D
  9: ([1, 2, 3, 1, 2, 3, 5], [5, 3, 2, 1, 3, 2, 1]), // A
  4: ([1, 2, 3, 1, 2, 3, 5], [5, 3, 2, 1, 3, 2, 1]), // E
  11: ([1, 2, 3, 1, 2, 3, 5], [5, 3, 2, 1, 3, 2, 1]), // B
  6: ([1, 2, 3, 1, 2, 3, 5], [5, 3, 2, 1, 3, 2, 1]), // F♯ (all black keys)
  1: ([2, 1, 2, 4, 1, 2, 4], [2, 1, 4, 2, 1, 4, 2]), // D♭
  8: ([2, 1, 2, 4, 1, 2, 4], [2, 1, 4, 2, 1, 4, 2]), // A♭
  3: ([2, 1, 2, 4, 1, 2, 4], [2, 1, 4, 2, 1, 4, 2]), // E♭
  10: ([2, 1, 2, 4, 1, 2, 4], [3, 2, 1, 3, 2, 1, 3]), // B♭
};

const Map<int, (List<int>, List<int>)> _minorArpeggio = {
  9: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // A
  4: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // E
  11: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // B
  5: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // F
  0: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // C
  7: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // G
  2: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // D
  3: ([1, 2, 3, 1, 2, 3, 5], [5, 4, 2, 1, 4, 2, 1]), // E♭ (all black keys)
  6: ([2, 1, 2, 4, 1, 2, 4], [2, 1, 4, 2, 1, 4, 2]), // F♯
  1: ([2, 1, 2, 4, 1, 2, 4], [2, 1, 4, 2, 1, 4, 2]), // C♯
  8: ([2, 1, 2, 4, 1, 2, 4], [2, 1, 4, 2, 1, 4, 2]), // G♯
  10: ([2, 3, 1, 2, 3, 1, 2], [3, 2, 1, 3, 2, 1, 3]), // B♭
};

/// Right hand going up the melodic minor, where it differs from [_minorFingers].
const Map<int, List<int>> _melodicMinorRhUp = {
  6: [2, 3, 1, 2, 3, 4, 1, 2], // F♯
  1: [2, 3, 1, 2, 3, 4, 1, 2], // C♯
};

const Map<int, (List<int>, List<int>)> _minorFingers = {
  9: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // A
  4: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // E
  11: ([1, 2, 3, 1, 2, 3, 4, 5], [4, 3, 2, 1, 4, 3, 2, 1]), // B
  6: ([3, 4, 1, 2, 3, 1, 2, 3], [4, 3, 2, 1, 3, 2, 1, 4]), // F♯
  1: ([3, 4, 1, 2, 3, 1, 2, 3], [3, 2, 1, 4, 3, 2, 1, 3]), // C♯
  8: ([3, 4, 1, 2, 3, 1, 2, 3], [3, 2, 1, 3, 2, 1, 4, 3]), // G♯
  3: ([3, 1, 2, 3, 4, 1, 2, 3], [2, 1, 4, 3, 2, 1, 3, 2]), // E♭
  10: ([4, 1, 2, 3, 1, 2, 3, 4], [2, 1, 3, 2, 1, 4, 3, 2]), // B♭
  5: ([1, 2, 3, 4, 1, 2, 3, 4], [5, 4, 3, 2, 1, 3, 2, 1]), // F
  0: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // C
  7: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // G
  2: ([1, 2, 3, 1, 2, 3, 4, 5], [5, 4, 3, 2, 1, 3, 2, 1]), // D
};
