"""Converts a hand-transcribed lead sheet (melody + chord symbols) to MusicXML.

The right hand is the melody as written. The left hand is generated from the
chord symbols: a root-position triad (slash bass at the bottom) restruck on
each chord change and each bar, snapped to the beat.

Text format
-----------
Header lines `name: value` (title, composer, key, time, tempo, source), then
the music. `%` starts a comment. Newlines are just whitespace.

Measures are separated by barlines:
    |     normal          ||    double (same as normal)
    |:    start repeat    :|    end repeat (repeat once)     :|:  both
Tokens inside a measure:
    "G/D"         chord symbol, starts at the next note's onset
    D4/4          quarter D4      F#4/8.  dotted eighth F#4    Bb3/2~  tied to next
    C4+E4/2       two notes at once (melody keeps the top note's rhythm)
    r/8           rest            R      whole-bar rest
    8t            triplet eighth (also 4t, 16t)
    [1] [2] [1,2] volta (first/second ending) for this measure
    [key Bb] [time 3/4] [tempo 80]   change from this measure on
    [segno] [coda]          this bar has the segno sign / starts the coda
    [ds] [dc]               after this bar, D.S. (back to the segno) / D.C. (back to the start)
    [tocoda] [fine]         after this bar, on the D.S./D.C. pass: jump to the coda / stop
A song with jumps is written out in playing order: repeats are taken the first
time through, and on the D.S./D.C. pass repeats are skipped and only the last
ending is played. Repeats in the coda, or after the D.S./D.C. bar, play as
usual. A repeat only plays twice: write out 3rd endings and "play 3 times".
Pitches are WRITTEN pitches: the key signature and accidentals earlier in the
bar apply, exactly as on the page. Use `n` for a natural sign (Fn4).

Usage:  python tool/leadsheet.py song.txt [out.musicxml]
Prints problems (bar lengths, unknown chords) and exits 1 if there are any.
"""
import copy
import re
import sys
from fractions import Fraction as F
from xml.sax.saxutils import escape

DIV = 24  # divisions per quarter (32nd = 3, triplet 16th = 4)
STEPS = 'CDEFGAB'
SEMI = {'C': 0, 'D': 2, 'E': 4, 'F': 5, 'G': 7, 'A': 9, 'B': 11}
SHARPS = 'FCGDAEB'
MAJOR_FIFTHS = {'Cb': -7, 'Gb': -6, 'Db': -5, 'Ab': -4, 'Eb': -3, 'Bb': -2, 'F': -1, 'C': 0, 'G': 1, 'D': 2,
                'A': 3, 'E': 4, 'B': 5, 'F#': 6, 'C#': 7}
TYPES = [(96, 'whole', 0), (144, 'whole', 1), (168, 'whole', 2), (48, 'half', 0), (72, 'half', 1), (84, 'half', 2),
         (24, 'quarter', 0), (36, 'quarter', 1), (42, 'quarter', 2), (12, 'eighth', 0), (18, 'eighth', 1),
         (21, 'eighth', 2), (6, '16th', 0), (9, '16th', 1), (3, '32nd', 0)]
TYPE_OF = {d: (t, dots) for d, t, dots in TYPES}


def key_fifths(key):
    minor = key.endswith('m')
    tonic = key[:-1] if minor else key
    if minor:  # relative major is a minor third up
        idx = (SEMI[tonic[0]] + {'#': 1, 'b': -1, '': 0}[tonic[1:]] + 3) % 12
        for name, f in MAJOR_FIFTHS.items():
            if (SEMI[name[0]] + {'#': 1, 'b': -1, '': 0}[name[1:]]) % 12 == idx and -6 <= f <= 6:
                return f, True
    return MAJOR_FIFTHS[tonic], minor


def key_alter(fifths, step):
    if fifths > 0 and step in SHARPS[:fifths]:
        return 1
    if fifths < 0 and step in SHARPS[::-1][:-fifths]:
        return -1
    return 0


def parse_duration(s):
    m = re.fullmatch(r'(1|2|4|8|16|32)(t?)(\.{0,2})', s)
    if not m:
        raise ValueError(f'bad duration "{s}"')
    base = DIV * 4 // int(m[1])
    d = F(base)
    if m[3]:
        d = d * (F(3, 2) if len(m[3]) == 1 else F(7, 4))
    if m[2]:
        d = d * F(2, 3)
    if d.denominator != 1:
        raise ValueError(f'duration "{s}" not representable')
    return int(d), int(m[1]), len(m[3]), bool(m[2])


def chord_pitches(sym):
    """MIDI notes for a left-hand voicing of a chord symbol, or None."""
    m = re.fullmatch(r'([A-G])([#b♯♭]?)(.*?)(?:/([A-G])([#b♯♭]?))?', sym.replace(' ', ''))
    if not m:
        return None
    acc = {'#': 1, '♯': 1, 'b': -1, '♭': -1, '': 0}
    root = (SEMI[m[1]] + acc[m[2]]) % 12
    q = m[3].lower()
    third = 3 if re.match(r'(m(?!aj)|min|-)', q) else 4
    if 'sus2' in q or q.startswith('2') or (q.startswith('sus') and '4' not in q and '2' in q):
        third = 2
    elif 'sus' in q:
        third = 5
    fifth = 6 if ('dim' in q or 'b5' in q or 'o' == q[:1]) else 8 if ('aug' in q or '+' in q or '#5' in q) else 7
    tones = [root, (root + fifth) % 12] if q.startswith('5') or 'no3' in q else \
        [root, (root + third) % 12, (root + fifth) % 12]
    bass = (SEMI[m[4]] + acc[m[5]]) % 12 if m[4] else root
    low = 40 + (bass - 40) % 12  # bass note in E2..D#3
    notes = [low]
    for t in tones:
        if t == bass:
            continue
        n = low + (t - low) % 12
        notes.append(n)
    return sorted(set(notes))


def midi_to_pitch(n, fifths):
    pc, octave = n % 12, n // 12 - 1
    flat = fifths < 0
    names = ['C', 'Db', 'D', 'Eb', 'E', 'F', 'Gb', 'G', 'Ab', 'A', 'Bb', 'B'] if flat else \
        ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B']
    name = names[pc]
    return name[0], {'#': 1, 'b': -1}.get(name[1:], 0), octave


def split_ticks(start, length, beat_ticks, measure_len):
    """Splits a span into note values that exist (on-beat friendly)."""
    out, pos, end = [], start, start + length
    while pos < end:
        rem = end - pos
        best = None
        for d, _, _ in sorted(TYPES, key=lambda x: -x[0]):
            if d <= rem and (pos % min(d, beat_ticks) == 0 or d < beat_ticks):
                best = d
                break
        if best is None:
            fits = [d for d, _, _ in TYPES if d <= rem]
            if not fits:
                break  # a sliver left by a triplet: leave the left hand a hair short
            best = max(fits)
        out.append(best)
        pos += best
    return out


class Song:
    def __init__(self, text):
        self.meta = {}
        self.problems = []
        body = []
        for raw in text.splitlines():
            line = raw.split('%', 1)[0].rstrip()
            m = re.match(r'^(title|composer|key|time|tempo|source|copyright)\s*:\s*(.*)$', line.strip(), re.I)
            if m and not body:
                self.meta[m[1].lower()] = m[2].strip()
            else:
                body.append(line)
        self.body = ' '.join(body)
        for need in ('title', 'key', 'time'):
            if need not in self.meta:
                self.problems.append(f'missing header "{need}"')

    def parse(self):
        fifths, self.minor = key_fifths(self.meta.get('key', 'C'))
        beats, beat_type = map(int, self.meta.get('time', '4/4').split('/'))
        # Split into measures, keeping barline types.
        parts = re.split(r'(:\|:|\|\||:\||\|:|\|)', self.body)
        measures, cur, pending_fwd = [], {'tokens': [], 'fwd': False, 'bwd': False}, False
        for p in parts:
            if p in ('|', '||', '|:', ':|', ':|:'):
                if p in (':|', ':|:'):
                    cur['bwd'] = True
                if cur['tokens'] or cur['bwd']:
                    measures.append(cur)
                    cur = {'tokens': [], 'fwd': False, 'bwd': False}
                if p in ('|:', ':|:'):
                    cur['fwd'] = True
            else:
                cur['tokens'] += re.findall(r'"[^"]*"|\[[^\]]*\]|\S+', p)
        if cur['tokens']:
            measures.append(cur)

        out = []
        time = (beats, beat_type)
        for i, m in enumerate(measures):
            ms = {'notes': [], 'chords': [], 'fwd': m['fwd'], 'bwd': m['bwd'], 'ending': None,
                  'key': None, 'time': None, 'tempo': None, 'marks': set()}
            pos, accs, pending_chord = 0, {}, None
            prev_tie = None
            for tok in m['tokens']:
                try:
                    if tok.startswith('"'):
                        pending_chord = tok.strip('"')
                        if chord_pitches(pending_chord) is None and pending_chord.upper() not in ('N.C.', 'NC'):
                            self.problems.append(f'bar {i + 1}: unknown chord "{pending_chord}"')
                        continue
                    if tok.startswith('['):
                        inner = tok[1:-1].strip()
                        if re.fullmatch(r'[\d, ]+', inner):
                            ms['ending'] = [int(x) for x in re.findall(r'\d+', inner)]
                        elif inner.startswith('key '):
                            fifths, self_minor = key_fifths(inner[4:].strip())
                            ms['key'] = (fifths, self_minor)
                        elif inner.startswith('time '):
                            time = tuple(map(int, inner[5:].split('/')))
                            ms['time'] = time
                        elif inner.startswith('tempo '):
                            ms['tempo'] = int(inner[6:])
                        elif inner in ('segno', 'coda', 'ds', 'dc', 'tocoda', 'fine'):
                            ms['marks'].add(inner)
                        else:
                            raise ValueError(f'unknown directive {tok}')
                        continue
                    if tok == 'R':
                        length = time[0] * DIV * 4 // time[1]
                        ms['notes'].append({'rest': True, 'dur': length, 'whole': True, 'pos': pos, 'pitches': []})
                        pos += length
                        continue
                    tie = tok.endswith('~')
                    tok = tok.rstrip('~')
                    pitch_s, dur_s = tok.split('/')
                    dur, kind, dots, trip = parse_duration(dur_s)
                    note = {'pos': pos, 'dur': dur, 'kind': kind, 'dots': dots, 'trip': trip, 'tie': tie,
                            'rest': pitch_s == 'r', 'pitches': []}
                    if pending_chord is not None:
                        ms['chords'].append((pos, pending_chord))
                        note['harmony'] = pending_chord
                        pending_chord = None
                    if not note['rest']:
                        for ps in pitch_s.split('+'):
                            pm = re.fullmatch(r'([A-G])(##|bb|#|b|n)?(\d)', ps)
                            if not pm:
                                raise ValueError(f'bad pitch "{ps}"')
                            step, acc, octv = pm[1], pm[2], int(pm[3])
                            if acc:
                                alter = {'##': 2, 'bb': -2, '#': 1, 'b': -1, 'n': 0}[acc]
                                accs[(step, octv)] = alter
                            else:
                                alter = accs.get((step, octv), key_alter(fifths, step))
                            note['pitches'].append((step, alter, octv))
                        note['pitches'].sort(key=lambda p: (p[2], STEPS.index(p[0])))
                    ms['notes'].append(note)
                    pos += dur
                except ValueError as e:
                    self.problems.append(f'bar {i + 1}: {e}')
            if pending_chord is not None:  # chord after the last note: put it at the end
                ms['chords'].append((pos, pending_chord))
            ms['len'] = pos
            ms['eff_key'] = (fifths, ms['key'][1] if ms['key'] else (out[-1]['eff_key'][1] if out else self.minor))
            ms['eff_time'] = time
            ms['expected'] = time[0] * DIV * 4 // time[1]
            ms['beat'] = DIV * 4 // time[1] * (3 if time[1] == 8 and time[0] % 3 == 0 else 1)
            out.append(ms)
        self.measures = out
        self.fifths0 = key_fifths(self.meta.get('key', 'C'))[0]
        self.time0 = (beats, beat_type)
        # Bar-length check. A short first bar is a pickup; short bars right before
        # a repeat/ending or at the end are allowed when they pair up.
        for i, ms in enumerate(out):
            if ms['len'] == ms['expected']:
                continue
            if ms['len'] > ms['expected']:
                self.problems.append(f'bar {i + 1}: too long ({F(ms["len"], DIV)} quarters, expected '
                                     f'{F(ms["expected"], DIV)})')
            elif i == 0 or i == len(out) - 1 or ms['bwd'] or ms['ending'] or \
                    (i + 1 < len(out) and (out[i + 1]['ending'] or out[i + 1]['fwd'])):
                continue  # pickup / partial bar at a section boundary
            else:
                self.problems.append(f'bar {i + 1}: too short ({F(ms["len"], DIV)} quarters, expected '
                                     f'{F(ms["expected"], DIV)})')
        self.unrolled = any(ms['marks'] & {'ds', 'dc'} for ms in out)
        if self.unrolled:
            self.unroll()
        return self

    def unroll(self):
        """Writes the bars out in playing order (for D.S./D.C. songs)."""
        ms = self.measures
        n = len(ms)
        segno = next((i for i, m in enumerate(ms) if 'segno' in m['marks']), None)
        coda = next((i for i, m in enumerate(ms) if 'coda' in m['marks']), None)
        if any('ds' in m['marks'] for m in ms) and segno is None:
            self.problems.append('[ds] without a [segno]')
        if any('tocoda' in m['marks'] for m in ms) and coda is None:
            self.problems.append('[tocoda] without a [coda]')
        # Last ending number of each volta group
        last_ending, group_start = {}, {}
        i = 0
        while i < n:
            if ms[i]['ending']:
                j = i
                while j < n and ms[j]['ending']:
                    j += 1
                top = max(x for k in range(i, j) for x in ms[k]['ending'])
                for k in range(i, j):
                    last_ending[k], group_start[k] = top, i
                i = j
            else:
                i += 1
        # After a D.S./D.C. the replayed bars skip their repeats and take the
        # last ending; bars past the jump point (or in the coda) play normally.
        order, i, rep_start, pass_no, jumped, fresh = [], 0, 0, 1, False, True
        jump_from = -1
        while i < n and len(order) < 20 * n:
            m = ms[i]
            replay = jumped and i <= jump_from
            if m['fwd'] and fresh:
                rep_start, pass_no = i, 1
            if m['ending']:
                # The whole ending group follows the replay rule, even past the jump bar.
                want = last_ending[i] if jumped and group_start[i] <= jump_from else pass_no
                if want not in m['ending']:
                    i, fresh = i + 1, True
                    continue
            order.append(i)
            if jumped and 'fine' in m['marks']:
                break
            if replay and 'tocoda' in m['marks'] and coda is not None:
                i, fresh, jump_from, rep_start, pass_no = coda, True, -1, coda, 1
                continue
            if not jumped and m['marks'] & {'ds', 'dc'}:
                jumped, jump_from = True, i
                i = segno if 'ds' in m['marks'] and segno is not None else 0
                fresh = True
                continue
            if m['bwd'] and not replay and pass_no < 2:
                pass_no += 1
                i, fresh = rep_start, False
                continue
            if m['bwd']:
                pass_no, rep_start = 1, i + 1
            i, fresh = i + 1, True
        out, prev = [], None
        for k in order:
            c = copy.deepcopy(ms[k])
            c['fwd'] = c['bwd'] = False
            c['ending'] = None
            c['key'] = c['eff_key'] if prev is None or prev['eff_key'] != c['eff_key'] else None
            c['time'] = c['eff_time'] if prev is not None and prev['eff_time'] != c['eff_time'] else None
            out.append(c)
            prev = c
        if out:
            out[0]['key'] = None
        self.measures = out

    def left_hand(self):
        """Per measure: list of (pos, dur, midi notes or None)."""
        cur = None
        result = []
        for ms in self.measures:
            beat = ms['beat']
            length = ms['len'] or ms['expected']
            onsets = {}
            for pos, sym in ms['chords']:
                snapped = min(int(round(pos / beat)) * beat, max(0, (length - 1) // beat * beat))
                onsets[snapped] = sym  # last chord wins when two snap together
            if cur is not None and 0 not in onsets:
                onsets[0] = cur
            events = []
            starts = sorted(onsets)
            if not starts or starts[0] > 0:
                events.append((0, (starts[0] if starts else length), None))
            for j, s in enumerate(starts):
                end = starts[j + 1] if j + 1 < len(starts) else length
                sym = onsets[s]
                cur = sym
                pitches = None if sym.upper() in ('N.C.', 'NC') else chord_pitches(sym)
                events.append((s, end - s, pitches))
            result.append([e for e in events if e[1] > 0])
        return result

    def to_xml(self):
        lh = self.left_hand()
        o = ['<?xml version="1.0" encoding="UTF-8"?>',
             '<!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML 4.0 Partwise//EN" '
             '"http://www.musicxml.org/dtds/partwise.dtd">',
             '<score-partwise version="4.0">',
             f'<work><work-title>{escape(self.meta.get("title", "Untitled"))}</work-title></work>',
             '<identification>']
        if self.meta.get('composer'):
            o.append(f'<creator type="composer">{escape(self.meta["composer"])}</creator>')
        if self.meta.get('copyright'):
            o.append(f'<rights>{escape(self.meta["copyright"])}</rights>')
        o += ['<encoding><software>piano_learn tool/leadsheet.py</software></encoding>',
              '</identification>',
              '<part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>',
              '<part id="P1">']
        fifths = self.fifths0
        number = 0 if self.measures and self.measures[0]['len'] < self.measures[0]['expected'] else 1
        for i, ms in enumerate(self.measures):
            implicit = ' implicit="yes"' if number == 0 else ''
            o.append(f'<measure number="{number}"{implicit}>')
            number += 1
            if ms['fwd'] or ms['ending']:
                o.append('<barline location="left">')
                if ms['ending']:
                    nums = ','.join(map(str, ms['ending']))
                    prev = self.measures[i - 1]['ending'] if i else None
                    o.append(f'<ending number="{nums}" type="start"/>' if prev != ms['ending'] else '')
                if ms['fwd']:
                    o.append('<repeat direction="forward"/>')
                o.append('</barline>')
            attrs = []
            if i == 0:
                attrs.append(f'<divisions>{DIV}</divisions>')
            if i == 0 or ms['key']:
                if ms['key']:
                    fifths = ms['key'][0]
                mode = 'minor' if (ms['key'][1] if ms['key'] else self.minor) else 'major'
                attrs.append(f'<key><fifths>{fifths}</fifths><mode>{mode}</mode></key>')
            if i == 0 or ms['time']:
                b, bt = ms['time'] or self.time0
                attrs.append(f'<time><beats>{b}</beats><beat-type>{bt}</beat-type></time>')
            if i == 0:
                attrs.append('<staves>2</staves><clef number="1"><sign>G</sign><line>2</line></clef>'
                             '<clef number="2"><sign>F</sign><line>4</line></clef>')
            if attrs:
                o.append('<attributes>' + ''.join(attrs) + '</attributes>')
            tempo = int(self.meta['tempo']) if i == 0 and self.meta.get('tempo', '').isdigit() else ms['tempo']
            if tempo:
                o.append('<direction placement="above"><direction-type><metronome><beat-unit>quarter</beat-unit>'
                         f'<per-minute>{tempo}</per-minute></metronome></direction-type>'
                         f'<sound tempo="{tempo}"/></direction>')
            # Right hand
            for n in ms['notes']:
                if n.get('harmony'):
                    o.append(self.harmony_xml(n['harmony']))
                o += self.note_xml(n, staff=1, voice=1)
            # Left hand
            if ms['len']:
                o.append(f'<backup><duration>{ms["len"]}</duration></backup>')
            for pos, dur, pitches in lh[i]:
                pieces = split_ticks(pos, dur, ms['beat'], ms['len'])
                for k, d in enumerate(pieces):
                    t, dots = TYPE_OF[d]
                    n = {'dur': d, 'rest': pitches is None, 'type': t, 'dots': dots, 'trip': False,
                         'tie': pitches is not None and k + 1 < len(pieces), 'tie_stop': k > 0,
                         'pitches': [midi_to_pitch(p, fifths) for p in (pitches or [])]}
                    o += self.note_xml(n, staff=2, voice=5)
            if ms['bwd'] or (ms['ending'] and (i + 1 == len(self.measures) or
                                               self.measures[i + 1]['ending'] != ms['ending'])):
                o.append('<barline location="right">')
                if ms['ending']:
                    nums = ','.join(map(str, ms['ending']))
                    kind = 'stop' if ms['bwd'] else 'discontinue'
                    o.append(f'<ending number="{nums}" type="{kind}"/>')
                if ms['bwd']:
                    o.append('<repeat direction="backward"/>')
                o.append('</barline>')
            if i == len(self.measures) - 1 and not ms['bwd']:
                o.append('<barline location="right"><bar-style>light-heavy</bar-style></barline>')
            o.append('</measure>')
        o += ['</part>', '</score-partwise>']
        xml = '\n'.join(x for x in o if x)
        return self.fix_ties(xml)

    @staticmethod
    def fix_ties(xml):
        return xml  # ties are written explicitly per note

    def harmony_xml(self, sym):
        m = re.fullmatch(r'([A-G])([#b]?)(.*?)(?:/([A-G])([#b]?))?', sym)
        if not m:
            return ''
        alter = {'#': 1, 'b': -1}.get(m[2], 0)
        q = m[3]
        kind = 'minor' if re.match(r'm(?!aj)', q) else 'major'
        out = f'<harmony><root><root-step>{m[1]}</root-step>' + \
              (f'<root-alter>{alter}</root-alter>' if alter else '') + '</root>' + \
              f'<kind text="{escape(q)}">{kind}</kind>'
        if m[4]:
            ba = {'#': 1, 'b': -1}.get(m[5], 0)
            out += f'<bass><bass-step>{m[4]}</bass-step>' + (f'<bass-alter>{ba}</bass-alter>' if ba else '') + \
                   '</bass>'
        return out + '</harmony>'

    def note_xml(self, n, staff, voice):
        if 'type' in n:
            t, dots, trip = n['type'], n['dots'], n['trip']
        elif n.get('whole'):
            t, dots, trip = 'whole', 0, False
        else:
            t = {1: 'whole', 2: 'half', 4: 'quarter', 8: 'eighth', 16: '16th', 32: '32nd'}[n['kind']]
            dots, trip = n['dots'], n['trip']
        out = []
        tie_start = n.get('tie')
        tie_stop = n.get('tie_stop', False)
        chords = n['pitches'] or [None]
        for k, p in enumerate(chords):
            x = '<note>' + ('<chord/>' if k else '')
            if p is None:
                x += '<rest measure="yes"/>' if n.get('whole') else '<rest/>'
            else:
                step, alter, octv = p
                x += f'<pitch><step>{step}</step>' + (f'<alter>{alter}</alter>' if alter else '') + \
                     f'<octave>{octv}</octave></pitch>'
            x += f'<duration>{n["dur"]}</duration>'
            if p is not None and tie_stop:
                x += '<tie type="stop"/>'
            if p is not None and tie_start:
                x += '<tie type="start"/>'
            x += f'<voice>{voice}</voice>'
            if not n.get('whole'):
                x += f'<type>{t}</type>' + '<dot/>' * dots
            if trip:
                x += '<time-modification><actual-notes>3</actual-notes><normal-notes>2</normal-notes>' \
                     '</time-modification>'
            x += f'<staff>{staff}</staff>'
            if p is not None and (tie_start or tie_stop):
                x += '<notations>' + ('<tied type="stop"/>' if tie_stop else '') + \
                     ('<tied type="start"/>' if tie_start else '') + '</notations>'
            out.append(x + '</note>')
        return out


def mark_tie_stops(song):
    """A note tied from the previous note gets a tie stop."""
    prev = None
    for ms in song.measures:
        for n in ms['notes']:
            if prev is not None and prev.get('tie') and not n['rest']:
                if set(prev['pitches']) & set(n['pitches']):
                    n['tie_stop'] = True
                else:
                    prev['tie'] = False
                    if not song.unrolled:
                        song.problems.append(f'tie to a different pitch near {prev["pitches"]} -> {n["pitches"]}')
            elif prev is not None and prev.get('tie'):
                prev['tie'] = False
            prev = n


def convert(text):
    song = Song(text).parse()
    mark_tie_stops(song)
    return song, song.to_xml()


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
    src = sys.argv[1]
    song, xml = convert(open(src, encoding='utf-8').read())
    dst = sys.argv[2] if len(sys.argv) > 2 else re.sub(r'\.txt$', '', src) + '.musicxml'
    open(dst, 'w', encoding='utf-8').write(xml)
    bars = len(song.measures)
    print(f'{song.meta.get("title")}: {bars} bars -> {dst}')
    for p in song.problems:
        print('PROBLEM:', p)
    sys.exit(1 if song.problems else 0)
