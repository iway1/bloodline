#!/usr/bin/env python3
"""Makes the example's music out of nothing but arithmetic: drums.m4a and chords.m4a. Needs numpy and ffmpeg."""
import os, subprocess, numpy as np
RATE, BEAT, LONG = 48000, 0.6, 14.4
here = os.path.dirname(os.path.abspath(__file__)); rng = np.random.default_rng(7); n = int(RATE * LONG)
def put(track, at, sound, gain=1.0, pan=0.0):
    i = int(at * RATE); s = sound[: max(0, n - i)] * gain
    track[i:i + len(s), 0] += s * (1 - max(pan, 0)); track[i:i + len(s), 1] += s * (1 + min(pan, 0))
def time(s): return np.arange(int(s * RATE)) / RATE
def kick(): t = time(0.4); return np.sin(2 * np.pi * (48 * t + 9 * (1 - np.exp(-t * 38)))) * np.exp(-t * 9)
def snare(): t = time(0.25); return (rng.standard_normal(len(t)) * np.exp(-t * 22) * 0.55 + np.sin(2 * np.pi * 185 * t) * np.exp(-t * 26) * 0.6)
def hat(long): t = time(0.12); s = rng.standard_normal(len(t)); return np.diff(s, prepend=0) * np.exp(-t * (24 if long else 75)) * 0.4
drums = np.zeros((n, 2)); beats = int(LONG / BEAT)
for b in range(beats):
    if b >= beats - 1: break
    put(drums, b * BEAT, kick(), 0.8)
    if b % 4 == 3: put(drums, (b + 0.75) * BEAT, kick(), 0.5)
    if b % 2 == 1 and b >= 4: put(drums, b * BEAT, snare(), 0.5)
    for k in range(4):
        if b >= 2: put(drums, (b + k / 4) * BEAT, hat(k == 2), 0.30 if k % 2 == 0 else 0.16, 0.3)
put(drums, (beats - 1) * BEAT, kick(), 0.9)
chords = np.zeros((n, 2)); roots = [(57, 60, 64, 67), (53, 57, 60, 64), (48, 55, 60, 64), (55, 59, 62, 66)]
def hertz(m): return 440 * 2 ** ((m - 69) / 12)
for c in range(int(LONG / (BEAT * 4)) + 1):
    notes = roots[c % 4]; t = time(BEAT * 4 + 0.5); shape = np.minimum(t / 0.05, 1) * np.exp(-t * 0.8)
    for k, m in enumerate(notes):
        s = sum(np.sin(2 * np.pi * hertz(m) * h * t * (1 + 0.0015 * k)) / h ** 1.7 for h in range(1, 9)) * shape
        put(chords, c * BEAT * 4, s, 0.075, (k - 1.5) / 3)
    t = time(BEAT * 0.9)
    for e in range(8):
        put(chords, (c * 4 + e * 0.5) * BEAT, np.tanh(2 * np.sin(2 * np.pi * hertz(notes[0] - 24) * t)) * np.exp(-t * 6), 0.18)
        m = notes[(e * 3) % 4] + 12; put(chords, (c * 4 + e * 0.5) * BEAT, np.sin(2 * np.pi * hertz(m) * t) * np.exp(-t * 12), 0.09, 0.5 if e % 2 else -0.5)
end = np.minimum(1, (LONG - np.arange(n) / RATE) / 0.8)[:, None]
for name, x in (("drums", drums), ("chords", chords)):
    raw = (np.clip(x * end, -1, 1) * 32767).astype("<i2").tobytes()
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "s16le", "-ar", str(RATE), "-ac", "2", "-i", "-", "-c:a", "aac", "-b:a", "128k", "-bitexact", os.path.join(here, name + ".m4a")], input=raw, check=True)
