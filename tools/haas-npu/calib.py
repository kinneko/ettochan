#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0 (br2-jarvis)
"""Make the calibration data that Pulsar2 needs to quantise the encoder, from speech recordings.

  calib.py mel --repo <Haas-ASR> --nemo <Haas-ja-v1.5.nemo> --wavs <folder of 16 kHz mono .wav> --out <dir>
      <dir>/calib/{mel,attn_mask,frame_mask}.tar (needs torch and soundfile)
  calib.py hidden --out <dir>
      <dir>/calib/{h1,h2}.tar: what parts 1 and 2 (<dir>/onnx/s1.onnx, s2.onnx) make of them (needs onnxruntime)

It takes 32 recordings, every third one by name.
"""
import argparse
import io
import sys
import tarfile
from pathlib import Path

import numpy as np

T_MEL, T_ENC, COUNT, STEP = 1000, 125, 32, 3
MASKED = -1e4     # not -1e9: the range has to survive quantisation


def write(path, arrays):
    with tarfile.open(path, "w") as t:
        for i, v in enumerate(arrays):
            b = io.BytesIO()
            np.save(b, np.ascontiguousarray(v))
            z = tarfile.TarInfo(f"{i:03}.npy")
            z.size = b.tell()
            b.seek(0)
            t.addfile(z, b)
    print("wrote", path, len(arrays), arrays[0].shape, flush=True)


def read(path):
    with tarfile.open(path) as t:
        return [np.load(io.BytesIO(t.extractfile(n).read())) for n in sorted(t.getnames())]


def mel(a):
    import soundfile
    import torch
    sys.path.insert(0, str(a.repo))
    from ondevice.reference import load
    m = load(a.nemo)
    wavs = sorted(a.wavs.glob("*.wav"))[::STEP][:COUNT]
    if len(wavs) < COUNT:
        sys.exit(f"{a.wavs}: {COUNT * STEP} .wav files are needed")
    out = {"mel": [], "attn_mask": [], "frame_mask": []}
    for w in wavs:
        audio, rate = soundfile.read(w, dtype="float32")
        if rate != 16000 or audio.ndim != 1:
            sys.exit(f"{w}: 16 kHz mono only")
        with torch.no_grad():
            f = np.asarray(m.features(audio), dtype=np.float32)[:, :T_MEL]
        n = -(-f.shape[1] // 8)
        x = np.zeros((1, 128, T_MEL), np.float32)
        x[0, :, :f.shape[1]] = f
        attn = np.zeros((1, 1, T_ENC, T_ENC), np.float32)
        attn[..., n:] = MASKED
        frame = np.zeros((1, T_ENC, 1), np.float32)
        frame[:, :n] = 1
        for k, v in zip(out, (x, attn, frame)):
            out[k].append(v)
    (a.out / "calib").mkdir(parents=True, exist_ok=True)
    for k, v in out.items():
        write(a.out / f"calib/{k}.tar", v)


def hidden(a):
    import onnxruntime
    c = a.out / "calib"
    x, attn, frame = read(c / "mel.tar"), read(c / "attn_mask.tar"), read(c / "frame_mask.tar")
    for i, (src, dst) in enumerate([("mel", "h1"), ("h1", "h2")], 1):
        s = onnxruntime.InferenceSession(str(a.out / f"onnx/s{i}.onnx"), providers=["CPUExecutionProvider"])
        x = [s.run(None, {src: v, "attn_mask": m, "frame_mask": f})[0] for v, m, f in zip(x, attn, frame)]
        del s
        write(c / f"{dst}.tar", x)


ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
sub = ap.add_subparsers(dest="what", required=True)
p = sub.add_parser("mel")
p.add_argument("--repo", type=Path, required=True)
p.add_argument("--nemo", type=Path, required=True)
p.add_argument("--wavs", type=Path, required=True)
p.add_argument("--out", type=Path, required=True)
p = sub.add_parser("hidden")
p.add_argument("--out", type=Path, required=True)
a = ap.parse_args()
{"mel": mel, "hidden": hidden}[a.what](a)
