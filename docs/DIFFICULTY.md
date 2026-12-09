# Difficulty levels

Every song has a difficulty from 1 to 5. Bundled songs are graded by hand against the rubric below and the grade
is stored as `"difficulty"` in the folder's `catalogue.json`; `tool/build_catalogue.dart` copies it into
`index.json`. Songs you import (and bundled songs with no hand grade) get an estimate from the measured features
(`estimateDifficulty` in `lib/score/difficulty.dart`), fitted to the hand grades.

Grade **the file, not the title.** An "easy piano" Für Elise and the full piece are different songs; a nursery
rhyme reharmonised with jazz chords is not a beginner piece. Judge at the marked tempo (files without a tempo
mark play at 100 bpm).

## Measuring

```
dart run tool/difficulty_features.dart assets/catalogue/public          # one row per song
dart run tool/difficulty_features.dart --show assets/catalogue/public/fur_elise.musicxml   # plus the notes, bar by bar
```

Columns: `hand` the catalogue grade, `est` the estimate, `secs` playing time, `ops`/`peak` attacks per second
over the piece / in the busiest tenth of bars, `rFast`/`lFast` seconds between a hand's quickest notes (only 10%
are quicker), `lShare` share of notes in the left hand, `tog` share of beats where both hands play, `indep` share
of beats where both hands play *different* rhythms, `rChord`/`lChord` most notes at once, `rBig`/`lBig` share of a hand's
attacks with 3+ notes, `span` widest chord in semitones, `rLeap`/`lLeap` share of moves wider than a fifth, `leap8` moves
wider than an octave, `rShift`/`lShift` hand-position changes per 10 attacks, `dot`/`tup`/`sync`/`16th` share of
notes that are dotted / in tuplets / syncopated / sixteenths or shorter, `fifths` key signature, `ook` share of
notes outside the key.

## The levels

A song sits at the level of its **hardest sustained demand**: one awkward bar doesn't lift a grade, a texture
that runs through the piece does. When a song meets most of one level and a little of the next, use the lower.

| | 1 Beginner | 2 Elementary | 3 Late elementary | 4 Intermediate | 5 Advanced |
|---|---|---|---|---|---|
| **Hands** | Melody in one hand; the other rests, or plays single notes or holds a simple chord, mostly on the beat | Melody plus a simple accompaniment: single bass notes, intervals or block chords that change at most every beat | The hands move in different rhythms: broken-chord or Alberti bass, waltz bass, two independent lines, or four-part hymn harmony | Melody and accompaniment within one hand, flowing arpeggios across the hands, stride or wide waltz bass | Several layers at once at speed; full concert textures |
| **Positions and leaps** | Stays in one five-finger position (or two) | A few moves between phrases, up to an octave | Regular shifts; leaps up to an octave | Frequent leaps beyond an octave, crossing hands | Big leaps at speed |
| **Chords** | None, or one per bar | Up to three notes, slow changes | Three to four notes, changing every beat | Full chords, octaves, spans of a ninth or more | Fast chords and octave passages |
| **Rhythm** | Whole, half, quarter, a few pairs of eighths | Eighths, dotted quarter + eighth, ties, light syncopation | Dotted eighth + sixteenth, steady syncopation, triplets, sixteenths at a slow tempo | Sixteenth runs at a moderate tempo, mixed triplets and duplets, heavy syncopation | Fast runs (8+ notes a second in one hand for bars at a time), cross-rhythms |
| **Key and accidentals** | Up to one sharp or flat, almost none in the music | Up to two sharps or flats, a few accidentals | Up to four, regular accidentals | Any key, chromatic passages | Any key, dense chromaticism |
| **Length** | Up to about a minute | Up to about two to three minutes | Any; long songs that repeat a few patterns are not harder | Long pieces with contrasting sections | — |

### Rulings

Cases the table leaves open, settled while grading the catalogue:

- **Speed** is how close together a hand's quickest notes are (`rFast`/`lFast`, `peak`), not the bpm: a tune
  written in half notes at 240 bpm is not fast. Roughly, a hand busy at under 5 notes a second is level 3 at most
  on speed, 5–8 a second is 4, and 8+ for bars at a time is 5. With many tempo marks, judge the main tempo.
- **Repeating figures** count for less than their speed suggests: a broken chord held in one position bar after
  bar (Prelude in C) is easier than a run of the same speed that moves.
- **Slow broken-chord bass** in quarter notes is level 2 (Silent Night); continuous eighths are 3.
- **Four-part hymn settings** (two voices in each hand) are 3, even slow ones in which the hands move together:
  each hand has an interval to shape on every beat. With full three- and four-note chords, frequent shifts or
  four or more sharps/flats they are 4 (Hark the Herald, What Child Is This).
- **Octaves** in a plain rhythm don't by themselves make a song 4; octaves at speed do.
- **Notated layers played with the pedal** (a melody over a held chord in one hand, slow) are not real
  within-hand independence; chords wider than a hand are taken as rolled or split between the hands.
- **One-bar flourishes** (a glissando-like sweep, a single run) don't set the grade.
- **Key alone** raises a grade by one at most: a plain tune in five sharps is 3, not 4.
- **Length** doesn't raise a grade on its own; a long song is graded by its hardest sustained passage.

### Church lead sheets

These share one generated left hand: a close-position block chord around C3 on each chord change, once a bar
or every half bar. It never sets the grade, so the melody does: the shortest plain tunes are 1; hymns and
worship songs in straight eighths with light syncopation are 2; sustained sixteenth-level or tied syncopation,
fast anticipations (120 bpm and up), dotted rhythms in 6/8, or a plain tune in five sharps/flats are 3; heavy
syncopation in four or more sharps/flats is 4.

## Anchors

These songs define the levels; compare a new song with them.

- **1:** Frère Jacques, Twinkle Twinkle Little Star, Ode to Joy, Good King Wenceslas, Minecraft
- **2:** Amazing Grace (easy), Silent Night, Swing Low Sweet Chariot, O Come All Ye Faithful, And Can It Be (church
  lead sheet)
- **3:** Minuet in G, Für Elise (this file is the opening section, 17 bars), Canon in D (easy), Prelude in C, Wet
  Hands, hymns in four parts (And Can It Be, public), most worship lead sheets
- **4:** Air on the G String, Gymnopédie No. 1, The Entertainer, Moonlight Sonata (1st mvt), Mary Had a Little Lamb
  (this file is a borrowed-chords reharmonisation, not the nursery tune), Rondo alla Turca (this file is the
  simplified theme)
- **5:** Sonata K. 545, Maple Leaf Rag, Jesu Joy of Man's Desiring, In the Hall of the Mountain King

## Grading a new bundled song

1. Run the tool with `--show` on it and compare with the anchors and the rulings above.
2. Add `"difficulty": <1-5>` to its entry in the folder's `catalogue.json`.
3. Rebuild: `dart run tool/build_catalogue.dart assets/catalogue/public assets/catalogue/church assets/catalogue/soundtracks`.
   A song without a hand grade gets the estimate; `test/difficulty_test.dart` fails until every song has one.

## The estimate for imported songs

`estimateDifficulty` is a least-squares fit to the 203 hand grades (December 2026) over eight features:
position shifts, right-hand chords, left-hand chords (negative: the lead sheets' block chords), syncopation,
key signature, sixteenths, the busiest bars' attacks per second and hand independence, rounded; plus a rule
that a short plain piece (under 80 s, no syncopation, sixteenths, tuplets or right-hand chords, at most two
sharps/flats, little independence, one position) is level 1, which the straight line alone never reaches.

Against the hand grades it matches **134 of 203 songs exactly (66%) and 202 within one level (99.5%)**; the old
formula matched 89 (44%) and 183 (90%). Left out one song at a time, the fit still matches 65% exactly, so it is
not memorising the catalogue. It is weakest at telling 1 from 2 (13 level-2 songs come out as 1) and 2 from 3,
which is also where the hand grades are least certain. The worst miss is Chopin's Prelude in E minor (graded 4,
estimated 2): slow repeated left-hand chords whose difficulty is voicing and pedalling, which the notes don't
show. `test/difficulty_test.dart` checks the agreement stays above 60% exact and 97% within one.

If you change the estimate, bump `SongLibrary.difficultyVersion` so imported songs are re-rated once on the next
launch (bundled songs always take their grade from `index.json`).
