import '../score/musicxml_parser.dart' show keyAlterations;
import '../score/score.dart';

/// A major or minor key, spelled the way it's written (e.g. D♭ major, not C♯).
class MusicKey {
  const MusicKey(this.tonicStep, this.tonicAlter, this.fifths, {this.minor = false});

  final int tonicStep; // 0 = C ... 6 = B
  final int tonicAlter;
  final int fifths; // key signature: + sharps, - flats
  final bool minor;

  /// e.g. "E♭ major", "F♯ minor".
  String get name => '${Pitch(tonicStep, tonicAlter, 4).name} ${minor ? 'minor' : 'major'}';

  /// Tonic letter only, e.g. "E♭".
  String get tonicName => Pitch(tonicStep, tonicAlter, 4).name;

  /// Stable id for saving progress, e.g. "Eb-major".
  String get id => '${'CDEFGAB'[tonicStep]}${tonicAlter > 0 ? '#' : tonicAlter < 0 ? 'b' : ''}-${minor ? 'minor' : 'major'}';

  /// Semitone of the tonic within the octave (0 = C).
  int get tonicPitchClass => (const [0, 2, 4, 5, 7, 9, 11][tonicStep] + tonicAlter) % 12;

  /// The pitch [degree] scale steps above the tonic in [octave] (negative goes down).
  /// Minor keys use the natural minor; pass [raiseLeading] for the harmonic minor's
  /// raised 7th, [raiseSixth] for the melodic minor's raised 6th.
  Pitch degree(int degree, int octave, {bool raiseLeading = false, bool raiseSixth = false}) {
    final absStep = tonicStep + degree;
    final step = absStep % 7;
    final oct = octave + (absStep / 7).floor();
    var alter = keyAlterations(fifths)[step];
    final d = degree % 7;
    if (minor && d == 6 && raiseLeading) alter += 1;
    if (minor && d == 5 && raiseSixth) alter += 1;
    return Pitch(step, alter, oct);
  }

  /// The octave that puts the tonic in [low]..[low]+11 (MIDI numbers).
  int octaveFrom(int low) {
    var o = (low ~/ 12) - 1;
    while (degree(0, o).midi < low) {
      o++;
    }
    while (degree(0, o).midi >= low + 12) {
      o--;
    }
    return o;
  }

  static const major = [
    MusicKey(0, 0, 0), // C
    MusicKey(4, 0, 1), // G
    MusicKey(1, 0, 2), // D
    MusicKey(5, 0, 3), // A
    MusicKey(2, 0, 4), // E
    MusicKey(6, 0, 5), // B
    MusicKey(3, 1, 6), // F♯
    MusicKey(1, -1, -5), // D♭
    MusicKey(5, -1, -4), // A♭
    MusicKey(2, -1, -3), // E♭
    MusicKey(6, -1, -2), // B♭
    MusicKey(3, 0, -1), // F
  ];

  static const minorKeys = [
    MusicKey(5, 0, 0, minor: true), // A
    MusicKey(2, 0, 1, minor: true), // E
    MusicKey(6, 0, 2, minor: true), // B
    MusicKey(3, 1, 3, minor: true), // F♯
    MusicKey(0, 1, 4, minor: true), // C♯
    MusicKey(4, 1, 5, minor: true), // G♯
    MusicKey(2, -1, -6, minor: true), // E♭
    MusicKey(6, -1, -5, minor: true), // B♭
    MusicKey(3, 0, -4, minor: true), // F
    MusicKey(0, 0, -3, minor: true), // C
    MusicKey(4, 0, -2, minor: true), // G
    MusicKey(1, 0, -1, minor: true), // D
  ];

  /// All 24 keys: majors round the circle of fifths, then minors.
  static const all = [...major, ...minorKeys];

  static MusicKey? byId(String id) => all.where((k) => k.id == id).firstOrNull;

  @override
  bool operator ==(Object other) => other is MusicKey && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => name;
}
