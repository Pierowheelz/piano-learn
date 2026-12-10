/// Somewhere the app's own notes can sound (listen mode, play-along).
///
/// Like a TypeScript interface: [PianoSynth] implements it, and tests use a
/// fake that just records calls.
abstract interface class NoteOutput {
  /// Gets these MIDI notes ready to play. Completes once they are.
  Future<void> prepare(Iterable<int> midis);

  /// Starts a note (velocity 0..1) [delay] seconds from now. Returns a voice
  /// to pass to [noteOff], or null if nothing will sound (e.g. the sample
  /// isn't loaded yet).
  Object? noteOn(int midi, {double velocity = 1, double delay = 0});

  /// Lets go of a voice returned by [noteOn]. One that hasn't started yet
  /// never sounds.
  void noteOff(Object voice);

  /// Safety net: silences everything this output has started.
  void allOff();
}
