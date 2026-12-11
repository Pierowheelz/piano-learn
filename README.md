<img src="assets/icon.svg" width="64" height="64" alt="">

# Piano Learn

Piano Learn is a piano practice app for Android tablets and Windows. You connect your digital piano over USB or Bluetooth and play along with sheet music. As you play, you see which notes you hit, missed or got wrong.

Your library and progress stay on your device. There is no account to create. To move to another device, export your library and import it there.

![Playing Ode to Joy in Wait mode, with the notes played so far in green](docs/screenshots/play.png)

## How it works

1. Pick a song from the built-in library, or a scale or sight-reading piece from the Practice section.
2. Use Listen mode to hear the song first and get a feel for how it should sound.
3. Play along as a cursor moves through the sheet music. In Wait mode the cursor waits at each note until you play it, so you can learn at your own pace. In Tempo mode you keep up with the cursor at a speed you choose.
4. Watch the notes as you play. Notes you hit turn green, notes you miss turn grey, and a wrong key shows as a red dot.
5. At the end you see your accuracy. The app saves the run, so you can see how you improve.

## Features

- **Song library.** Choose from 100 built-in public-domain and CC0 piano arrangements, or import your own MusicXML files. Find a song by search, category, favourites or difficulty from 1 to 5.
- **Export and import.** Back up your library or share it. The export button in the library saves a `.zip` with any of your imported songs, your favourites and categories, and your practice history. Import it on another device to carry on where you left off. Importing never removes anything, and importing the same file twice adds nothing twice.
- **Practice controls.** Slow a song down to as little as 25% speed, or type the bpm you want. To repeat a hard passage, long-press the bar where it ends, then long-press the bar where it starts. Tap a note to show its name and recommended fingering. Turn on the count-in and metronome to keep time.
- **Hands separately.** Learn one hand at a time. With Play along on, the app plays the other hand so you still hear the whole song.
- **Chord practice.** In songs with chord symbols, play each chord your own way with the left hand in place of the written notes.
- **Timing and dynamics feedback.** In Tempo mode, see which notes you played early or late. At the end, see whether you followed the dynamics marks and how balanced and even your playing was. If the early and late marks look wrong, calibrate the delay in Practice settings.
- **Exercises.** Warm up with scales, arpeggios, five-finger patterns, Hanon No. 1 and cadences in all 24 keys. Practise sight reading with generated pieces at five levels.
- **Piano connection.** Connect your piano over USB or Bluetooth. The app remembers your piano and reconnects when you turn it on.

<p>
  <img src="docs/screenshots/library.png" width="49%" alt="The song library, with categories and difficulty ratings">
  <img src="docs/screenshots/practice.png" width="49%" alt="The Practice section, with sight-reading levels and keys">
</p>

## Install

There are no prebuilt releases yet. Build the app as described under [Development](#development), or download a build from the [Releases page](https://github.com/Pierowheelz/piano-learn/releases) once there is one.

**Android 12 or later.** Download the `.apk` on the tablet and open it. Android asks you to allow installs from that source the first time. The app appears as `piano_learn` in the launcher. To update, install the newer `.apk` over the old one. You keep your library and progress.

**Windows 10 or 11.** Download the `.zip`, extract it anywhere and run `piano_learn.exe`.

On first launch, tap the connection chip in the top bar and pick your piano from the list. Then set the keyboard range by pressing the lowest and highest keys.

## Development

The app is written in Flutter. You need:

- Flutter 3.50 on the stable channel, which includes Dart 3.14.
- For Windows builds, Visual Studio 2022 with the "Desktop development with C++" workload.
- For Android builds, the Android SDK and JDK 17. Android Studio installs both.

```sh
flutter pub get
flutter run -d windows
flutter test
flutter analyze
```

Without a piano, the computer keyboard plays notes. Keys A to ; are the white keys from C4 to E5, and W E T Y U O P are the black keys. Right Shift is the sustain pedal. Digits 1 to 9 set how hard the keys strike.

### Build

```sh
flutter build apk --release       # build/app/outputs/flutter-apk/app-release.apk
flutter build windows --release   # build/windows/x64/runner/Release/
```

To release the Windows build, zip the whole `Release` folder. The `.exe` needs the files beside it.

The Android release build is signed with the debug key of the machine that built it. An APK built on another machine will not install over an existing one.

### Deploy to a tablet

Enable USB debugging on the tablet, connect it and run:

```sh
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

Do not use `flutter install`. It uninstalls the app first, which deletes the library, the progress history and the remembered piano.

### Project layout

| Path | Contents |
|---|---|
| `lib/midi` | Device discovery, connection and reconnection over USB and Bluetooth |
| `lib/score` | MusicXML parser and the timed note model |
| `lib/notation` | Score layout and drawing with the Bravura font |
| `lib/practice` | Cursor, Tempo and Wait modes, scoring, feedback, metronome and sound |
| `lib/library` | Song library, import and the bundled catalogue |
| `lib/progress` | Run history, bar heatmap and practice time |
| `lib/exercises` | Scales, warm-ups and sight-reading generator |
| `lib/ui` | Pages and panels |
| `assets/catalogue/public` | Bundled songs with a `catalogue.json` and a generated `index.json` |
| `tool` | Scripts that build the catalogue and song packs, and audit MusicXML support |

Only public-domain and CC0 songs are bundled. After you add or change one, rebuild the index:

```sh
dart run tool/build_catalogue.dart assets/catalogue/public
```

### Song packs

Songs you can't share, such as licensed lead sheets, can go in a song pack instead. A pack is a `.zip` that you import like a library export. Put the songs in a folder with a `catalogue.json` (the same format as `assets/catalogue/public`), then run:

```sh
dart run tool/build_catalogue.dart path/to/my-songs
dart run tool/make_pack.dart -o my-songs.zip path/to/my-songs
```

Each song's id comes from the folder name and file name. Importing a newer pack updates those songs and keeps their history.

Some tests also check the maintainer's private song pack when it's checked out at `../piano-learn-songs`. Without it they are skipped.

[docs/PLAN.md](docs/PLAN.md) covers the architecture, MusicXML support and known notation gaps. [docs/DIFFICULTY.md](docs/DIFFICULTY.md) is the rubric for grading a song's difficulty.

## Licence

The code is under the [MIT licence](LICENSE). The bundled songs are public domain or CC0. Most come from [PDMX](https://pnlong.github.io/PDMX.github.io/), and `assets/catalogue/public/catalogue.json` records each one's source and licence. Three short samples were written for the app with `tool/make_samples.py`. The Bravura music font is under the SIL Open Font License; see `assets/fonts/Bravura-LICENSE.txt`.

Created in [T3 Code](https://t3.codes).
