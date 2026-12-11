# Piano Learn App: Plan

A personal piano-learning app (in the style of Flowkey and Simply Piano). A digital piano connects over MIDI and you play along with scrolling sheet music.

## Decisions

| Topic | Decision |
|---|---|
| Users | Personal use, sideloaded APK. No accounts or backend for now |
| Platforms | Windows laptop (development and testing) and an Android 12+ tablet (daily use). Large screens, landscape and portrait |
| Stack | Flutter (Dart) |
| Piano | Built-in Bluetooth MIDI (also has USB) |
| MIDI transports | USB on both platforms. **Bluetooth MIDI on both platforms** |
| Music | Public-domain index (PDMX / OpenScore / Mutopia) plus your own imported files |
| Sync | None. The tablet is the main device and each device keeps a local library |
| "Own rate" | Wait mode: the cursor waits until you play the correct notes |
| Roadmap extras | Hands-separate practice, progress and stats, fingering and note names |

## Architecture

```
lib/
  main.dart                  App shell, staff page, computer-keyboard test input
  midi/midi_connection.dart  Discovery (USB + BLE), connect, remember, auto-reconnect, range
  midi/midi_out.dart         The app's own notes: to the piano over MIDI, or the tablet synth
  input/keyboard_state.dart  Held keys (any number), sustain pedal (CC64), sustained notes
  notation/                  Grand staff CustomPainter (SMuFL Bravura font), pitch helpers
  ui/connection_panel.dart   Status chip + slide-out connection panel
  ui/keep_screen_on.dart     Wake lock while the practice or free-play screen is open
  ui/practice_settings.dart  "Practice settings" panel on the play page: fingering, feedback switches, latency calibration
  score/                     MusicXML parsing and a timed note model (repeats and jumps unrolled)
  score/chord_symbol.dart    Chord symbols from <harmony>, and which keys count as a voicing
  score/dynamics.dart        Dynamics marks and hairpins
  score/difficulty.dart      Difficulty estimate for imported songs (bundled songs are hand-graded)
  practice/                  Sweep cursor, tempo %, wait mode, scoring, chord practice, loop, metronome
  practice/performance.dart  How each hit was played (velocity, early/late); feeds timing and dynamics feedback
  practice/timing.dart       Early / on time / late maths and the run's timing summary
  practice/dynamics_judge.dart  Judges dynamics marks, hairpins, balance and evenness against your own playing
  practice/feedback_settings.dart  Feedback switches + latency offset (shared prefs)
  exercises/                 Scales, warm-ups and generated sight-reading pieces
  library/                   Local song library, import, bundled catalogue
  progress/                  Run history, per-bar trouble tally, practice time per day (progress.json)
```

**MIDI:** `flutter_midi_command` handles USB (Android MidiManager / Windows WinMM). Its `flutter_midi_command_ble` add-on does Bluetooth MIDI directly over `universal_ble` on both Android and Windows. The app scans, connects (and pairs if the piano requires it) by itself, so there's no OS Settings step. The remembered device is matched by Bluetooth address (or by name for USB), and it reconnects whenever it reappears. The scan runs while the panel is open, or while waiting for a remembered Bluetooth keyboard.

**Notation renderer:** our own engraving: `ScoreLayout` (spacing, line breaks, tick → x) plus `ScorePainter` (Bravura glyphs). Every note can be coloured per practice state, and the cursor is a separate layer.

**Chord symbols:** `<harmony>` elements become timed `ChordSymbol`s on `Score.chords` (repeats and endings unrolled like notes; `<offset>` honoured; `print-object="no"` skipped; borrowed from another part if the piano part has none). The label is the root, the kind's `text` attribute if given (else our abbreviation of the kind plus any `<degree>`s) and the slash bass. Pitch classes come from the kind and degrees, except that a bare "major"/"minor" kind with text ("7", "sus", "2", "(4)", "m7(4)", "°7"…) is read from the text, because the church lead sheets write them that way. Worship shorthand is read generously: "D2" allows both the 2nd and the 3rd; "(4)" adds a 4th. Drawn above the top staff: the layout reserves extra top margin (3 to 8 spaces) when there are chords, and each symbol is lifted over noteheads and up-stems beneath it and pushed right of its neighbour. The count-in number moved to the bottom right so it never covers the playing line.

**Chord practice ("Chords" chip, remembered):** offered when the score has chord symbols. The left hand is free of the written notes (drawn faded, not scored, never played along); instead each chord change is one scored item, coloured green or grey on its symbol. A change is played when you strike at least two different tones of the chord, one of them the root or the slash bass, in any octave or inversion; keys still held from before count too (common tones), but it takes one new strike. Notes outside the chord are wrong. Re-striking or adding rhythm with the sounding chord's tones is free. With the melody also scored (Both hands), only keys below the lowest melody note during that chord count towards it; chord tones above that are accepted, not counted. *Tempo:* a change must be played from just before it until a beat after it (or until just before the next change), else it's missed. *Wait:* the playhead waits at each change, as well as at melody notes; tones the sounding chord shares with the next one only count once the playhead gets there. *Hands:* Both = melody as written + chords; Left = chords only, the app plays the melody along; Right = chord mode does nothing. Listen plays the song as written. Switching chord scoring on or off (the chip, or a Hands change that turns it on or off) restarts the attempt, so no run mixes the two. Runs are saved with a chord flag: separate bests in the Progress view ("…, chords"), never the library's single best; the bar heatmap is shared.

**Screen stays on** while the practice or free-play screen is open (`KeepScreenOn` in `lib/ui/keep_screen_on.dart`, using `wakelock_plus`), since playing never touches the screen. It is released on every other page and while the app is in the background.

**Connection UX:** a slide-out panel (not a Settings page) opened from a status chip in the top bar. It shows the remembered device and its state, and offers scan / connect / forget plus the keyboard range (press the lowest and highest keys, or pick a 88/76/61 preset). The app reconnects automatically on launch and whenever the piano comes back into range.

## Milestones

1. ✅ **MVP: keyboard to staff.** USB and Bluetooth MIDI, connection panel, device memory, auto-reconnect, range detection, live grand staff.
2. ✅ **Score display.** MusicXML/MXL import (repeats, endings and D.C./D.S. jumps unrolled, ties, voices, computed accidentals, beams and stems, octave lines, slurs, tuplets, grace notes, articulations, pedal; see MusicXML support below). Single-line strip layout showing the current line plus the next lines, scrolling up line by line.
3. ✅ **Play mode.** Sweep cursor, speed 25–100%, Tempo and Wait modes, green/grey scoring, red dots for wrong notes, count-in, metronome, left/right/both hands.
4. ✅ **Practice loop.** Bar strip with draggable loop start and end handles; tap a bar to jump there.
5. **Library and search.** ✅ Local library with bundled samples, import, key, difficulty and best score. ✅ Bundled catalogue: 100 public-domain/CC0 piano arrangements from PDMX (assets/catalogue/public, metadata in catalogue.json) filtered by category. Songs that can't be shared publicly (church lead sheets converted from CCLI PDFs, fan arrangements of soundtracks) live in a separate private repo and reach a device as a song pack (tool/make_pack.dart), imported like a library export. ✅ **Export and import** (lib/library/library_transfer.dart): a .zip with piano-learn.json plus song files; the export dialog picks any of imported songs, library details (favourites, categories, hidden, best, plays) and practice history (runs, trouble, practice time, exercise scores). Import adds or replaces songs by id and merges details and history, so importing the same file twice changes nothing. Rebuild indexes with `dart run tool/build_catalogue.dart <dirs>`. ✅ **Difficulty** 1–5 is hand-graded per bundled song against the rubric in docs/DIFFICULTY.md (stored in each catalogue.json); imported songs get an estimate from the notes fitted to those grades (lib/score/difficulty.dart, features printed by tool/difficulty_features.dart). ✅ Browser: sidebar of categories (catalogue + your own), grid and list views with sortable columns, accent-insensitive search, favourites, hide songs, filters, play history, edit/remove imports. ⬜ MIDI file import.
6. **Extras.** ✅ Hands separately, with **play along**: when you practise one hand the app plays the other (toolbar toggle, remembered, on by default). In Wait mode the other hand's notes at a chord only sound once you've played your part; playing ahead skips the notes in between. The app's notes never score. ✅ **Sound via MIDI**: "Play app sounds on the piano" in the connection panel sends Listen mode and play-along notes to the piano as MIDI (channel 1, note on/off, CC123 on close) instead of the tablet synth; falls back to the synth when no keyboard is connected. Notes the piano echoes back within 100 ms are ignored. Unverified: whether the ES120 plays notes received over Bluetooth MIDI (its manual confirms USB). ✅ **Progress history and stats** (lib/progress/, saved in progress.json in the app-support folder). A `RunRecorder` listens to the practice session from outside and saves every scored run of 4+ judged notes: finished, stopped early, or one pass of a loop (after seeking back, only the notes played since count); with date, mode, slowest speed used, hands, section, hit/missed/wrong/total and time played. Up to 80 runs per song are kept, plus the best of each setting. The Progress view (chart icon on the play page, "Progress…" in a song's ⋮ menu) shows the best complete whole-song run per speed, mode and hands, and recent runs. The library's single `best` is unchanged (any finished run at any speed); bests from before the history are shown as "before run history was kept". **Bar heatmap:** missed and wrong notes are tallied per bar, each new pass over a bar fading the old tally to 60%; the bar strip tints troubled bars and "Loop weakest bars" loops the worst bar plus bad neighbours (up to 4). **Practice time:** time in the playing state (Tempo and Wait; not Listen, count-in, or silences of more than 15 s, such as Wait mode left waiting) per calendar day; "Today … min" on the library page opens the last 7 and 30 days and the streak. Exercises and sight reading are recorded too (sight reading without the bar heatmap: every piece at a level shares one id). ✅ **Fingering and note names:** tap a note for its name and suggested finger; "Suggested fingering" in Practice settings puts a finger number on every note (`lib/score/fingering.dart`).
7. ✅ **Practice section** (peer of the library, `lib/ui/practice_page.dart`, engine in `lib/exercises/`). Scales (major, natural/harmonic/melodic minor, 1–2 octaves, standard fingering), arpeggios, contrary motion, chromatic, five-finger patterns, Hanon No. 1 and an I–IV–V–I cadence in all 24 keys, hands separate or together. Procedural sight reading: key + level 1–5, seeded so a piece is repeatable, "New piece" for another. Generated as MusicXML and run through the normal parser. Best scores per exercise in prefs.
8. ✅ **Timing and dynamics feedback** (both switchable in **Practice settings**, the sliders icon on the play page, which also holds the fingering switch; both on by default; with both off the screen looks exactly as before). Chord practice gives no timing or loudness feedback on the chords themselves, only on written notes. Feedback never changes what counts as a hit, the accuracy, or the bests.
   - **Timing** (Tempo mode): each hit's press time is measured with a monotonic clock against the playhead interpolated from the last frame (the playhead itself only moves once a frame), minus the **input latency** setting. *On time* = within ±10% of a beat at the current tempo and speed, clamped to ±50–120 ms (Bluetooth MIDI jitter makes anything tighter noise). Early chords get a short blue mark pointing left under them, late ones an orange mark pointing right, longer the further off; on time gets nothing. The result card shows "n early · n on time · n late · typically X ms early/late" (median, 5 ms steps), and each Tempo run saves the same summary in the history (`tm` in progress.json; shown under recent runs). The note that starts a run (first-note start) has no timing. Note length (releases) is not judged: the sustain pedal makes release timing mostly irrelevant to the sound, and releases aren't streamed to the session.
   - **Latency**: −100…250 ms, 0 by default. *Calibrate…* plays 20 clicks at 100 bpm with a flashing dot; you tap along; the median offset (taps within 250 ms of a click, after a one-bar lead-in) becomes the latency. It covers MIDI transport, audio output and how you follow the click. *Measure via MIDI* (needs a connected piano that echoes received notes; unverified on the ES120) sends a velocity-1 top C eight times and takes half the median round trip: the transport only. On Windows with the computer keyboard a run with every press on the beat came out ~30 ms early: a constant (e.g. the playhead's first frame after a start doesn't advance), which calibration absorbs.
   - **Dynamics**: `<dynamics>` marks (p…ffff, mp, mf, fp, sf, sfz, fz, rf…, with `<offset>`) and `<wedge>` hairpins are parsed (repeats unrolled; hairpins paired in playback order) and drawn in Bravura when dynamics feedback is on (between the staves for marks below the right hand / above the left, nudged clear of notes). Judged relative to your own playing, never fixed velocities: a change of level is followed if the median velocity of the notes after the mark beats the notes before by at least 6% of your median velocity (min 3); a hairpin if its last third beats its first third (incl. the arrival note); an accent if louder than the notes before. Marks with no own marks on the other staff apply to both hands. Judged marks turn green (followed) or orange. For every song (most bundled ones have no marks) the result card adds **balance** (right hand vs left hand median, when playing both) and **evenness** (mean jump of each onset's loudest note from the median of its neighbours, ≤10% = steady). Not stored in the history. The computer keyboard's velocity is set with digits 1–9.
9. **PDF import.** Audiveris on Windows (PDF → MusicXML), then import.

### Not yet checked on the tablet and piano
Everything from the wake lock onwards was built and tested on Windows only.
- The screen stays on in the practice and free-play screens, and sleeps normally elsewhere.
- How chord symbols look in the device font, and chord practice with real left-hand voicings.
- Timing feedback over Bluetooth MIDI: run *Calibrate…* first, then see whether early/late marks are believable.
- Dynamics feedback with real key velocities (the computer keyboard only has nine fixed levels).
- Whether the ES120 plays, and echoes, notes it receives over Bluetooth MIDI ("Play app sounds on the piano", *Measure via MIDI*).

### MusicXML support
`dart run tool/audit_musicxml.dart <dirs>` lists the elements and attributes the bundled files use that the parser does not read, ranked by how many songs use them (`--all` lists everything). `RENDER_DIR=<dir> RENDER_SONGS="public/mountain_king.mxl:58,..." flutter test test/render_scores_test.dart` paints songs with the real `ScorePainter` to PNG files for checking by eye (`RENDER_SP`, `RENDER_LINES`, `RENDER_WIDTH` change the size).

**Playback order:** repeats, voltas (including 1st-time-only bars and `times`, or "3x" written by the repeat sign) and jumps are unrolled into the order the bars are played (`playbackOrder`). Jumps: segno, coda, To Coda, Fine, D.C. and D.S., read from `<sound>` attributes or, when a direction has none, from its words ("D.C. al Fine", "D.S. al Coda", "To Coda", "Fine", "Coda") and segno/coda signs. An unlabelled coda sign is "To Coda" unless it is the last one. Each jump is taken once, and repeats are not taken again after it (the last volta is played), as is conventional. "al Fine" with no Fine marked ends at the last double barline before the jump (Swing Low).

**Pitches:** MusicXML pitches under an octave line (8va/8vb/15ma/15mb) are the sounding ones, so scoring and sound use `ScoreNote.pitch` and the staff uses `ScoreNote.written`. In a transposing part (`<transpose>`) the file has the written pitch and the parser computes the sounding one. Ties pair with a note of the same key that ends where the continuation starts, preferring the same voice and staff.

**Parts:** a 2-staff part (one named piano first), else the two parts named piano in an ensemble score, else the only two parts as right and left hand, else the first part.

**Drawn:** clefs (also inside a bar, with room made), keys, time signatures (C and ¢ symbols), notes, rests (not invisible ones), accidentals, dots, beams, stems, ties, slurs (dashed when the file says so), tuplet numbers and brackets (also guessed from `<time-modification>` when a file has no `<tuplet>` marks), grace notes (small, slashed, beamed; drawn only, never played or scored), staccato, staccatissimo, tenuto, accent, marcato, fermatas, trills, mordents, turns, arpeggio lines, single-note tremolo strokes, 8va/8vb/15ma lines, sustain pedal (Ped. with a line and change notches, or Ped. … ✱), segno/coda signs and D.C./D.S./Fine/To Coda text. A wrong key played under an 8va line is drawn where it would be written.

### Known notation gaps
- Not drawn: lyrics, other direction text (tempo words, rit., section names), rehearsal marks, breath marks and caesuras, glissandos, trill extension lines, two-note tremolos, notehead shapes (x, slashes, parentheses), string numbers, volta brackets and repeat barlines (the score is shown unrolled).
- Grace notes are not played in Listen mode or play-along. After-graces at the end of a bar are drawn before the next note.
- Marks outside the staves (8va lines, pedal, high slurs and tuplet numbers, jump text) can overlap the neighbouring system, which sits close; the layout has a fixed system height.
- One key signature per bar for both staves: a key change in the middle of a bar applies from its start, and per-staff keys (`<key number>`) are not read. A transposing part shows its written key.
- Tuplets that cross a barline and nested tuplets are not bracketed. Slurs and ties are paired in playing order, so one that crosses a jump (D.C., repeat) can link to the wrong bar or be dropped.
- Words that ask for something not in the markup ("RH 8va on repeat", "2nd time") are not acted on.

## Open questions (later)

- Hosting the PDMX index and files: a curated subset is bundled (~1 MB); download on demand later if the catalogue grows.
