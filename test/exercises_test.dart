import 'package:flutter_test/flutter_test.dart';
import 'package:piano_learn/exercises/exercises.dart';
import 'package:piano_learn/exercises/keys.dart';
import 'package:piano_learn/exercises/score_builder.dart';
import 'package:piano_learn/exercises/sight_reading.dart';
import 'package:piano_learn/score/fingering.dart';
import 'package:piano_learn/score/score.dart';

void expectWellFormed(Score s, String label) {
  expect(s.staffCount, 2, reason: label);
  expect(s.notes, isNotEmpty, reason: label);
  for (final m in s.measures) {
    expect(m.length, m.fullBarTicks, reason: '$label bar ${m.number}');
  }
  for (final n in s.notes) {
    expect(n.midi, inInclusiveRange(21, 108), reason: label);
    if (n.fingering != null) expect(n.fingering, inInclusiveRange(1, 5), reason: label);
  }
  // Each staff's notes and rests fill every bar exactly.
  for (var staff = 0; staff < 2; staff++) {
    for (final m in s.measures) {
      final onsets = <int, int>{};
      for (final n in s.notes.where((n) => n.staff == staff && n.measure == m.index)) {
        onsets[n.onset] = n.duration;
      }
      for (final r in s.rests.where((r) => r.staff == staff && r.measure == m.index)) {
        onsets[r.onset] = r.duration;
      }
      expect(onsets.values.fold(0, (a, b) => a + b), m.length, reason: '$label staff $staff bar ${m.number}');
    }
  }
  // The hands never need the same key at the same time.
  for (final r in s.notes.where((n) => n.staff == 0)) {
    for (final l in s.notes.where((n) => n.staff == 1 && n.onset < r.end && r.onset < n.end)) {
      expect(r.midi, isNot(l.midi), reason: '$label: both hands on ${r.pitch} at ${r.onset}');
    }
  }
  suggestFingering(s); // must not throw
}

void main() {
  test('C major scale: right notes, standard fingering', () {
    final s = const ExerciseSpec(kind: ExerciseKind.scale, key: MusicKey(0, 0, 0), hands: HandChoice.right).build();
    final rh = s.notes.where((n) => n.staff == 0).toList();
    expect(rh.map((n) => n.midi), [60, 62, 64, 65, 67, 69, 71, 72, 71, 69, 67, 65, 64, 62, 60]);
    expect(rh.map((n) => n.fingering), [1, 2, 3, 1, 2, 3, 4, 5, 4, 3, 2, 1, 3, 2, 1]);
    expect(s.notes.where((n) => n.staff == 1), isEmpty);
    expect(s.measures.length, 2);
  });

  test('two-octave left-hand fingering crosses over in the middle', () {
    final s = const ExerciseSpec(kind: ExerciseKind.scale, key: MusicKey(0, 0, 0), hands: HandChoice.left, octaves: 2).build();
    final lh = s.notes.where((n) => n.staff == 1).take(15).map((n) => n.fingering).toList();
    expect(lh, [5, 4, 3, 2, 1, 3, 2, 1, 4, 3, 2, 1, 3, 2, 1]);
  });

  test('two-octave B♭ minor right hand puts 4 on the middle tonic', () {
    final s = ExerciseSpec(kind: ExerciseKind.scale, key: MusicKey.byId('Bb-minor')!, hands: HandChoice.right, octaves: 2).build();
    expect(s.notes.take(15).map((n) => n.fingering), [4, 1, 2, 3, 1, 2, 3, 4, 1, 2, 3, 1, 2, 3, 4]);
  });

  test('C♯ melodic minor: thumb on E and B♯ going up, natural-minor fingering coming down', () {
    final s = ExerciseSpec(kind: ExerciseKind.scale, key: MusicKey.byId('C#-minor')!, hands: HandChoice.right, minorForm: MinorForm.melodic).build();
    expect(s.notes.map((n) => n.fingering), [2, 3, 1, 2, 3, 4, 1, 3, 2, 1, 3, 2, 1, 4, 3]);
  });

  test('arpeggios: written fingering in every key, standard patterns', () {
    for (final key in MusicKey.all) {
      for (final octaves in [1, 2]) {
        final s = ExerciseSpec(kind: ExerciseKind.arpeggio, key: key, octaves: octaves).build();
        expect(s.notes.where((n) => n.tiedFrom == null && n.fingering == null), isEmpty, reason: '$key $octaves');
      }
    }
    List<int?> fingers(String key, HandChoice hand, int octaves, int staff) => ExerciseSpec(
            kind: ExerciseKind.arpeggio, key: MusicKey.byId(key)!, hands: hand, octaves: octaves)
        .build()
        .notes
        .where((n) => n.staff == staff)
        .map((n) => n.fingering)
        .toList();
    expect(fingers('D-major', HandChoice.left, 1, 1), [5, 3, 2, 1, 2, 3, 5]);
    expect(fingers('Eb-major', HandChoice.right, 2, 0), [2, 1, 2, 4, 1, 2, 4, 2, 1, 4, 2, 1, 2]);
    expect(fingers('Bb-major', HandChoice.left, 1, 1), [3, 2, 1, 3, 1, 2, 3]);
    expect(fingers('Bb-minor', HandChoice.right, 1, 0), [2, 3, 1, 2, 1, 3, 2]);
  });

  test('chromatic left hand keeps 2 on a starting E', () {
    final s = ExerciseSpec(kind: ExerciseKind.chromatic, key: MusicKey.byId('E-major')!, hands: HandChoice.left).build();
    expect(s.notes.take(3).map((n) => n.fingering), [2, 1, 3]);
  });

  test('minor forms raise the right notes', () {
    final a = MusicKey.byId('A-minor')!;
    List<int> up(MinorForm f) => ExerciseSpec(kind: ExerciseKind.scale, key: a, hands: HandChoice.right, minorForm: f)
        .build().notes.map((n) => n.midi % 12).toList();
    expect(up(MinorForm.natural).take(8), [9, 11, 0, 2, 4, 5, 7, 9]);
    expect(up(MinorForm.harmonic).take(8), [9, 11, 0, 2, 4, 5, 8, 9]);
    final melodic = up(MinorForm.melodic);
    expect(melodic.take(8), [9, 11, 0, 2, 4, 6, 8, 9]);
    expect(melodic.skip(8).take(2), [7, 5]); // natural on the way down
  });

  test('every exercise builds in every key', () {
    for (final kind in ExerciseKind.values) {
      for (final key in MusicKey.all) {
        for (final hands in HandChoice.values) {
          for (final octaves in [1, 2]) {
            for (final form in MinorForm.values) {
              final spec = ExerciseSpec(kind: kind, key: key, hands: hands, octaves: octaves, minorForm: form);
              expectWellFormed(spec.build(), spec.title);
            }
          }
        }
      }
    }
  });

  test('ids are distinct for distinct choices and ignore choices that don\'t apply', () {
    final c = MusicKey.major.first;
    expect(ExerciseSpec(kind: ExerciseKind.scale, key: c, octaves: 1).id, isNot(ExerciseSpec(kind: ExerciseKind.scale, key: c, octaves: 2).id));
    expect(ExerciseSpec(kind: ExerciseKind.cadence, key: c, hands: HandChoice.left).id,
        ExerciseSpec(kind: ExerciseKind.cadence, key: c, hands: HandChoice.right).id);
  });

  test('ids parse back to what made them', () {
    for (final kind in ExerciseKind.values) {
      for (final key in MusicKey.all) {
        for (final form in MinorForm.values) {
          final spec = ExerciseSpec(kind: kind, key: key, hands: HandChoice.left, octaves: 2, minorForm: form);
          expect(ExerciseSpec.tryParse(spec.id)?.id, spec.id);
        }
      }
    }
    expect(SightReadingSpec.parseId(SightReadingSpec.idFor(MusicKey.minorKeys[3], 4)), (MusicKey.minorKeys[3], 4));
    expect(ExerciseSpec.tryParse('sight:C-major:L1'), isNull);
    expect(SightReadingSpec.parseId('scale:C-major:both:1oct'), isNull);
  });

  test('sight reading: well formed, repeatable, ends on the tonic', () {
    for (final key in MusicKey.all) {
      for (var level = 1; level <= 5; level++) {
        for (var seed = 0; seed < 12; seed++) {
          final spec = SightReadingSpec(key: key, level: level, seed: seed);
          final s = spec.build();
          final label = '${key.name} L$level #$seed';
          expectWellFormed(s, label);
          expect(s.measures.length, 8, reason: label);
          final rh = s.notes.where((n) => n.staff == 0).toList();
          expect(rh.last.midi % 12, key.tonicPitchClass, reason: label);
          if (level == 1) {
            expect(s.notes.where((n) => n.staff == 1), isEmpty, reason: label);
            expect(rh.map((n) => n.midi).reduce((a, b) => a > b ? a : b) - rh.first.midi, lessThanOrEqualTo(7), reason: label);
          } else {
            expect(s.notes.where((n) => n.staff == 1), isNotEmpty, reason: label);
          }
          final again = spec.build();
          expect(again.notes.map((n) => (n.midi, n.onset)), s.notes.map((n) => (n.midi, n.onset)), reason: label);
        }
      }
    }
  });

  test('score builder ties notes across barlines', () {
    final b = ScoreBuilder(title: 't', key: MusicKey.major.first)
      ..upper.add(Ev.note(const Pitch(0, 0, 4), half * 3))
      ..lower.add(const Ev.rest(quarter));
    final s = b.build();
    expect(s.measures.length, 2);
    final c = s.notes.where((n) => n.staff == 0).toList();
    expect(c.length, 2);
    expect(c[1].tiedFrom, c[0]);
    expect(c[1].playable, isFalse);
  });
}
