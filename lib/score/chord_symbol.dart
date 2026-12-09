/// Chord symbols ("G", "Am7", "D/F♯") from MusicXML `<harmony>` elements:
/// what to print above the staff, and which pitch classes belong to the chord
/// (for chord-voicing practice, where any voicing of the chord counts).
library;

import 'package:xml/xml.dart';

import 'score.dart' show Pitch;

/// One chord symbol, timed like a note (repeats unrolled).
class ChordSymbol {
  ChordSymbol({
    required this.tick,
    required this.measure,
    required this.root,
    required this.suffix,
    required this.intervals,
    this.bass,
  });

  final int tick; // ticks from the start of the (unrolled) piece
  final int measure; // index into Score.measures

  /// Root as a pitch (octave unused); null for "N.C." (no chord).
  final Pitch? root;

  /// Quality as printed after the root: "", "m7", "sus", "maj7", "2".
  final String suffix;

  /// Semitones above the root that belong to the chord (0 = root), 0..11.
  final Set<int> intervals;

  /// Slash bass ("/F♯"), if any.
  final Pitch? bass;

  bool get noChord => root == null;

  int get rootClass => (root!.midi % 12 + 12) % 12;
  int? get bassClass => bass == null ? null : (bass!.midi % 12 + 12) % 12;

  /// Pitch classes (0 = C) of every note the chord allows, slash bass included.
  late final Set<int> pitchClasses = noChord
      ? const {}
      : {for (final i in intervals) (rootClass + i) % 12, ?bassClass};

  bool contains(int midi) => pitchClasses.contains(midi % 12);

  /// Distinct chord tones that make it "played": two (or all of a smaller
  /// chord), one of them the root or the written bass.
  bool satisfiedBy(Iterable<int> midis) {
    if (noChord) return true;
    final pcs = {for (final m in midis) if (contains(m)) m % 12};
    final need = pitchClasses.length < 2 ? pitchClasses.length : 2;
    return pcs.length >= need && (pcs.contains(rootClass) || (bassClass != null && pcs.contains(bassClass)));
  }

  /// Text as printed, e.g. "F♯m7/C♯".
  String get label => noChord ? 'N.C.' : '${root!.name}$suffix${bass == null ? '' : '/${bass!.name}'}';

  @override
  String toString() => label;
}

/// A parsed `<harmony>` before it's placed in time.
typedef HarmonyData = ({Pitch? root, String suffix, Set<int> intervals, Pitch? bass});

/// Reads a MusicXML `<harmony>` element. Null if it has nothing we can use
/// (roman numerals, function names, or hidden with print-object="no").
HarmonyData? parseHarmony(XmlElement h) {
  if (h.getAttribute('print-object') == 'no') return null;
  final kindEl = h.getElement('kind');
  final kind = kindEl?.innerText.trim() ?? 'major';
  final text = kindEl?.getAttribute('text');
  if (kind == 'none') return (root: null, suffix: '', intervals: const <int>{}, bass: null);

  Pitch? note(String parent, String step, String alter) {
    final p = h.getElement(parent);
    final s = Pitch.stepFromLetter(p?.getElement(step)?.innerText.trim() ?? '');
    if (p == null || s < 0) return null;
    final a = (double.tryParse(p.getElement(alter)?.innerText.trim() ?? '0') ?? 0).round();
    return Pitch(s, a, 4);
  }

  final root = note('root', 'root-step', 'root-alter');
  if (root == null) return null;
  final bass = note('bass', 'bass-step', 'bass-alter');

  final degrees = [
    for (final d in h.findElements('degree'))
      (
        value: int.tryParse(d.getElement('degree-value')?.innerText.trim() ?? '') ?? 0,
        alter: (double.tryParse(d.getElement('degree-alter')?.innerText.trim() ?? '0') ?? 0).round(),
        type: d.getElement('degree-type')?.innerText.trim() ?? 'add',
        shown: d.getAttribute('print-object') != 'no',
      ),
  ].where((d) => d.value > 0).toList();

  var intervals = {...(_kindIntervals[kind] ?? const {0, 4, 7})};
  for (final d in degrees) {
    final semis = (_degreeSemitones(d.value) + d.alter) % 12;
    switch (d.type) {
      case 'subtract':
        intervals.removeWhere((i) => _degreeOf(i, d.value));
      case 'alter':
        intervals.removeWhere((i) => _degreeOf(i, d.value));
        intervals.add(semis);
      default:
        intervals.add(semis);
    }
  }
  // Lead sheets often write only "major"/"minor" and put the real quality in
  // the text ("7", "sus", "2"): trust the text when the kind says so little.
  final vague = (kind == 'major' || kind == 'minor' || !_kindIntervals.containsKey(kind)) && degrees.isEmpty;
  if (vague && text != null && text.trim().isNotEmpty) {
    final fromText = parseChordQuality(text);
    if (fromText != null) intervals = fromText;
  }

  final suffix = text != null
      ? prettyQuality(text)
      : (_kindSuffix[kind] ?? '') +
          degrees.where((d) => d.shown).map((d) {
            final acc = d.alter > 0 ? '♯' * d.alter : '♭' * -d.alter;
            return switch (d.type) { 'subtract' => 'no${d.value}', 'alter' => '$acc${d.value}', _ => 'add$acc${d.value}' };
          }).join();
  return (root: root, suffix: suffix, intervals: intervals, bass: bass);
}

/// Major-scale degree (1..13) to semitones above the root.
int _degreeSemitones(int degree) => const [0, 2, 4, 5, 7, 9, 11][(degree - 1) % 7];

/// Whether [interval] is some version of scale [degree] (e.g. ♭5, 5, ♯5).
bool _degreeOf(int interval, int degree) {
  final base = _degreeSemitones(degree);
  final d = (interval - base) % 12;
  return d == 0 || d == 1 || d == 11;
}

const _kindIntervals = <String, Set<int>>{
  'major': {0, 4, 7},
  'minor': {0, 3, 7},
  'augmented': {0, 4, 8},
  'diminished': {0, 3, 6},
  'dominant': {0, 4, 7, 10},
  'major-seventh': {0, 4, 7, 11},
  'minor-seventh': {0, 3, 7, 10},
  'diminished-seventh': {0, 3, 6, 9},
  'augmented-seventh': {0, 4, 8, 10},
  'half-diminished': {0, 3, 6, 10},
  'major-minor': {0, 3, 7, 11},
  'major-sixth': {0, 4, 7, 9},
  'minor-sixth': {0, 3, 7, 9},
  'dominant-ninth': {0, 4, 7, 10, 2},
  'major-ninth': {0, 4, 7, 11, 2},
  'minor-ninth': {0, 3, 7, 10, 2},
  'dominant-11th': {0, 4, 7, 10, 2, 5},
  'major-11th': {0, 4, 7, 11, 2, 5},
  'minor-11th': {0, 3, 7, 10, 2, 5},
  'dominant-13th': {0, 4, 7, 10, 2, 9},
  'major-13th': {0, 4, 7, 11, 2, 9},
  'minor-13th': {0, 3, 7, 10, 2, 9},
  'suspended-second': {0, 2, 7},
  'suspended-fourth': {0, 5, 7},
  'power': {0, 7},
  'pedal': {0},
  'Neapolitan': {0, 4, 7},
  'Italian': {0, 4, 10},
  'French': {0, 4, 6, 10},
  'German': {0, 4, 7, 10},
  'Tristan': {0, 3, 6, 10},
};

const _kindSuffix = <String, String>{
  'minor': 'm',
  'augmented': '+',
  'diminished': '°',
  'dominant': '7',
  'major-seventh': 'maj7',
  'minor-seventh': 'm7',
  'diminished-seventh': '°7',
  'augmented-seventh': '+7',
  'half-diminished': 'ø7',
  'major-minor': 'm(maj7)',
  'major-sixth': '6',
  'minor-sixth': 'm6',
  'dominant-ninth': '9',
  'major-ninth': 'maj9',
  'minor-ninth': 'm9',
  'dominant-11th': '11',
  'major-11th': 'maj11',
  'minor-11th': 'm11',
  'dominant-13th': '13',
  'major-13th': 'maj13',
  'minor-13th': 'm13',
  'suspended-second': 'sus2',
  'suspended-fourth': 'sus4',
  'power': '5',
  'pedal': ' ped.',
};

/// "b9" -> "♭9", "#11" -> "♯11" (only next to a digit, so "sus" etc. stay).
String prettyQuality(String q) =>
    q.trim().replaceAllMapped(RegExp(r'([b#])(?=\d)'), (m) => m[1] == 'b' ? '♭' : '♯');

/// Intervals of a chord quality written as text, as on a lead sheet: "",
/// "m", "7", "maj7", "m7b5", "sus", "sus2", "2", "(4)", "add9", "6", "dim7",
/// "°", "ø", "+", "5", "no3", "m11", "7sus"... Null if it can't be read.
///
/// Ambiguous worship-chart shorthand is read generously: "2" (D2) allows
/// both the 2nd and the 3rd, as players voice it either way.
Set<int>? parseChordQuality(String text) {
  var q = text
      .replaceAllMapped(RegExp(r'\(([b#♭♯]?\d+)\)'), (m) => 'add${m[1]}') // "(4)" adds a 4th
      .replaceAll(RegExp(r'[\s()\[\],]'), '').replaceAll('♭', 'b').replaceAll('♯', '#');
  final out = <int>{0};
  var third = 4, fifth = 7;
  int? seventh;
  final extra = <int>{};
  var noThird = false, noFifth = false;

  Match? take(String pattern) {
    final m = RegExp(pattern).matchAsPrefix(q);
    if (m != null) q = q.substring(m.end);
    return m;
  }

  // Triad quality.
  if (take(r'(maj|ma|M|Δ|△)(?=7|9|11|13)') != null) {
    seventh = 11; // "maj7", "M9": major seventh, the digits follow below
  } else if (take(r'(ø|m7b5|-7b5|min7b5)') != null) {
    third = 3;
    fifth = 6;
    seventh = 10;
  } else if (take(r'(dim|°|o(?=7|$))') != null) {
    third = 3;
    fifth = 6;
    if (take('7') != null) seventh = 9;
  } else if (take(r'(min|mi|m|-)(?!aj)') != null) {
    third = 3;
    if (take(r'(maj|ma|M|Δ)7') != null) seventh = 11; // m(maj7)
  } else if (take(r'(aug|\+)') != null) {
    fifth = 8;
  }

  // Seventh and extensions: 9, 11 and 13 imply the seventh below them.
  final ext = take(r'(13|11|9|7|6/9|69|6|5|4|2)');
  switch (ext?[1]) {
    case '7':
      seventh ??= 10;
    case '9':
      seventh ??= 10;
      extra.add(2);
    case '11':
      seventh ??= 10;
      extra.addAll({2, 5});
    case '13':
      seventh ??= 10;
      extra.addAll({2, 9});
    case '6':
      extra.add(9);
    case '6/9' || '69':
      extra.addAll({9, 2});
    case '5':
      noThird = true; // power chord
    case '4':
      third = 5; // "D4" = Dsus4
    case '2':
      extra.add(2); // "D2": the 2nd, with or without the 3rd
  }

  // Suspensions, additions, alterations and omissions, in any order.
  while (q.isNotEmpty) {
    Match? m;
    if (take('sus2') != null) {
      third = 2;
    } else if (take('sus4?') != null) {
      third = 5;
    } else if ((m = take(r'(b|#|-)5')) != null) {
      fifth = m![1] == '#' ? 8 : 6;
    } else if ((m = take(r'(add|\+)?(b|#)?(2|4|6|9|11|13)')) != null) {
      final acc = m![2] == 'b' ? -1 : (m[2] == '#' ? 1 : 0);
      extra.add((_degreeSemitones(int.parse(m[3]!)) + acc) % 12);
    } else if (take('(no|omit)3') != null) {
      noThird = true;
    } else if (take('(no|omit)5') != null) {
      noFifth = true;
    } else if (take('alt') != null) {
      extra.addAll({1, 3, 6, 8});
      seventh ??= 10;
    } else if (take('7') != null) {
      seventh ??= 10; // "sus7"
    } else {
      return null;
    }
  }

  if (!noThird) out.add(third);
  if (!noFifth) out.add(fifth);
  if (seventh != null) out.add(seventh);
  out.addAll(extra);
  return out;
}
