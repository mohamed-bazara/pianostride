#!/usr/bin/env python3
"""Builds the bundled piano sound bank (SF2) from the Salamander Grand recordings.

Source: Salamander Grand Piano V3 (Yamaha C5, Alexander Holm), CC BY 3.0,
https://freepats.zenvoid.org/Piano/acoustic-grand-piano.html
File: SalamanderGrandPianoV3+20161209_44khz16bit.tar.xz (unpacked).

Why a build of our own? The original has 16 velocity layers x 30 recordings of up to 30 s
(394 MB, SFZ). The Apple sampler loads only uncompressed SF2, and the file should stay below
100 MB (GitHub limit). Hence: 4 velocity layers, length shortened by range and faded out softly,
tuning from the "Retuned" version (Markus Fiedler), stereo stays.

Usage:
    python3 tools/piano-soundbank/build_sf2.py <Salamander folder> <target.sf2>
Standard library only (wave, struct, array).
"""
import array
import math
import os
import re
import struct
import sys
import wave

# Chosen velocity layers (Salamander v1…v16) and their MIDI velocity range.
LAYERS = [  # (layer, lovel, hivel)
    (4, 1, 48),
    (8, 49, 72),
    (11, 73, 100),
    (14, 101, 127),
]

# Length by range (seconds, including the fade-out) – low strings sound longer.
def kept_seconds(keycenter):
    if keycenter <= 47:   # up to B2
        return 6.5
    if keycenter <= 70:   # C3 … A#4
        return 5.0
    if keycenter <= 82:   # B4 … A#5
        return 3.5
    return 2.5

FADE_SECONDS = 0.6
# Raise the level: the Salamander recordings are ~6 dB quieter than the previous upright sound.
# Limited so that the loudest recording reaches at most -1 dBFS (see main).
TARGET_GAIN = 2.0
RELEASE_SECONDS = 0.9  # Decay after the release (Salamander SFZ: ampeg_release=1)


def parse_sfz(path):
    """Reads ranges, root key and fine tuning of the note zones (first <group>)."""
    regions = {}
    text = open(path, encoding="latin-1").read()
    groups = text.split("<group>")
    # Group 1: notes with a damper; group 2: highest strings without a damper (ampeg_release=5).
    notes_part = groups[1] + groups[2]
    for line in notes_part.splitlines():
        if "<region>" not in line:
            continue
        m = re.search(r"sample=\S*?\\?([A-G]#?\d)v(\d+)\.wav", line)
        if not m:
            continue
        name, layer = m.group(1), int(m.group(2))
        def opc(key, default=None):
            mm = re.search(r"\b" + key + r"=(-?\d+)", line)
            return int(mm.group(1)) if mm else default
        lokey, hikey = opc("lokey"), opc("hikey")
        center = opc("pitch_keycenter", None)
        if center is None:
            center = lokey + (hikey - lokey) // 2 if name != "C4" else 60
        regions[(name, layer)] = dict(lokey=lokey, hikey=hikey, center=center, tune=opc("tune", 0))
    return regions


def read_trimmed(path, seconds, gain=1.0):
    with wave.open(path, "rb") as w:
        assert w.getnchannels() == 2 and w.getsampwidth() == 2, path
        rate = w.getframerate()
        frames = min(w.getnframes(), int(seconds * rate))
        raw = w.readframes(frames)
    data = array.array("h")
    data.frombytes(raw)
    if sys.byteorder != "little":
        data.byteswap()
    if gain != 1.0:
        data = array.array("h", (max(-32768, min(32767, int(v * gain))) for v in data))
    left = data[0::2]
    right = data[1::2]
    # Soft fade-out (cosine) at the end, so that long notes don't break off.
    fade = min(frames, int(FADE_SECONDS * rate))
    for i in range(fade):
        g = 0.5 * (1 + math.cos(math.pi * (i + 1) / fade))
        idx = frames - fade + i
        left[idx] = int(left[idx] * g)
        right[idx] = int(right[idx] * g)
    return rate, left, right


def chunk(cid, payload):
    pad = b"\0" if len(payload) % 2 else b""
    return cid + struct.pack("<I", len(payload)) + payload + pad


def info_str(cid, text):
    """INFO text: null-terminated and padded to an even length (the size includes the padding)."""
    b = text.encode("ascii") + b"\0"
    if len(b) % 2:
        b += b"\0"
    return chunk(cid, b)


def list_chunk(kind, payload):
    return chunk(b"LIST", kind + payload)


def zstr(s, n):
    b = s.encode("ascii")[: n - 1]
    return b + b"\0" * (n - len(b))


def timecents(seconds):
    return int(round(1200 * math.log2(seconds)))


def main(src_dir, out_path):
    sfz = os.path.join(src_dir, "SalamanderGrandPianoV3Retuned.sfz")
    regions = parse_sfz(sfz)
    names = sorted({k[0] for k in regions}, key=lambda n: regions[(n, 1)]["center"])

    # Common gain (the same for all recordings, so that the dynamics are kept).
    peak = 1
    for name in names:
        for layer, _, _ in LAYERS:
            with wave.open(os.path.join(src_dir, "44.1khz16bit", f"{name}v{layer}.wav"), "rb") as w:
                a = array.array("h"); a.frombytes(w.readframes(w.getnframes()))
                peak = max(peak, max(abs(min(a)), max(a)))
    gain = min(TARGET_GAIN, 0.89 * 32767 / peak)
    print(f"Peak {20 * math.log10(peak / 32767):.1f} dBFS, gain {20 * math.log10(gain):+.1f} dB")

    smpl = bytearray()
    shdr = []      # (name, start, end, rate, key, corr, link, type)
    zones = []     # list of generator lists (one per zone)
    for name in names:
        for layer, lovel, hivel in LAYERS:
            r = regions[(name, layer)]
            wav = os.path.join(src_dir, "44.1khz16bit", f"{name}v{layer}.wav")
            rate, left, right = read_trimmed(wav, kept_seconds(r["center"]), gain)
            ids = []
            for side, data in (("L", left), ("R", right)):
                start = len(smpl) // 2
                smpl += data.tobytes()
                end = len(smpl) // 2
                smpl += b"\0" * (46 * 2)  # required zero samples after every sample
                ids.append(len(shdr))
                shdr.append([f"{name}v{layer}{side}", start, end, rate, r["center"], 0, 0,
                             4 if side == "L" else 2])
            shdr[ids[0]][6] = ids[1]
            shdr[ids[1]][6] = ids[0]
            for sid, pan in ((ids[0], -500), (ids[1], 500)):
                gens = [
                    (43, r["lokey"] | (r["hikey"] << 8)),   # keyRange (must come first)
                    (44, lovel | (hivel << 8)),             # velRange
                    (17, pan),                              # pan
                    (38, timecents(RELEASE_SECONDS if r["center"] < 89 else 1.6)),  # releaseVolEnv
                    (52, r["tune"]),                        # fineTune (cents)
                    (58, r["center"]),                      # overridingRootKey
                    (54, 0),                                # sampleModes: no loop
                    (53, sid),                              # sampleID (must come last)
                ]
                zones.append(gens)

    # --- pdta ---
    def gen_bytes(gens):
        out = bytearray()
        for op, amount in gens:
            if op in (43, 44):
                out += struct.pack("<HBB", op, amount & 0xFF, amount >> 8)
            elif amount < 0:
                out += struct.pack("<Hh", op, amount)
            else:
                out += struct.pack("<HH", op, amount)
        return bytes(out)

    # Preset: one zone → instrument 0.
    phdr = struct.pack("<20sHHHIII", zstr("Grand Piano", 20), 0, 0, 0, 0, 0, 0)
    phdr += struct.pack("<20sHHHIII", zstr("EOP", 20), 0, 0, 1, 0, 0, 0)
    pbag = struct.pack("<HH", 0, 0) + struct.pack("<HH", 1, 0)
    pmod = b"\0" * 10
    pgen = struct.pack("<HH", 41, 0) + struct.pack("<HH", 0, 0)

    inst = struct.pack("<20sH", zstr("Salamander Grand", 20), 0)
    inst += struct.pack("<20sH", zstr("EOI", 20), len(zones))
    ibag = bytearray()
    igen = bytearray()
    gi = 0
    for gens in zones:
        ibag += struct.pack("<HH", gi, 0)
        igen += gen_bytes(gens)
        gi += len(gens)
    ibag += struct.pack("<HH", gi, 0)
    igen += struct.pack("<HH", 0, 0)
    imod = b"\0" * 10

    shdr_b = bytearray()
    for name, start, end, rate, key, corr, link, typ in shdr:
        # No loop: loop points inside the sample are ignored with sampleModes=0.
        shdr_b += struct.pack("<20sIIIIIBbHH", zstr(name, 20), start, end, start + 8, end - 8,
                              rate, key, corr, link, typ)
    shdr_b += struct.pack("<20sIIIIIBbHH", zstr("EOS", 20), 0, 0, 0, 0, 0, 0, 0, 0, 0)

    info = (chunk(b"ifil", struct.pack("<HH", 2, 1))
            + info_str(b"isng", "EMU8000")
            + info_str(b"INAM", "Pianostride Grand")
            + info_str(b"IENG", "Alexander Holm (samples); Pianostride (selection)")
            + info_str(b"ICOP", "Salamander Grand Piano V3 by Alexander Holm, CC BY 3.0")
            + info_str(b"ICMT", "Reduced: 4 velocity layers, trimmed, retuned per Markus Fiedler."))
    sdta = chunk(b"smpl", bytes(smpl))
    pdta = (chunk(b"phdr", phdr) + chunk(b"pbag", pbag) + chunk(b"pmod", pmod) + chunk(b"pgen", pgen)
            + chunk(b"inst", inst) + chunk(b"ibag", bytes(ibag)) + chunk(b"imod", imod)
            + chunk(b"igen", bytes(igen)) + chunk(b"shdr", bytes(shdr_b)))
    body = b"sfbk" + list_chunk(b"INFO", info) + list_chunk(b"sdta", sdta) + list_chunk(b"pdta", pdta)
    with open(out_path, "wb") as f:
        f.write(b"RIFF" + struct.pack("<I", len(body)) + body)
    print(f"{out_path}: {len(names)} key zones × {len(LAYERS)} layers, {len(shdr)} samples, "
          f"{os.path.getsize(out_path) / 1e6:.1f} MB")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
