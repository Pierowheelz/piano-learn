/// Dynamics marks (p, mf, sfz...) and hairpins (crescendo / diminuendo
/// wedges), in playback ticks like the rest of the score model.
library;

/// A written dynamic such as `p`, `mf` or `sfz`.
class DynamicMark {
  const DynamicMark({required this.tick, required this.staff, required this.text, this.below = true});

  final int tick;
  final int staff; // the staff the mark is attached to
  final String text; // as written: 'p', 'mf', 'sfz', 'fp'...
  final bool below; // placed below its staff (between the staves for the right hand)

  /// Loudness after this mark on an ordinal scale (pp -4, p -2, mp -1, mf 1,
  /// f 2, ff 4...), or null for a one-note accent like `sf` that doesn't set a
  /// new level. Only the order matters: it's compared with the level before.
  int? get level => dynamicLevel(text);

  /// A one-note accent (sf, sfz, fz, rf...): louder than its neighbours.
  bool get accent => isAccent(text);
}

/// A crescendo or diminuendo hairpin from [start] to [end] (ticks).
class Hairpin {
  const Hairpin({required this.start, required this.end, required this.staff, required this.crescendo, this.below = true});
  final int start, end, staff;
  final bool crescendo; // false = diminuendo
  final bool below;
}

/// See [DynamicMark.level].
int? dynamicLevel(String text) {
  final t = text.trim();
  // fp / sfp / sfpp: loud attack, then the soft level that follows.
  final afterAccent = RegExp(r'^(?:s?f|rf)(p+)$').firstMatch(t);
  if (afterAccent != null) return -2 * afterAccent.group(1)!.length;
  if (RegExp(r'^p+$').hasMatch(t)) return -2 * t.length;
  if (RegExp(r'^f+$').hasMatch(t)) return 2 * t.length;
  return switch (t) {
    'mp' => -1,
    'mf' => 1,
    'pf' => 2,
    _ => null,
  };
}

/// sf, sfz, sffz, fz, rf, rfz: an accent on one note or chord.
/// (fp and sfp set a level instead: see [dynamicLevel].)
bool isAccent(String text) => RegExp(r'^(?:sf+z?|f+z|rf+z?)$').hasMatch(text.trim());

/// MusicXML `<dynamics>` child element names this app draws and judges.
const dynamicElementNames = {
  'p', 'pp', 'ppp', 'pppp', 'ppppp', 'pppppp', //
  'f', 'ff', 'fff', 'ffff', 'fffff', 'ffffff',
  'mp', 'mf', 'sf', 'sfp', 'sfpp', 'fp', 'rf', 'rfz', 'sfz', 'sffz', 'fz', 'pf', 'sfzp',
};
