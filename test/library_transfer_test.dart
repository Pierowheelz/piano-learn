import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/exercises/exercise_progress.dart';
import 'package:piano_learn/library/library_transfer.dart';
import 'package:piano_learn/library/song_library.dart';
import 'package:piano_learn/progress/progress_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'progress_test.dart' show run;

/// One device's stores, each in its own temp folder.
class _Device {
  late SongLibrary library;
  late ProgressStore progress;
  late ExerciseProgress exercises;

  static Future<_Device> create() async {
    final dir = await Directory.systemTemp.createTemp('transfer_test');
    addTearDown(() => dir.delete(recursive: true));
    final d = _Device()
      ..library = SongLibrary()
      ..progress = ProgressStore();
    await d.library.load(dir: dir);
    await d.progress.load(dir: dir);
    SharedPreferences.setMockInitialValues({});
    d.exercises = ExerciseProgress(await SharedPreferences.getInstance());
    return d;
  }

  Future<Uint8List> export(Set<TransferPart> parts) =>
      exportLibrary(library: library, progress: progress, exercises: exercises, parts: parts);

  Future<ImportResult> import(Uint8List bytes, [Set<TransferPart>? parts]) {
    final pack = LibraryPack.decode(bytes);
    return importLibrary(pack, parts ?? pack.parts, library: library, progress: progress, exercises: exercises);
  }

  SongEntry song(String id) => library.songs.firstWhere((s) => s.id == id);
}

final _twinkle = File('assets/catalogue/public/twinkle.musicxml').readAsBytesSync();
const _all = {TransferPart.songs, TransferPart.details, TransferPart.history};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a full export moves imported songs, their details and the history to another device', () async {
    final a = await _Device.create();
    final mine = await a.library.import(_twinkle, 'mine.musicxml');
    await a.library.updateDetails(mine, title: 'My Twinkle', composer: 'Me');
    a.library.addCategory('Warm-ups');
    await a.library.setCategories(mine, {'Warm-ups'});
    await a.library.toggleFavourite(mine);
    await a.library.recordResult(mine, 0.9);
    final frere = a.song('cat:public/frere_jacques.mxl');
    await a.library.markPlayed(frere);
    await a.progress.addRun(mine.id, run(minute: 1));
    await a.progress.addRun(frere.id, run(minute: 2));
    a.exercises.recordResult('scale:C', 0.8);

    final b = await _Device.create();
    final result = await b.import(await a.export(_all));
    expect((result.added, result.replaced, result.failed.length), (1, 0, 0));
    final copy = b.song(mine.id);
    expect((copy.title, copy.composer, copy.bundled), ('My Twinkle', 'Me', false));
    expect(await File(copy.path).readAsBytes(), _twinkle);
    expect((copy.favourite, copy.best), (true, 0.9));
    expect(copy.categories, {'Warm-ups'});
    expect(b.library.categories, ['Warm-ups']);
    expect(b.song(frere.id).plays, 1);
    expect(b.progress.runsFor(mine.id), hasLength(1));
    expect(b.progress.runsFor(frere.id), hasLength(1));
    expect(b.exercises['scale:C']?.best, 0.8);

    // Importing the same file again updates the song and adds nothing twice.
    final again = await b.import(await a.export(_all));
    expect((again.added, again.replaced), (0, 1));
    expect(b.library.songs.where((s) => s.id == mine.id), hasLength(1));
    expect(b.progress.runsFor(mine.id), hasLength(1));
    expect(b.song(frere.id).plays, 1);
  });

  test('only the parts chosen are exported, and only those imported', () async {
    final a = await _Device.create();
    final mine = await a.library.import(_twinkle, 'mine.musicxml');
    await a.library.toggleFavourite(mine);
    await a.progress.addRun(mine.id, run());

    final songsOnly = LibraryPack.decode(await a.export({TransferPart.songs}));
    expect(songsOnly.parts, {TransferPart.songs});

    final b = await _Device.create();
    await b.import(await a.export(_all), {TransferPart.songs});
    expect(b.song(mine.id).favourite, isFalse);
    expect(b.progress.runsFor(mine.id), isEmpty);

    // Bringing in a song again later leaves this device's own history alone.
    await b.progress.addRun(mine.id, run(minute: 5));
    await b.library.toggleFavourite(b.song(mine.id));
    await b.import(await a.export({TransferPart.songs}));
    expect(b.song(mine.id).favourite, isTrue);
    expect(b.progress.runsFor(mine.id).single.at.minute, 5);
  });

  test('importing your own backup keeps newer categories and adds no run twice', () async {
    final a = await _Device.create();
    final mine = await a.library.import(_twinkle, 'mine.musicxml');
    a.library.addCategory('Old');
    await a.library.setCategories(mine, {'Old'});
    // Recorded live, so its time has microseconds; the file keeps milliseconds.
    await a.progress.addRun(mine.id, run(at: DateTime(2026, 12, 1, 10, 0, 0, 5, 123)));
    final backup = await a.export({TransferPart.details, TransferPart.history});
    a.library.addCategory('New');
    await a.library.setCategories(mine, {'Old', 'New'});
    await a.import(backup);
    expect(a.song(mine.id).categories, {'Old', 'New'});
    expect(a.progress.runsFor(mine.id), hasLength(1));
  });

  test('song pack songs keep their id, grade and sections; bundled ids are left alone', () async {
    final d = await _Device.create();
    final r = await d.library.addPackSongs([
      PackSong(
        id: 'cat:church/twinkle.musicxml',
        fileName: 'songs/church/twinkle.musicxml',
        bytes: _twinkle,
        title: 'Twinkle (lead sheet)',
        difficulty: 4,
        fixedDifficulty: true,
        categories: ['Church'],
      ),
      PackSong(id: 'cat:public/frere_jacques.mxl', fileName: 'x.musicxml', bytes: _twinkle),
      PackSong(id: 'broken', fileName: 'broken.musicxml', bytes: Uint8List.fromList([1, 2, 3])),
    ]);
    expect((r.added, r.replaced, r.failed.length), (1, 0, 1));
    final s = d.song('cat:church/twinkle.musicxml');
    expect((s.difficulty, s.fixedDifficulty), (4, true));
    expect(s.builtInCategories, ['Church']);
    expect(d.library.catalogueCategories, contains('Church'));
    expect(d.song('cat:public/frere_jacques.mxl').bundled, isTrue);

    // When the estimate changes, imports are re-rated, but not a hand grade.
    final index = File('${File(s.path).parent.path}/library.json');
    await index.writeAsString(jsonEncode({...jsonDecode(await index.readAsString()) as Map, 'difficultyVersion': 1}));
    final reloaded = SongLibrary();
    await reloaded.load(dir: index.parent.parent);
    expect(reloaded.songs.firstWhere((e) => e.id == s.id).difficulty, 4);
  });

  test('a file that is not an export says so', () {
    expect(() => LibraryPack.decode(Uint8List.fromList([1, 2, 3])), throwsFormatException);
  });
}
