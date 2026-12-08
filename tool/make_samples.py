"""Generates the bundled sample songs (public-domain melodies) as MusicXML.

Notation per staff, tokens separated by spaces:
    C4/4      quarter C4          C4+E4+G4/2   half-note chord
    F#4/8.    dotted eighth F#4   Bb3/2~       half Bb3 tied to next
    r/8       eighth rest
Two voices on one staff: "voice one tokens || voice two tokens".
Durations: 1 whole, 2 half, 4 quarter, 8 eighth, 16 sixteenth.

Run:  python tool/make_samples.py
"""
import os
from xml.sax.saxutils import escape

DIV = 4  # divisions per quarter: a 16th = 1
DUR = {1: 16, 2: 8, 4: 4, 8: 2, 16: 1}
TYPE = {1: 'whole', 2: 'half', 4: 'quarter', 8: 'eighth', 16: '16th'}


def parse_token(tok):
    tie = tok.endswith('~')
    tok = tok.rstrip('~')
    pitches, dur = tok.split('/')
    dot = dur.endswith('.')
    d = int(dur.rstrip('.'))
    length = DUR[d] * 3 // 2 if dot else DUR[d]
    notes = [] if pitches == 'r' else pitches.split('+')
    return notes, d, dot, length, tie


def pitch_xml(p):
    step, rest = p[0], p[1:]
    alter = 0
    if rest and rest[0] in '#bn':
        alter = {'#': 1, 'b': -1, 'n': 0}[rest[0]]
        rest = rest[1:]
    out = f'<pitch><step>{step}</step>'
    if alter:
        out += f'<alter>{alter}</alter>'
    return out + f'<octave>{rest}</octave></pitch>'


def voice_xml(tokens, staff, voice, open_ties):
    xml, total = [], 0
    for tok in tokens.split():
        notes, d, dot, length, tie = parse_token(tok)
        total += length
        dot_xml = '<dot/>' if dot else ''
        if not notes:
            xml.append(f'<note><rest/><duration>{length}</duration><voice>{voice}</voice>'
                       f'<type>{TYPE[d]}</type>{dot_xml}<staff>{staff}</staff></note>')
            continue
        for i, p in enumerate(notes):
            key = (staff, p.replace('n', ''))
            ties = ''
            if key in open_ties:
                ties += '<tie type="stop"/>'
                open_ties.discard(key)
            if tie:
                ties += '<tie type="start"/>'
                open_ties.add(key)
            chord = '<chord/>' if i else ''
            xml.append(f'<note>{chord}{pitch_xml(p)}<duration>{length}</duration>{ties}<voice>{voice}</voice>'
                       f'<type>{TYPE[d]}</type>{dot_xml}<staff>{staff}</staff></note>')
    return xml, total


def song(path, title, composer, fifths, beats, beat_type, tempo, measures, minor=False):
    m_len = beats * DIV * 4 // beat_type
    open_ties = set()
    body = []
    for i, m in enumerate(measures):
        attrs = ''
        if i == 0:
            mode = 'minor' if minor else 'major'
            attrs = (f'<attributes><divisions>{DIV}</divisions><key><fifths>{fifths}</fifths><mode>{mode}</mode></key>'
                     f'<time><beats>{beats}</beats><beat-type>{beat_type}</beat-type></time><staves>2</staves>'
                     '<clef number="1"><sign>G</sign><line>2</line></clef>'
                     '<clef number="2"><sign>F</sign><line>4</line></clef></attributes>'
                     f'<direction placement="above"><direction-type><metronome><beat-unit>quarter</beat-unit>'
                     f'<per-minute>{tempo}</per-minute></metronome></direction-type><sound tempo="{tempo}"/></direction>')
        if 'clef2' in m:
            sign, line = m['clef2']
            attrs += f'<attributes><clef number="2"><sign>{sign}</sign><line>{line}</line></clef></attributes>'
        left = ''
        if m.get('repeat') == 'forward':
            left += '<repeat direction="forward"/>'
        if m.get('ending_start'):
            left += f'<ending number="{m["ending_start"]}" type="start"/>'
        if left:
            left = f'<barline location="left">{left}</barline>'
        right = ''
        if m.get('ending_stop'):
            right += f'<ending number="{m["ending_stop"]}" type="{m.get("ending_type", "stop")}"/>'
        if m.get('repeat') == 'backward':
            right += '<repeat direction="backward"/>'
        if i == len(measures) - 1:
            right = '<bar-style>light-heavy</bar-style>' + right
        if right:
            right = f'<barline location="right">{right}</barline>'

        content = []
        expected = m.get('length', m_len)
        for staff, key in ((1, 'rh'), (2, 'lh')):
            voices = [v.strip() for v in m.get(key, f'r/{beat_type}').split('||')]
            for vi, tokens in enumerate(voices):
                if content:
                    content.append(f'<backup><duration>{expected}</duration></backup>')
                notes, total = voice_xml(tokens, staff, (staff - 1) * 4 + vi + 1, open_ties)
                assert total == expected, f'{title} m{i + 1} staff {staff}: {total} != {expected}'
                content.extend(notes)
        implicit = ' implicit="yes"' if m.get('implicit') else ''
        number = '0' if m.get('implicit') else str(i + (0 if measures[0].get('implicit') else 1))
        body.append(f'<measure number="{number}"{implicit}>{left}{attrs}{"".join(content)}{right}</measure>')

    xml = ('<?xml version="1.0" encoding="UTF-8"?>\n'
           '<score-partwise version="4.0">'
           f'<work><work-title>{escape(title)}</work-title></work>'
           f'<identification><creator type="composer">{escape(composer)}</creator></identification>'
           '<part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>'
           f'<part id="P1">{"".join(body)}</part></score-partwise>\n')
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as f:
        f.write(xml)
    print('wrote', path)


C = 'C3+E3+G3'
F = 'F2+A2+C3'
G = 'G2+B2+D3'

twinkle_a = [
    dict(rh='C4/4 C4/4 G4/4 G4/4', lh=f'{C}/1'),
    dict(rh='A4/4 A4/4 G4/2', lh=f'{F}/2 {C}/2'),
    dict(rh='F4/4 F4/4 E4/4 E4/4', lh=f'{F}/2 {C}/2'),
    dict(rh='D4/4 D4/4 C4/2', lh=f'{G}/2 {C}/2'),
]
twinkle_b = [
    dict(rh='G4/4 G4/4 F4/4 F4/4', lh=f'{C}/2 {F}/2'),
    dict(rh='E4/4 E4/4 D4/2', lh=f'{C}/2 {G}/2'),
]
song('assets/catalogue/public/twinkle.musicxml', 'Twinkle, Twinkle, Little Star', 'Traditional', 0, 4, 4, 96,
     twinkle_a + twinkle_b + twinkle_b + twinkle_a)

ode = [
    dict(rh='E4/4 E4/4 F4/4 G4/4', lh='C3/1'),
    dict(rh='G4/4 F4/4 E4/4 D4/4', lh='G2/1'),
    dict(rh='C4/4 C4/4 D4/4 E4/4', lh='C3/1'),
    dict(rh='E4/4. D4/8 D4/2', lh='G2/2 B2/2'),
    dict(rh='E4/4 E4/4 F4/4 G4/4', lh='C3/1'),
    dict(rh='G4/4 F4/4 E4/4 D4/4', lh='G2/1'),
    dict(rh='C4/4 C4/4 D4/4 E4/4', lh='C3/1'),
    dict(rh='D4/4. C4/8 C4/2', lh='G2/2 C3/2'),
    dict(rh='D4/4 D4/4 E4/4 C4/4', lh='G2/2 C3/2'),
    dict(rh='D4/4 E4/8 F4/8 E4/4 C4/4', lh='G2/2 C3/2'),
    dict(rh='D4/4 E4/8 F4/8 E4/4 D4/4', lh='G2/2 B2/2'),
    dict(rh='C4/4 D4/4 G3/2', lh='C3/2 G2/2'),
    dict(rh='E4/4 E4/4 F4/4 G4/4', lh='C3/1'),
    dict(rh='G4/4 F4/4 E4/4 D4/4', lh='G2/1'),
    dict(rh='C4/4 C4/4 D4/4 E4/4', lh='C3/1'),
    dict(rh='D4/4. C4/8 C4/2', lh='G2/2 C3/2'),
]
song('assets/catalogue/public/ode_to_joy.musicxml', 'Ode to Joy', 'Ludwig van Beethoven', 0, 4, 4, 100, ode)

# Für Elise, opening section (with the repeat and 1st/2nd endings).
LA = 'A2/16 E3/16 A3/16 r/8.'
LE = 'E2/16 E3/16 G#3/16 r/8.'
elise = [
    dict(implicit=True, length=2, rh='E5/16 D#5/16', lh='r/8'),
    dict(repeat='forward', rh='E5/16 D#5/16 E5/16 B4/16 D5/16 C5/16', lh='r/4.'),
    dict(rh='A4/8 r/16 C4/16 E4/16 A4/16', lh=LA),
    dict(rh='B4/8 r/16 E4/16 G#4/16 B4/16', lh=LE),
    dict(rh='C5/8 r/16 E4/16 E5/16 D#5/16', lh=LA),
    dict(rh='E5/16 D#5/16 E5/16 B4/16 D5/16 C5/16', lh='r/4.'),
    dict(rh='A4/8 r/16 C4/16 E4/16 A4/16', lh=LA),
    dict(rh='B4/8 r/16 E4/16 C5/16 B4/16', lh=LE),
    dict(ending_start='1', ending_stop='1', repeat='backward', rh='A4/8 r/8 E5/16 D#5/16', lh=LA),
    dict(ending_start='2', ending_stop='2', ending_type='discontinue', rh='A4/4.', lh=LA),
]
song('assets/catalogue/public/fur_elise.musicxml', 'Für Elise (opening)', 'Ludwig van Beethoven', 0, 3, 8, 70, elise, minor=True)

# Parser test fixture: 2 flats, 3/4, dotted rhythms, ties across the barline,
# two voices, naturals, a repeat with endings and a bass-to-treble clef change.
fixture = [
    dict(repeat='forward', rh='Bb4/4. C5/8 D5/4~', lh='Bb2/2.'),
    dict(rh='D5/4 Eb5/8 En5/8 F5/4', lh='Eb3/4 G3/4 Bb3/4'),
    dict(rh='F5/2. || A4/4 Bb4/4 C5/4', lh='F3/2.'),
    dict(ending_start='1', ending_stop='1', repeat='backward', rh='Bb4/16 C5/16 D5/16 Eb5/16 F5/2', lh='Bb2/2.'),
    dict(ending_start='2', ending_stop='2', ending_type='discontinue', clef2=('G', 2), rh='Bb4/2.', lh='D4+F4/2.'),
]
song('test/fixtures/features.musicxml', 'Feature Test', 'Test', -2, 3, 4, 90, fixture)
