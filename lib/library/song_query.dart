import 'song_library.dart';

/// Accuracy at which a song counts as mastered.
const masteredAccuracy = 0.9;

enum SongSort {
  difficulty('Easiest first'),
  title('Title A–Z'),
  composer('Composer'),
  recentlyPlayed('Recently played'),
  recentlyAdded('Recently added'),
  best('Best score');

  const SongSort(this.label);
  final String label;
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

enum SongSource {
  all('Any source'),
  samples('Samples'),
  imported('My imports');

  const SongSource(this.label);
  final String label;

  bool matches(SongEntry s) => switch (this) {
    all => true,
    samples => s.bundled,
    imported => !s.bundled,
  };
}

/// What the library browser is currently showing.
class SongFilter {
  const SongFilter({
    this.query = '',
    this.favouritesOnly = false,
    this.difficulties = const {},
    this.progress = SongProgress.any,
    this.source = SongSource.all,
    this.hiddenOnly = false,
    this.category,
  });

  final String query;
  final bool favouritesOnly;
  final Set<int> difficulties; // empty = any
  final SongProgress progress;
  final SongSource source;
  final bool hiddenOnly; // show only hidden songs (otherwise hidden songs are left out)
  final String? category; // null = every category

  /// True when a filter chip narrows the list (search text and category don't count).
  bool get hasFilters =>
      favouritesOnly ||
      difficulties.isNotEmpty ||
      progress != SongProgress.any ||
      source != SongSource.all ||
      hiddenOnly;

  SongFilter copyWith({
    String? query,
    bool? favouritesOnly,
    Set<int>? difficulties,
    SongProgress? progress,
    SongSource? source,
    bool? hiddenOnly,
  }) => SongFilter(
    query: query ?? this.query,
    favouritesOnly: favouritesOnly ?? this.favouritesOnly,
    difficulties: difficulties ?? this.difficulties,
    progress: progress ?? this.progress,
    source: source ?? this.source,
    hiddenOnly: hiddenOnly ?? this.hiddenOnly,
    category: category,
  );

  SongFilter withCategory(String? category) => SongFilter(
    query: query,
    favouritesOnly: favouritesOnly,
    difficulties: difficulties,
    progress: progress,
    source: source,
    hiddenOnly: hiddenOnly,
    category: category,
  );

  /// Clears the filter chips, keeping the search text and category.
  SongFilter cleared() => SongFilter(query: query, category: category);

  SongFilter toggleDifficulty(int d) =>
      copyWith(difficulties: difficulties.contains(d) ? ({...difficulties}..remove(d)) : {...difficulties, d});

  bool matches(SongEntry s) {
    if (s.hidden != hiddenOnly) return false;
    if (category != null && !s.categories.contains(category)) return false;
    if (favouritesOnly && !s.favourite) return false;
    if (difficulties.isNotEmpty && !difficulties.contains(s.difficulty)) return false;
    if (!progress.matches(s) || !source.matches(s)) return false;
    final words = foldForSearch(query).split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    if (words.isEmpty) return true;
    final haystack = foldForSearch('${s.title} ${s.composer ?? ''} ${s.keyName}');
    return words.every(haystack.contains);
  }
}

/// Filters and sorts [songs] for display.
List<SongEntry> browseSongs(Iterable<SongEntry> songs, SongFilter filter, SongSort sort) {
  int byTitle(SongEntry a, SongEntry b) => foldForSearch(a.title).compareTo(foldForSearch(b.title));
  // Songs missing the sort value go last, whichever way the sort runs.
  int nullsLast(Comparable<Object?>? a, Comparable<Object?>? b, {bool descending = false}) {
    if (a == null || b == null) return a == null ? (b == null ? 0 : 1) : -1;
    return descending ? b.compareTo(a) : a.compareTo(b);
  }

  final compare = switch (sort) {
    SongSort.difficulty => (SongEntry a, SongEntry b) => a.difficulty.compareTo(b.difficulty),
    SongSort.title => (SongEntry a, SongEntry b) => 0,
    SongSort.composer => (SongEntry a, SongEntry b) => nullsLast(
      a.composer == null ? null : foldForSearch(a.composer!),
      b.composer == null ? null : foldForSearch(b.composer!),
    ),
    SongSort.recentlyPlayed => (SongEntry a, SongEntry b) => nullsLast(a.lastPlayed, b.lastPlayed, descending: true),
    SongSort.recentlyAdded => (SongEntry a, SongEntry b) => b.added.compareTo(a.added),
    SongSort.best => (SongEntry a, SongEntry b) => nullsLast(a.best, b.best, descending: true),
  };
  return songs.where(filter.matches).toList()..sort((a, b) {
    final c = compare(a, b);
    return c != 0 ? c : byTitle(a, b);
  });
}

/// Plain replacement → the characters it stands for.
const _foldGroups = {
  'a': 'àáâãäåāăą', 'c': 'çćč', 'd': 'ď', 'e': 'èéêëēěę', 'i': 'ìíîïīı', 'l': 'ł', 'n': 'ñńň', 'o': 'òóôõöøōő', //
  'r': 'ř', 's': 'šśş', 'g': 'ğ', 't': 'ť', 'u': 'ùúûüūůű', 'y': 'ýÿ', 'z': 'žźż', 'ss': 'ß', 'ae': 'æ', 'oe': 'œ',
  '#': '♯', 'b': '♭',
};
final _fold = {
  for (final MapEntry(:key, :value) in _foldGroups.entries)
    for (final ch in value.split('')) ch: key,
};

/// Lower-cases and strips accents so "fur elise" finds "Für Elise" and "eb" finds "E♭ major".
/// Combining accents (U+0300–U+036F) are dropped too, for text stored decomposed.
String foldForSearch(String s) =>
    s.toLowerCase().replaceAll(RegExp('[\u0300-\u036f]'), '').split('').map((ch) => _fold[ch] ?? ch).join();
