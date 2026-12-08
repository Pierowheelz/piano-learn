/// MIDI note helpers. Black keys are spelled as sharps for now; key-aware
/// spelling comes with score support.
library;

const _names = ['C', 'C♯', 'D', 'D♯', 'E', 'F', 'F♯', 'G', 'G♯', 'A', 'A♯', 'B'];
const _stepInOctave = [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6];
const _black = [false, true, false, true, false, false, true, false, true, false, true, false];

const int middleC = 60;

/// Diatonic step number (one per staff line or space): C4 = 35, E4 = 37.
/// Sharps share the step of the white key below them.
int diatonicStep(int note) => (note ~/ 12) * 7 + _stepInOctave[note % 12];

bool isBlackKey(int note) => _black[note % 12];

String noteName(int note) => '${_names[note % 12]}${note ~/ 12 - 1}';

/// Number of keys on a keyboard spanning [low]..[high] inclusive.
int keyCount(int low, int high) => high - low + 1;
