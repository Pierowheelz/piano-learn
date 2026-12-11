import 'song_library.dart';

/// Accuracy at which a song counts as mastered.
const masteredAccuracy = 0.9;

/// What to sort by. Each field has a natural first direction: A–Z for text, newest or best first for the rest.
enum SongSort {
  title('Title'),
  composer('Composer'),
  category('Category'),
  key('Key'),
  difficulty('Difficulty'),
  length('Length'),
  best('Best score', descendingFirst: true),
  lastPlayed('Last played', descendingFirst: true),
  added('Date added', descendingFirst: true);

  const SongSort(this.label, {this.descendingFirst = false});
  final String label;
  final bool descendingFirst;
}

enum SongProgress {
  any('Any progress'),
  notPlayed('Not played'),
  learning('Learning'),
  mastered('Mastered');

  const SongProgress(this.label);
  final String label;

  bool matches(SongEntry s) => switch (this) {
    any => true,
    notPlayed => s.plays == 0 && s.best == null,
    learning => (s.plays > 0 || s.best != null) && (s.best ?? 0) < masteredAccuracy,
    mastered => (s.best ?? 0) >= masteredAccuracy,
  };
}

/// The part of the library being browsed (the sidebar selection).
enum SongScope { all, imports, hidden, category }

/// What the library browser is currently showing.
class SongFilter {
  const SongFilter({
    this.query = '',
    this.favouritesOnly = false,
    this.difficulties = const {},
    this.progress = SongProgress.any,
    this.scope = SongScope.all,
    this.category,
  });

  final String query;
  final bool favouritesOnly;
  final Set<int> difficulties; // empty = any
  final SongProgress progress;
  final SongScope scope;
  final String? category; // set when scope is SongScope.category

  /// True when a filter chip narrows the list (search text and scope don't count).
  bool get hasFilters => favouritesOnly || difficulties.isNotEmpty || progress != SongProgress.any;

  SongFilter copyWith({String? query, bool? favouritesOnly, Set<int>? difficulties, SongProgress? progress}) =>
      SongFilter(
        query: query ?? this.query,
        favouritesOnly: favouritesOnly ?? this.favouritesOnly,
        difficulties: difficulties ?? this.difficulties,
        progress: progress ?? this.progress,
        scope: scope,
        category: category,
      );

  /// Switches to another part of the library, keeping search and filters.
  SongFilter inScope(SongScope scope, [String? category]) => SongFilter(
    query: query,
    favouritesOnly: favouritesOnly,
    difficulties: difficulties,
    progress: progress,
    scope: scope,
    category: scope == SongScope.category ? category : null,
  );

  /// Clears search and filter chips, keeping the scope.
  SongFilter cleared() => SongFilter(scope: scope, category: category);

  SongFilter toggleDifficulty(int d) =>
      copyWith(difficulties: difficulties.contains(d) ? ({...difficulties}..remove(d)) : {...difficulties, d});

  /// Whether [s] belongs to the scope, ignoring search and filter chips.
  bool inScopeOf(SongEntry s) => switch (scope) {
    SongScope.all => !s.hidden,
    SongScope.imports => !s.hidden && !s.bundled && s.builtInCategories.isEmpty, // song-pack songs: under their sections
    SongScope.hidden => s.hidden,
    SongScope.category => !s.hidden && s.allCategories.contains(category),
  };

  bool matches(SongEntry s) {
    if (!inScopeOf(s)) return false;
    if (favouritesOnly && !s.favourite) return false;
    if (difficulties.isNotEmpty && !difficulties.contains(s.difficulty)) return false;
    if (!progress.matches(s)) return false;
    final words = foldForSearch(query).split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    if (words.isEmpty) return true;
    final haystack = foldForSearch('${s.title} ${s.composer ?? ''} ${s.keyName} ${s.allCategories.join(' ')}');
    return words.every(haystack.contains);
  }
}

/// Filters and sorts [songs] for display. Songs missing the sort value (never played, no composer…) go last
/// in either direction, and ties fall back to title A–Z.
List<SongEntry> browseSongs(Iterable<SongEntry> songs, SongFilter filter, SongSort sort, {bool descending = false}) {
  Comparable<Object?>? valueOf(SongEntry s) => switch (sort) {
    SongSort.title => foldForSearch(s.title),
    SongSort.composer => s.composer == null ? null : foldForSearch(s.composer!),
    SongSort.category => s.allCategories.isEmpty ? null : s.categoryLabel,
    SongSort.key => s.keyName,
    SongSort.difficulty => s.difficulty,
    SongSort.length => s.measures,
    SongSort.best => s.best,
    SongSort.lastPlayed => s.lastPlayed,
    SongSort.added => s.added,
  };
  final keyed = [for (final s in songs.where(filter.matches)) (song: s, value: valueOf(s), title: foldForSearch(s.title))];
  keyed.sort((a, b) {
    final x = a.value, y = b.value;
    final c = x == null || y == null
        ? (x == null ? (y == null ? 0 : 1) : -1)
        : (descending ? y.compareTo(x) : x.compareTo(y));
    return c != 0 ? c : a.title.compareTo(b.title);
  });
  return [for (final k in keyed) k.song];
}

/// A song shown once in the browser, with its other matching variants tucked under it.
typedef SongGroup = ({SongEntry lead, List<SongEntry> others});

/// Groups variants of the same song in [sorted] (the output of [browseSongs]). Each group sits where its
/// lead sorts, and the others keep their sorted order.
List<SongGroup> groupVariants(List<SongEntry> sorted) {
  final buckets = <String, List<SongEntry>>{};
  for (final s in sorted) {
    buckets.putIfAbsent(variantKey(s.title), () => []).add(s);
  }
  final position = {for (final (i, s) in sorted.indexed) s.id: i};
  final groups = [
    for (final b in buckets.values)
      if (leadOf(b) case final lead) (lead: lead, others: [for (final s in b) if (s != lead) s]),
  ];
  return groups..sort((a, b) => position[a.lead.id]!.compareTo(position[b.lead.id]!));
}

/// The variant that stands for its group: the one played most recently, then a favourite, then the easiest.
SongEntry leadOf(Iterable<SongEntry> variants) => variants.reduce((a, b) {
  final c = switch ((a.lastPlayed, b.lastPlayed)) {
    (null, null) => 0,
    (null, _) => 1,
    (_, null) => -1,
    (final x?, final y?) => y.compareTo(x),
  };
  if (c != 0) return c < 0 ? a : b;
  if (a.favourite != b.favourite) return a.favourite ? a : b;
  if (a.difficulty != b.difficulty) return a.difficulty < b.difficulty ? a : b;
  return a.id.compareTo(b.id) <= 0 ? a : b;
});

/// [song] and the other variants of it in [songs] that aren't hidden.
List<SongEntry> variantsOf(Iterable<SongEntry> songs, SongEntry song) {
  final key = variantKey(song.title);
  return [for (final s in songs) if (s == song || (!s.hidden && variantKey(s.title) == key)) s];
}

/// Tells variants apart: the title's "(…)" subtitle, else where the song came from, plus the key if that
/// still leaves two the same.
String variantLabel(SongEntry s, Iterable<SongEntry> variants) {
  String base(SongEntry e) =>
      variantSubtitle(e.title) ??
      (e.id.startsWith('cat:church/') // the lead sheets in the private song pack
          ? 'Lead sheet'
          : (e.bundled || e.builtInCategories.isNotEmpty ? 'Piano' : 'Imported'));
  final label = base(s);
  return variants.any((v) => v != s && base(v) == label) ? '$label · ${s.keyName}' : label;
}

/// A one-word "(…)" at the end of a title, which [variantKey] drops and [variantLabel] shows.
final _subtitle = RegExp(r'\s*\(\s*([^()\s]+)\s*\)\s*$');
String? variantSubtitle(String title) => _subtitle.firstMatch(title)?.group(1);

/// Songs with the same key are variants of one song: titles match after folding case, accents and punctuation
/// and dropping a one-word "(…)" subtitle (a tune, artist or arrangement name), so "Nothing But The Blood
/// (Plainfield)" pairs with "Nothing but the Blood". Longer subtitles name a different song, as in
/// "Amazing Grace (My Chains Are Gone)", so they stay.
String variantKey(String title) => foldForSearch(title)
    .replaceFirst(_subtitle, '')
    .replaceAll('&', ' and ')
    .replaceAll(RegExp(r"[^\p{L}\p{N}\s]", unicode: true), '')
    .trim()
    .replaceAll(RegExp(r'\s+'), ' ');

/// Plain replacement → the characters it stands for.
const _foldGroups = {
  'a': 'àáâãäåāăą', 'c': 'çćč', 'd': 'ď', 'e': 'èéêëēěę', 'g': 'ğ', 'i': 'ìíîïīı', 'l': 'ł', 'n': 'ñńň', //
  'o': 'òóôõöøōő', 'r': 'ř', 's': 'šśş', 't': 'ť', 'u': 'ùúûüūůű', 'y': 'ýÿ', 'z': 'žźż', //
  'ss': 'ß', 'ae': 'æ', 'oe': 'œ', '#': '♯', 'b': '♭',
};
final _fold = {
  for (final MapEntry(:key, :value) in _foldGroups.entries)
    for (final ch in value.split('')) ch: key,
};

/// Lower-cases and strips accents so "fur elise" finds "Für Elise" and "eb" finds "E♭ major".
/// Combining accents (U+0300–U+036F) are dropped too, for text stored decomposed.
String foldForSearch(String s) =>
    s.toLowerCase().replaceAll(RegExp('[̀-ͯ]'), '').split('').map((ch) => _fold[ch] ?? ch).join();
