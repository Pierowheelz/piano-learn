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
  score/                     MusicXML parsing and a timed note model; chord_symbol.dart reads <harmony>
  practice/                  Sweep cursor, tempo %, wait mode, scoring, loop, metronome (later)
  library/                   Local song library, import, public-domain search index (later)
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
2. ✅ **Score display.** MusicXML/MXL import (repeats and endings unrolled, ties, voices, computed accidentals, beams and stems). Single-line strip layout showing the current line plus the next lines, scrolling up line by line.
3. ✅ **Play mode.** Sweep cursor, speed 25–100%, Tempo and Wait modes, green/grey scoring, red dots for wrong notes, count-in, metronome, left/right/both hands.
4. ✅ **Practice loop.** Bar strip with draggable loop start and end handles; tap a bar to jump there.
5. **Library and search.** ✅ Local library with bundled samples, import, key, difficulty and best score. ✅ Bundled catalogue: 100 public-domain/CC0 piano arrangements from PDMX (assets/catalogue/public, metadata in catalogue.json) plus personal church lead sheets converted from CCLI PDFs (tool/church.py; CCLI material, so the repo stays private), plus 36 Minecraft (C418), Studio Ghibli and anime piano arrangements from PDMX (assets/catalogue/soundtracks; fan arrangements of copyrighted music, personal use only; two are folded from ensemble scores with tool/reduce_parts.py), filtered by category. Rebuild indexes with `dart run tool/build_catalogue.dart <dirs>`. ✅ **Difficulty** 1–5 is hand-graded per bundled song against the rubric in docs/DIFFICULTY.md (stored in each catalogue.json); imported songs get an estimate from the notes fitted to those grades (lib/score/difficulty.dart, features printed by tool/difficulty_features.dart). ✅ Browser: sidebar of categories (catalogue + your own), grid and list views with sortable columns, accent-insensitive search, favourites, hide songs, filters, play history, edit/remove imports. ⬜ MIDI file import.
6. **Extras.** ✅ Hands separately, with **play along**: when you practise one hand the app plays the other (toolbar toggle, remembered, on by default). In Wait mode the other hand's notes at a chord only sound once you've played your part; playing ahead skips the notes in between. The app's notes never score. ✅ **Sound via MIDI**: "Play app sounds on the piano" in the connection panel sends Listen mode and play-along notes to the piano as MIDI (channel 1, note on/off, CC123 on close) instead of the tablet synth; falls back to the synth when no keyboard is connected. Notes the piano echoes back within 100 ms are ignored. Unverified: whether the ES120 plays notes received over Bluetooth MIDI (its manual confirms USB). ✅ **Progress history and stats** (lib/progress/, saved in progress.json in the app-support folder). A `RunRecorder` listens to the practice session from outside and saves every scored run of 4+ judged notes: finished, stopped early, or one pass of a loop (after seeking back, only the notes played since count); with date, mode, slowest speed used, hands, section, hit/missed/wrong/total and time played. Up to 80 runs per song are kept, plus the best of each setting. The Progress view (chart icon on the play page, "Progress…" in a song's ⋮ menu) shows the best complete whole-song run per speed, mode and hands, and recent runs. The library's single `best` is unchanged (any finished run at any speed); bests from before the history are shown as "before run history was kept". **Bar heatmap:** missed and wrong notes are tallied per bar, each new pass over a bar fading the old tally to 60%; the bar strip tints troubled bars and "Loop weakest bars" loops the worst bar plus bad neighbours (up to 4). **Practice time:** time in the playing state (Tempo and Wait; not Listen, count-in, or silences of more than 15 s, such as Wait mode left waiting) per calendar day; "Today … min" on the library page opens the last 7 and 30 days and the streak. Exercises and sight reading are recorded too (sight reading without the bar heatmap: every piece at a level shares one id). ⬜ Fingering and note names on noteheads (fingering is already parsed).
7. ✅ **Practice section** (peer of the library, `lib/ui/practice_page.dart`, engine in `lib/exercises/`). Scales (major, natural/harmonic/melodic minor, 1–2 octaves, standard fingering), arpeggios, contrary motion, chromatic, five-finger patterns, Hanon No. 1 and an I–IV–V–I cadence in all 24 keys, hands separate or together. Procedural sight reading: key + level 1–5, seeded so a piece is repeatable, "New piece" for another. Generated as MusicXML and run through the normal parser. Best scores per exercise in prefs.
8. **PDF import.** Audiveris on Windows (PDF → MusicXML), then import.

Chord symbols and chord practice ✅ (see above). Unverified on the tablet: how the chord text looks in the device font.

### Known notation gaps
Slurs, dynamics, tuplet brackets, grace notes (skipped, not scored), and spacing for mid-measure clef changes.

## Open questions (later)

- Hosting the PDMX index and files: a curated subset is bundled (~1 MB); download on demand later if the catalogue grows.
