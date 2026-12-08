import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/library/song_library.dart';
import 'package:piano_learn/library/song_query.dart';

SongEntry song(
  String title, {
  String? composer,
  String key = 'C major',
  int difficulty = 1,
  int measures = 8,
  bool bundled = false,
  bool favourite = false,
  double? best,
  int plays = 0,
  DateTime? lastPlayed,
  DateTime? added,
  bool hidden = false,
  List<String> builtIn = const [],
  Set<String>? categories,
}) =>
    SongEntry(
      id: title,
      title: title,
      composer: composer,
      keyName: key,
      difficulty: difficulty,
      measures: measures,
      path: '',
      bundled: bundled,
      added: added ?? DateTime(2026),
      builtInCategories: builtIn,
      best: best,
      favourite: favourite,
      plays: plays,
      lastPlayed: lastPlayed,
      hidden: hidden,
      categories: categories,
    );

List<String> titles(Iterable<SongEntry> songs) => songs.map((s) => s.title).toList();

void main() {
  final elise = song('Für Elise',
      composer: 'Ludwig van Beethoven', key: 'A minor', difficulty: 3, bundled: true, builtIn: ['Classical']);
  final ode = song('Ode to Joy',
      composer: 'Beethoven', difficulty: 1, bundled: true, favourite: true, best: 0.95, plays: 4, builtIn: ['Classical']);
  final twinkle = song('Twinkle Twinkle', difficulty: 1, best: 0.5, plays: 1, lastPlayed: DateTime(2026, 5), measures: 12);
  final nocturne = song('Nocturne', composer: 'Chopin', key: 'E♭ major', difficulty: 5, added: DateTime(2026, 12));
  final all = [elise, ode, twinkle, nocturne];
  List<String> browse(SongFilter f, [SongSort sort = SongSort.title, bool descending = false]) =>
      titles(browseSongs(all, f, sort, descending: descending));

  test('folding strips accents and spells out sharps and flats', () {
    expect(foldForSearch('Für Dvořák, Chopin ß Œ'), 'fur dvorak, chopin ss oe');
    expect(foldForSearch('F♯ minor, E♭ major'), 'f# minor, eb major');
    expect(foldForSearch('Ernő Dohnányi'), 'erno dohnanyi');
    expect(foldForSearch('Für Elise'), 'fur elise'); // decomposed ü
  });

  test('search ignores accents and case, every word must match, and covers key and category', () {
    expect(browse(const SongFilter(query: 'fur ELISE')), ['Für Elise']);
    expect(browse(const SongFilter(query: 'beethoven')), ['Für Elise', 'Ode to Joy']);
    expect(browse(const SongFilter(query: 'beethoven minor')), ['Für Elise']);
    expect(browse(const SongFilter(query: 'eb major')), ['Nocturne']);
    expect(browse(const SongFilter(query: 'classical joy')), ['Ode to Joy']);
    expect(browse(const SongFilter(query: '   ')).length, 4);
  });

  test('filters combine', () {
    expect(browse(const SongFilter(favouritesOnly: true)), ['Ode to Joy']);
    expect(browse(const SongFilter(difficulties: {3, 5})), ['Für Elise', 'Nocturne']);
    expect(browse(const SongFilter(progress: SongProgress.notPlayed)), ['Für Elise', 'Nocturne']);
    expect(browse(const SongFilter(progress: SongProgress.learning)), ['Twinkle Twinkle']);
    expect(browse(const SongFilter(progress: SongProgress.mastered)), ['Ode to Joy']);
    expect(browse(const SongFilter(difficulties: {1}, scope: SongScope.imports)), ['Twinkle Twinkle']);
  });

  test('scopes: hidden songs only in the hidden scope; categories mix catalogue and own', () {
    final scales = song('Scales', hidden: true, categories: {'Warm-ups'});
    final arpeggios = song('Arpeggios', categories: {'Warm-ups', 'Classical'});
    final songs = [...all, scales, arpeggios];
    List<String> inScope(SongScope scope, [String? category]) =>
        titles(browseSongs(songs, const SongFilter().inScope(scope, category), SongSort.title));
    expect(inScope(SongScope.all), isNot(contains('Scales')));
    expect(inScope(SongScope.hidden), ['Scales']);
    expect(inScope(SongScope.imports), ['Arpeggios', 'Nocturne', 'Twinkle Twinkle']);
    expect(inScope(SongScope.category, 'Warm-ups'), ['Arpeggios']);
    expect(inScope(SongScope.category, 'Classical'), ['Arpeggios', 'Für Elise', 'Ode to Joy']);
    // Changing scope keeps search and filters; clearing keeps the scope.
    final f = const SongFilter(query: 'a', favouritesOnly: true).inScope(SongScope.category, 'Daily');
    expect([f.query, f.favouritesOnly, f.category], ['a', true, 'Daily']);
    expect(f.copyWith(progress: SongProgress.mastered).category, 'Daily');
    expect([f.cleared().query, f.cleared().hasFilters, f.cleared().category], ['', false, 'Daily']);
    expect(f.inScope(SongScope.all).category, isNull);
  });

  test('toggleDifficulty adds and removes', () {
    final f = const SongFilter().toggleDifficulty(2).toggleDifficulty(4);
    expect(f.difficulties, {2, 4});
    expect(f.toggleDifficulty(2).difficulties, {4});
    expect(f.hasFilters, isTrue);
    expect(const SongFilter(query: 'x').hasFilters, isFalse);
  });

  test('sorts either way, with missing values last and title as tie-break', () {
    const f = SongFilter();
    expect(browse(f, SongSort.difficulty), ['Ode to Joy', 'Twinkle Twinkle', 'Für Elise', 'Nocturne']);
    expect(browse(f, SongSort.difficulty, true), ['Nocturne', 'Für Elise', 'Ode to Joy', 'Twinkle Twinkle']);
    expect(browse(f, SongSort.composer), ['Ode to Joy', 'Nocturne', 'Für Elise', 'Twinkle Twinkle']);
    expect(browse(f, SongSort.composer, true), ['Für Elise', 'Nocturne', 'Ode to Joy', 'Twinkle Twinkle']);
    expect(browse(f, SongSort.best, true), ['Ode to Joy', 'Twinkle Twinkle', 'Für Elise', 'Nocturne']);
    expect(browse(f, SongSort.lastPlayed, true).first, 'Twinkle Twinkle');
    expect(browse(f, SongSort.added, true).first, 'Nocturne');
    expect(browse(f, SongSort.length, true).first, 'Twinkle Twinkle');
    expect(browse(f, SongSort.category).take(2), ['Für Elise', 'Ode to Joy']);
    expect(browse(f, SongSort.key), ['Für Elise', 'Ode to Joy', 'Twinkle Twinkle', 'Nocturne']);
  });

  test('json round-trips user data, keeps catalogue and own categories apart, and reads older entries', () {
    final tagged = song('X', hidden: true, categories: {'Daily'}, builtIn: ['Hymns'], plays: 1, lastPlayed: DateTime(2026, 5));
    final back = SongEntry.fromJson(Map<String, dynamic>.from(tagged.toJson()));
    expect([back.hidden, back.categories, back.builtInCategories, back.plays, back.lastPlayed],
        [true, {'Daily'}, ['Hymns'], 1, DateTime(2026, 5)]);
    // An index written before favourites, history and own categories existed.
    final old = Map<String, dynamic>.from(tagged.toJson())
      ..remove('plays')
      ..remove('lastPlayed')
      ..remove('favourite')
      ..remove('hidden')
      ..remove('userCategories');
    final legacy = SongEntry.fromJson(old);
    expect([legacy.plays, legacy.lastPlayed, legacy.favourite, legacy.hidden, legacy.categories, legacy.builtInCategories],
        [0, null, false, false, <String>{}, ['Hymns']]);
  });

  test('a refreshed catalogue entry keeps the user data of the old one', () {
    final fresh = song('Ode to Joy', builtIn: ['Classical']).keepUserState(song('Ode to Joy',
        favourite: true, best: 0.8, plays: 2, lastPlayed: DateTime(2026, 6), hidden: true, categories: {'Daily'}));
    expect([fresh.favourite, fresh.best, fresh.plays, fresh.lastPlayed, fresh.hidden, fresh.categories],
        [true, 0.8, 2, DateTime(2026, 6), true, {'Daily'}]);
    expect(song('New').keepUserState(null).plays, 0);
  });
}
