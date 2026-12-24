"""Creates ground-truth MusicXML for the OMR feasibility test (public domain melodies + random pieces)."""
import random, sys, os, re
TOK = re.compile(r'\[[^\]]*\]\S*|\S+')

DIV = 12
DUR = {'w': 48, 'h': 24, 'q': 12, 'e': 6, 's': 3}
TYPE = {'w': 'whole', 'h': 'half', 'q': 'quarter', 'e': 'eighth', 's': '16th'}
STEP_ALTER = {'#': 1, 'b': -1}

def parse_tok(tok):
    # e.g. C4q, F#4e., rq, [C3 E3 G3]h
    chord = []
    if tok.startswith('['):
        inner, rest = tok[1:].split(']')
        chord = inner.split()
        tok = 'X' + rest
    dots = tok.count('.')
    tok = tok.replace('.', '')
    d = tok[-1]
    head = tok[:-1]
    dur = DUR[d] + (DUR[d] // 2 if dots else 0)
    if head == 'r':
        return {'rest': True, 'dur': dur, 'type': TYPE[d], 'dots': dots}
    pitches = chord if chord else [head]
    ps = []
    for p in pitches:
        step = p[0]
        alter = STEP_ALTER.get(p[1], 0) if len(p) > 2 else 0
        octave = int(p[-1])
        ps.append((step, alter, octave))
    return {'rest': False, 'pitches': ps, 'dur': dur, 'type': TYPE[d], 'dots': dots}

def note_xml(n, staff, voice):
    out = []
    if n['rest']:
        out.append(f"<note><rest/><duration>{n['dur']}</duration><voice>{voice}</voice><type>{n['type']}</type>{'<dot/>'*n['dots']}<staff>{staff}</staff></note>")
        return out
    for i, (s, a, o) in enumerate(n['pitches']):
        alter = f"<alter>{a}</alter>" if a else ""
        acc = {1: '<accidental>sharp</accidental>', -1: '<accidental>flat</accidental>'}.get(a, '')
        out.append(f"<note>{'<chord/>' if i else ''}<pitch><step>{s}</step>{alter}<octave>{o}</octave></pitch><duration>{n['dur']}</duration><voice>{voice}</voice><type>{n['type']}</type>{'<dot/>'*n['dots']}{acc}<staff>{staff}</staff></note>")
    return out

def score_xml(title, fifths, beats, beat_type, rh, lh=None):
    staves = 2 if lh else 1
    rh_m = [TOK.findall(m) for m in rh.split('|') if m.strip()]
    lh_m = [TOK.findall(m) for m in lh.split('|') if m.strip()] if lh else None
    xml = ['<?xml version="1.0" encoding="UTF-8"?>',
           '<score-partwise version="4.0"><work><work-title>%s</work-title></work>' % title,
           '<part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list><part id="P1">']
    mdur = DIV * 4 * beats // beat_type
    for i, toks in enumerate(rh_m):
        xml.append(f'<measure number="{i+1}">')
        if i == 0:
            clefs = '<clef number="1"><sign>G</sign><line>2</line></clef>' + ('<clef number="2"><sign>F</sign><line>4</line></clef>' if staves == 2 else '')
            xml.append(f'<attributes><divisions>{DIV}</divisions><key><fifths>{fifths}</fifths></key><time><beats>{beats}</beats><beat-type>{beat_type}</beat-type></time><staves>{staves}</staves>{clefs}</attributes>')
        tot = 0
        for t in toks:
            n = parse_tok(t); tot += n['dur']; xml += note_xml(n, 1, 1)
        assert tot == mdur, (title, i, 'RH', tot, mdur)
        if lh_m:
            xml.append(f'<backup><duration>{mdur}</duration></backup>')
            tot = 0
            for t in lh_m[i]:
                n = parse_tok(t); tot += n['dur']; xml += note_xml(n, 2, 2)
            assert tot == mdur, (title, i, 'LH', tot, mdur)
        xml.append('</measure>')
    xml.append('</part></score-partwise>')
    return '\n'.join(xml)

PIECES = {
    'k1-entchen': (0, 4, 4, "C4q D4q E4q F4q | G4h G4h | A4q A4q A4q A4q | G4w | A4q A4q A4q A4q | G4w | F4q F4q F4q F4q | E4h E4h | D4q D4q D4q D4q | C4w", None),
    'k1-haenschen': (0, 4, 4, "G4q E4q E4h | F4q D4q D4h | C4q D4q E4q F4q | G4q G4q G4h | G4q E4q E4h | F4q D4q D4h | C4q E4q G4q G4q | C4w", None),
    'k1-ode': (0, 4, 4, "E4q E4q F4q G4q | G4q F4q E4q D4q | C4q C4q D4q E4q | E4q. D4e D4h | E4q E4q F4q G4q | G4q F4q E4q D4q | C4q C4q D4q E4q | D4q. C4e C4h | D4q D4q E4q C4q | D4q E4e F4e E4q C4q | D4q E4e F4e E4q D4q | C4q D4q G3h | E4q E4q F4q G4q | G4q F4q E4q D4q | C4q C4q D4q E4q | D4q. C4e C4h", None),
    'k2-ode-gs': (0, 4, 4, "E4q E4q F4q G4q | G4q F4q E4q D4q | C4q C4q D4q E4q | E4q. D4e D4h | E4q E4q F4q G4q | G4q F4q E4q D4q | C4q C4q D4q E4q | D4q. C4e C4h",
                  "[C3 G3]w | [G2 G3]w | [A2 E3]h [F2 C3]h | [G2 D3]w | [C3 G3]w | [G2 G3]w | [A2 E3]h [F2 C3]h | [G2 D3]h [C3 G3]h"),
    'k2-walzer-f': (-1, 3, 4, "C5q A4q F4q | G4h. | Bb4q G4q E4q | F4h. | A4q C5q F5q | E5q D5q C5q | Bb4q A4q G4q | F4h.",
                    "F2q [A2 C3]q [A2 C3]q | C2q [Bb2 E3]q [Bb2 E3]q | C2q [Bb2 E3]q [Bb2 E3]q | F2q [A2 C3]q [A2 C3]q | F2q [A2 C3]q [A2 C3]q | C2q [G2 C3]q [G2 C3]q | C2q [Bb2 E3]q [Bb2 E3]q | F2h. "),
}

def random_piece(seed, fifths=1):
    rnd = random.Random(seed)
    scale = ['G3', 'A3', 'B3', 'C4', 'D4', 'E4', 'F#4', 'G4', 'A4', 'B4', 'C5', 'D5', 'E5', 'F#5', 'G5']
    rhythms = [['q', 'q', 'q', 'q'], ['h', 'q', 'q'], ['e', 'e', 'q', 'h'], ['q.', 'e', 'q', 'q'], ['q', 'rq', 'h'], ['e', 'e', 'e', 'e', 'h'], ['w']]
    idx = 7
    rh = []
    for m in range(8):
        toks = []
        for r in rnd.choice(rhythms) if m < 7 else ['w']:
            if r.startswith('r'):
                toks.append(r); continue
            idx = max(3, min(len(scale) - 1, idx + rnd.choice([-2, -1, -1, 1, 1, 2, 0])))
            toks.append(scale[idx] + r)
        rh.append(' '.join(toks))
    chords = {'G': '[G2 D3 G3]', 'C': '[C3 E3 G3]', 'D': '[D3 F#3 A3]', 'Em': '[E2 B2 E3]'}
    prog = ['G', 'C', 'D', 'G', 'Em', 'C', 'D', 'G']
    lh = [f"{chords[c]}h {chords[c]}h" if i < 7 else f"{chords[c]}w" for i, c in enumerate(prog)]
    return (fifths, 4, 4, ' | '.join(rh), ' | '.join(lh))

PIECES['k2-zufall-g-1'] = random_piece(1)
PIECES['k2-zufall-g-2'] = random_piece(2)

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
for name, (f, b, bt, rh, lh) in PIECES.items():
    open(os.path.join(out, name + '.musicxml'), 'w').write(score_xml(name, f, b, bt, rh, lh))
print('\n'.join(sorted(PIECES)))
