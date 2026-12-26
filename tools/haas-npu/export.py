#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0 (br2-jarvis; follows ondevice/onnx/export.py of Haas-ASR)
"""Export Haas-ja-v1.5 for the Module LLM.

  export.py --repo <Haas-ASR> --nemo <Haas-ja-v1.5.nemo> --out <dir> [tables | encoder]

tables    <dir>/model/{dec.bin,mel.bin,tokens.tsv}: decoder weights, mel window and filterbank, vocabulary
encoder   <dir>/onnx/s{1,2,3}_raw.onnx: the 24 encoder layers in three static parts of 8 (10 s of audio)
          s1: mel -> h1, s2: h1 -> h2, s3: h2 -> encoded_projected; each also takes attn_mask and frame_mask
Default: both.
"""
import argparse
import gc
import sys
from pathlib import Path

import numpy as np
import torch

T_MEL, T_ENC, LAYERS = 1000, 125, 8


def tables(m, out):
    out.mkdir(parents=True, exist_ok=True)
    p = [m.prednet.embed.weight]
    for l, n in zip(m.prednet.layers, m.prednet.norms):
        p += [n.weight, n.bias, l.q_proj.weight, l.k_proj.weight, l.v_proj.weight, l.q_conv1d.weight, l.k_conv1d.weight,
              l.v_conv1d.weight, l.f_proj[0].weight, l.f_proj[1].weight, l.b_proj.weight, l.A_log, l.dt_bias,
              l.g_proj[0].weight, l.g_proj[1].weight, l.g_proj[1].bias, l.o_norm.weight, l.o_proj.weight]
    p += [m.prednet.final_norm.weight, m.prednet.final_norm.bias, m.joint_pred.weight, m.joint_pred.bias,
          m.joint_out.weight, m.joint_out.bias]
    np.concatenate([x.detach().float().numpy().ravel() for x in p]).astype("<f4").tofile(out / "dec.bin")
    f = m.preprocessor.featurizer
    window, bank = f.window.numpy(), f.fb.numpy().reshape(128, 257)
    np.concatenate([window.ravel(), bank.ravel()]).astype("<f4").tofile(out / "mel.bin")

    def kind(i):
        return 6 if m.sp.is_byte(i) else 3 if m.sp.is_control(i) else 2 if m.sp.is_unknown(i) else 1
    assert not any("\n" in v for v in m.vocab)
    (out / "tokens.tsv").write_text("".join(f"{kind(i)}\t{v}\n" for i, v in enumerate(m.vocab)), encoding="utf-8")
    print("wrote", out, flush=True)


def encoder(m, out):
    from ondevice.onnx import export as ex

    def conv_forward(self, x, frame_mask=None):     # padding set to 0 before the depthwise convolution, as NeMo does
        a, gate = self.pw1(x).chunk(2, dim=-1)
        h = a * torch.sigmoid(gate)
        if frame_mask is not None:
            h = h * frame_mask
        return self.pw2(torch.nn.functional.silu(self.dw(h.transpose(1, 2))).transpose(1, 2))
    ex._FastConvModule.forward = conv_forward
    e = ex.FastOnnxEncoderExport(m, streaming=True, include_conv_mask=False).eval()

    class Part(torch.nn.Module):
        def __init__(self, i):
            super().__init__()
            self.i, self.layers, self.scale = i, e.layers[LAYERS * i:LAYERS * (i + 1)], e.xscale
            if i == 0:
                self.sub = e.sub
            if i == 2:
                self.project = e.project
            self.register_buffer("pos", e.pe[:, e.pe_center - T_ENC + 1:e.pe_center + T_ENC].clone())

        def forward(self, x, attn_mask, frame_mask):
            if self.i == 0:
                x = self.sub(x) * self.scale
            for l in self.layers:
                x = l(x, self.pos, attn_mask, frame_mask)
            return self.project(x) if self.i == 2 else x

    assert len(e.layers) == 3 * LAYERS
    out.mkdir(parents=True, exist_ok=True)
    names = ["mel", "h1", "h2", "encoded_projected"]
    with torch.no_grad():
        for i in range(3):
            x = torch.zeros(1, 128, T_MEL) if i == 0 else torch.zeros(1, T_ENC, 1024)
            f = out / f"s{i + 1}_raw.onnx"
            torch.onnx.export(Part(i).eval(), (x, torch.zeros(1, 1, T_ENC, T_ENC), torch.ones(1, T_ENC, 1)), str(f),
                              dynamo=False, opset_version=17, input_names=[names[i], "attn_mask", "frame_mask"],
                              output_names=[names[i + 1]])
            print("wrote", f, flush=True)
            gc.collect()


ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument("--repo", type=Path, required=True)
ap.add_argument("--nemo", type=Path, required=True)
ap.add_argument("--out", type=Path, required=True)
ap.add_argument("what", nargs="?", choices=["tables", "encoder"])
a = ap.parse_args()
sys.path.insert(0, str(a.repo))
from ondevice.reference import load  # noqa: E402

model = load(a.nemo)
if a.what != "encoder":
    tables(model, a.out / "model")
if a.what != "tables":
    encoder(model, a.out / "onnx")
