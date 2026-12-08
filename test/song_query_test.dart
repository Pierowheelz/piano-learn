import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/library/song_library.dart';
import 'package:piano_learn/library/song_query.dart';

SongEntry song(
  String title, {
  String? composer,
  String key = 'C major',
  int difficulty = 1,
  bool bundled = false,
  bool favourite = false,
  double? best,
  int plays = 0,
  DateTime? lastPlayed,
  DateTime? added,
  bool hidden = false,
  Set<String>? categories,
}) =>
    SongEntry(
      id: title,
      title: title,
      composer: composer,
      keyName: key,
      difficulty: difficulty,
      measures: 8,
      path: '',
      bundled: bundled,
      added: added ?? DateTime(2026),
      best: best,
      favourite: favourite,
      plays: plays,
      lastPlayed: lastPlayed,
      hidden: hidden,
      categories: categories,
    );

List<String> titles(Iterable<SongEntry> songs) => songs.map((s) => s.title).toList();

void main() {
  final elise = song('Für Elise', composer: 'Ludwig van Beethoven', key: 'A minor', difficulty: 3, bundled: true);
  final ode = song('Ode to Joy', composer: 'Beethoven', difficulty: 1, bundled: true, favourite: true, best: 0.95, plays: 4);
  final twinkle = song('Twinkle Twinkle', difficulty: 1, best: 0.5, plays: 1, lastPlayed: DateTime(2026, 5));
  final nocturne = song('Nocturne', composer: 'Chopin', key: 'E♭ major', difficulty: 5, added: DateTime(2026, 12));
  final all = [elise, ode, twinkle, nocturne];

  test('folding strips accents and spells out sharps and flats', () {
    expect(foldForSearch('Für Dvořák, Chopin ß Œ'), 'fur dvorak, chopin ss oe');
    expect(foldForSearch('F♯ minor, E♭ major'), 'f# minor, eb major');
    expect(foldForSearch('Ernő Dohnányi'), 'erno dohnanyi');
    expect(foldForSearch('Fu\u0308r Elise'), 'fur elise'); // decomposed ü
  });

  test('search ignores accents and case, and every word must match', () {
    expect(titles(browseSongs(all, const SongFilter(query: 'fur ELISE'), SongSort.title)), ['Für Elise']);
    expect(titles(browseSongs(all, const SongFilter(query: 'beethoven'), SongSort.title)), ['Für Elise', 'Ode to Joy']);
    expect(titles(browseSongs(all, const SongFilter(query: 'beethoven minor'), SongSort.title)), ['Für Elise']);
    expect(titles(browseSongs(all, const SongFilter(query: 'eb major'), SongSort.title)), ['Nocturne']);
    expect(browseSongs(all, const SongFilter(query: '   '), SongSort.title).length, 4);
  });

  test('filters combine', () {
    expect(titles(browseSongs(all, const SongFilter(favouritesOnly: true), SongSort.title)), ['Ode to Joy']);
    expect(titles(browseSongs(all, const SongFilter(difficulties: {3, 5}), SongSort.title)), ['Für Elise', 'Nocturne']);
    expect(titles(browseSongs(all, const SongFilter(source: SongSource.imported), SongSort.title)),
        ['Nocturne', 'Twinkle Twinkle']);
    expect(titles(browseSongs(all, const SongFilter(progress: SongProgress.notPlayed), SongSort.title)),
        ['Für Elise', 'Nocturne']);
    expect(titles(browseSongs(all, const SongFilter(progress: SongProgress.learning), SongSort.title)),
        ['Twinkle Twinkle']);
    expect(titles(browseSongs(all, const SongFilter(progress: SongProgress.mastered), SongSort.title)), ['Ode to Joy']);
    expect(
        browseSongs(all, const SongFilter(difficulties: {1}, source: SongSource.samples), SongSort.title).single, ode);
  });

  test('hidden songs only show in the hidden view; categories narrow like folders', () {
    final hiddenSong = song('Scales', hidden: true, categories: {'Warm-ups'});
    final warmUp = song('Arpeggios', categories: {'Warm-ups', 'Daily'});
    final songs = [...all, hiddenSong, warmUp];
    expect(titles(browseSongs(songs, const SongFilter(), SongSort.title)), isNot(contains('Scales')));
    expect(titles(browseSongs(songs, const SongFilter(hiddenOnly: true), SongSort.title)), ['Scales']);
    expect(titles(browseSongs(songs, const SongFilter(category: 'Warm-ups'), SongSort.title)), ['Arpeggios']);
    expect(titles(browseSongs(songs, const SongFilter(category: 'Warm-ups', hiddenOnly: true), SongSort.title)),
        ['Scales']);
    // Changing other filters keeps the category; clearing filters keeps search and category.
    const f = SongFilter(query: 'a', category: 'Daily', favouritesOnly: true, hiddenOnly: true);
    expect(f.copyWith(progress: SongProgress.mastered).category, 'Daily');
    expect([f.cleared().query, f.cleared().category, f.cleared().hasFilters], ['a', 'Daily', false]);
    expect(f.withCategory(null).category, isNull);
  });

  test('toggleDifficulty adds and removes', () {
    final f = const SongFilter().toggleDifficulty(2).toggleDifficulty(4);
    expect(f.difficulties, {2, 4});
    expect(f.toggleDifficulty(2).difficulties, {4});
    expect(f.hasFilters, isTrue);
    expect(const SongFilter(query: 'x').hasFilters, isFalse);
  });

  test('sorts, with missing values last and title as tie-break', () {
    expect(titles(browseSongs(all, const SongFilter(), SongSort.difficulty)),
        ['Ode to Joy', 'Twinkle Twinkle', 'Für Elise', 'Nocturne']);
    expect(titles(browseSongs(all, const SongFilter(), SongSort.composer)),
        ['Beethoven', 'Chopin', 'Ludwig van Beethoven', null].map((c) => all.firstWhere((s) => s.composer == c).title));
    expect(titles(browseSongs(all, const SongFilter(), SongSort.best)),
        ['Ode to Joy', 'Twinkle Twinkle', 'Für Elise', 'Nocturne']);
    expect(titles(browseSongs(all, const SongFilter(), SongSort.recentlyPlayed)).first, 'Twinkle Twinkle');
    expect(titles(browseSongs(all, const SongFilter(), SongSort.recentlyAdded)).first, 'Nocturne');
  });

  test('json round-trips new fields and reads old entries', () {
    final j = twinkle.toJson();
    final back = SongEntry.fromJson(Map<String, dynamic>.from(j));
    expect([back.plays, back.lastPlayed, back.best, back.favourite], [1, DateTime(2026, 5), 0.5, false]);
    final old = Map<String, dynamic>.from(j)..remove('plays')..remove('lastPlayed')..remove('favourite');
    final legacy = SongEntry.fromJson(old);
    expect([legacy.plays, legacy.lastPlayed, legacy.favourite, legacy.hidden, legacy.categories],
        [0, null, false, false, <String>{}]);
    final tagged = SongEntry.fromJson(
        Map<String, dynamic>.from(song('X', hidden: true, categories: {'Daily'}).toJson()));
    expect([tagged.hidden, tagged.categories], [true, {'Daily'}]);
  });
}
