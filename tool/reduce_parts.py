"""Fold an ensemble MusicXML score into one 2-staff piano part.

  python tool/reduce_parts.py in.mxl out.musicxml "P1,P2:split;P3:2" [title] [composer]

Spec: comma-separated part ids, each with :1 (treble), :2 (bass) or :split
(notes >= middle C go to treble). Parts not listed are dropped. Each
(part, staff) becomes its own voice; gaps are <forward>, beams and stems are
dropped so the app recomputes them.
"""
import copy, math, sys, zipfile
import xml.etree.ElementTree as ET

STEPS = {'C': 0, 'D': 2, 'E': 4, 'F': 5, 'G': 7, 'A': 9, 'B': 11}


def load(p):
    if p.endswith('.mxl'):
        z = zipfile.ZipFile(p)
        n = [x for x in z.namelist() if x.endswith(('.xml', '.musicxml')) and not x.startswith('META')][0]
        return ET.fromstring(z.read(n))
    return ET.parse(p).getroot()


def midi(n):
    p = n.find('pitch')
    return (int(p.findtext('octave')) + 1) * 12 + STEPS[p.findtext('step')] + int(float(p.findtext('alter') or 0))


def main():
    src, out, spec = sys.argv[1:4]
    title = sys.argv[4] if len(sys.argv) > 4 else None
    composer = sys.argv[5] if len(sys.argv) > 5 else None
    root = load(src)
    parts = {p.get('id'): p for p in root.findall('part')}
    plan = []
    for item in spec.split(';'):
        ids, where = item.split(':')
        for pid in ids.split(','):
            plan.append((pid, where))

    # Common divisions.
    divs = {}
    for pid, _ in plan:
        d = [int(x.text) for x in parts[pid].iter('divisions')]
        assert len(set(d)) == 1, f'{pid}: divisions change mid-score'
        divs[pid] = d[0]
    common = math.lcm(*divs.values())

    first = parts[plan[0][0]]
    nmeas = len(first.findall('measure'))
    for pid, _ in plan:
        assert len(parts[pid].findall('measure')) == nmeas, 'measure counts differ'
        assert all(int(t.findtext('chromatic') or 0) == 0 for t in parts[pid].iter('transpose')), f'{pid}: transposing'

    octshift = {pid: sum(int(t.findtext('octave-change') or 0) for t in parts[pid].iter('transpose'))
                for pid, _ in plan}

    score = ET.Element('score-partwise', version='3.1')
    if title:
        ET.SubElement(ET.SubElement(score, 'work'), 'work-title').text = title
    if composer:
        ident = ET.SubElement(score, 'identification')
        ET.SubElement(ident, 'creator', type='composer').text = composer
    pl = ET.SubElement(score, 'part-list')
    sp = ET.SubElement(pl, 'score-part', id='P1')
    ET.SubElement(sp, 'part-name').text = 'Piano'
    part = ET.SubElement(score, 'part', id='P1')

    measures = {pid: parts[pid].findall('measure') for pid, _ in plan}
    for mi in range(nmeas):
        fm = measures[plan[0][0]][mi]
        m = ET.SubElement(part, 'measure', number=fm.get('number') or str(mi + 1))
        # Attributes: key/time from the first part, our own divisions/staves/clefs.
        fa = fm.find('attributes')
        if mi == 0 or (fa is not None and (fa.find('key') is not None or fa.find('time') is not None)):
            a = ET.SubElement(m, 'attributes')
            if mi == 0:
                ET.SubElement(a, 'divisions').text = str(common)
            if fa is not None:
                for tag in ('key', 'time'):
                    e = fa.find(tag)
                    if e is not None:
                        a.append(copy.deepcopy(e))
            if mi == 0:
                ET.SubElement(a, 'staves').text = '2'
                for num, sign, line in ((1, 'G', 2), (2, 'F', 4)):
                    c = ET.SubElement(a, 'clef', number=str(num))
                    ET.SubElement(c, 'sign').text = sign
                    ET.SubElement(c, 'line').text = str(line)
        for d in fm.findall('direction'):
            if d.find('sound') is not None and d.find('sound').get('tempo'):
                m.append(copy.deepcopy(d))
        for b in fm.findall('barline'):
            if b.get('location') == 'left':
                m.append(copy.deepcopy(b))

        # Collect events per (staff, part).
        mlen = 0
        lanes = {}
        for pid, where in plan:
            pm = measures[pid][mi]
            scale = common // divs[pid]
            t = 0
            last_onset = 0
            plen = 0
            for e in pm:
                if e.tag == 'backup':
                    t -= int(e.findtext('duration')) * scale
                elif e.tag == 'forward':
                    t += int(e.findtext('duration')) * scale
                elif e.tag == 'note':
                    if e.find('grace') is not None:
                        continue
                    dur = int(e.findtext('duration') or 0) * scale
                    onset = last_onset if e.find('chord') is not None else t
                    if e.find('chord') is None:
                        last_onset = t
                        t += dur
                    plen = max(plen, t)
                    if e.find('rest') is not None or e.find('pitch') is None:
                        continue
                    n = copy.deepcopy(e)
                    if octshift[pid]:
                        o = n.find('pitch/octave')
                        o.text = str(int(o.text) + octshift[pid])
                    staff = (1 if midi(n) >= 60 else 2) if where == 'split' else int(where)
                    # Sub-voices inside a source part stay separate lanes.
                    v = e.findtext('voice') or '1'
                    lanes.setdefault((staff, pid, v), []).append((onset, dur, n))
            mlen = max(mlen, plen)

        voice_no = {1: 1, 2: 5}
        for staff in (1, 2):
            keys = [k for k in lanes if k[0] == staff]
            if not keys:
                r = ET.SubElement(m, 'note')
                ET.SubElement(r, 'rest', measure='yes')
                ET.SubElement(r, 'duration').text = str(mlen)
                ET.SubElement(r, 'voice').text = str(voice_no[staff])
                ET.SubElement(r, 'staff').text = str(staff)
                ET.SubElement(m, 'backup').append(ET.Element('duration'))
                m[-1][0].text = str(mlen)
                continue
            for k in sorted(keys, key=lambda k: (k[1], k[2])):
                v = voice_no[staff]
                voice_no[staff] += 1
                ev = sorted(lanes[k], key=lambda x: x[0])
                t = 0
                prev_onset = None
                for onset, dur, n in ev:
                    if onset == prev_onset:
                        if n.find('chord') is None:
                            n.insert(0, ET.Element('chord'))
                    else:
                        ch = n.find('chord')
                        if ch is not None:
                            n.remove(ch)
                        if onset > t:
                            f = ET.SubElement(m, 'forward')
                            ET.SubElement(f, 'duration').text = str(onset - t)
                        elif onset < t:
                            continue  # overlapping notes in one lane: drop
                        t = onset + dur
                        prev_onset = onset
                    for tag in ('beam', 'stem', 'voice', 'staff', 'instrument', 'notehead'):
                        for x in n.findall(tag):
                            n.remove(x)
                    n.find('duration').text = str(dur)
                    # MusicXML order: voice after duration/tie, staff after type/dot/accidental/time-mod.
                    idx = list(n).index(n.find('duration')) + 1 + len(n.findall('tie'))
                    ve = ET.Element('voice')
                    ve.text = str(v)
                    n.insert(idx, ve)
                    after = [i for i, c in enumerate(n) if c.tag in ('type', 'dot', 'accidental', 'time-modification')]
                    se = ET.Element('staff')
                    se.text = str(staff)
                    n.insert((max(after) + 1) if after else idx + 1, se)
                    m.append(n)
                if t < mlen:
                    f = ET.SubElement(m, 'forward')
                    ET.SubElement(f, 'duration').text = str(mlen - t)
                b = ET.SubElement(m, 'backup')
                ET.SubElement(b, 'duration').text = str(mlen)
        if len(m) and m[-1].tag == 'backup':
            m.remove(m[-1])
        for b in fm.findall('barline'):
            if b.get('location') != 'left':
                m.append(copy.deepcopy(b))

    ET.indent(score)
    with open(out, 'wb') as f:
        f.write(b'<?xml version="1.0" encoding="UTF-8"?>\n')
        f.write(ET.tostring(score, encoding='utf-8'))


main()
