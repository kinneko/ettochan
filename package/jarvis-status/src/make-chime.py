#!/usr/bin/env python3
# SPDX-License-Identifier: MIT (br2-jarvis)
"""Generate the Jarvis boot chime (jarvis-chime.wav): three rising bell-like notes.
Pure synthesis, no samples. Format matches the Module LLM codec path used by the
M5Stack image: 32 kHz, 16-bit, stereo.   usage: make-chime.py out.wav"""
import math, struct, sys, wave

SR = 32000
NOTES = [(0.00, 659.26), (0.16, 880.00), (0.32, 1318.51)]   # E5, A5, E6
LEN = 1.4
PEAK = 0.45                                                 # about -7 dBFS

n = int(SR * LEN)
buf = [0.0] * n
for start, f in NOTES:
    s0 = int(start * SR)
    for i in range(n - s0):
        t = i / SR
        env = min(1.0, t / 0.004) * math.exp(-t * 4.0)     # 4 ms attack, bell decay
        v = (math.sin(2 * math.pi * f * t)
             + 0.30 * math.sin(2 * math.pi * 2 * f * t) * math.exp(-t * 6.0)
             + 0.12 * math.sin(2 * math.pi * 3.01 * f * t) * math.exp(-t * 9.0))
        buf[s0 + i] += env * v
fade = int(0.05 * SR)                                       # avoid a click at the end
for i in range(fade):
    buf[n - 1 - i] *= i / fade
m = max(abs(x) for x in buf)
frames = bytearray()
for x in buf:
    s = int(round(x / m * PEAK * 32767))
    frames += struct.pack("<hh", s, s)
with wave.open(sys.argv[1], "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(bytes(frames))
