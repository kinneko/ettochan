"""Minimal Qwen2 (byte-level BPE) tokenizer that reads a Hugging Face tokenizer.json.

Replaces transformers.AutoTokenizer for the Jarvis LLM API so the image needs only the
`regex` module (for the \\p{L} / \\p{N} classes of the Qwen2 pre-tokenizer).

Supported: NFC normalizer, Split(regex, Isolated) + ByteLevel(use_regex=False) pre-tokenizer,
BPE model (no byte_fallback, no dropout), ByteLevel decoder, added tokens (split before
normalization), and the ChatML chat template of Qwen2 / TinySwallow without tools.

  tok = QwenTokenizer("/path/to/tokenizer")      # directory holding tokenizer.json
  ids = tok.apply_chat_template(messages, add_generation_prompt=True)
  tok.encode("text") / tok.decode(ids, skip_special_tokens=True)

SPDX-License-Identifier: MIT
"""
import json
import os
import unicodedata

import regex

DEFAULT_SYSTEM = "あなたは、Sakana AI株式会社が開発したTinySwallowです。小型ながら、誠実で優秀なアシスタントです。"


def _bytes_to_unicode():
    bs = list(range(ord("!"), ord("~") + 1)) + list(range(ord("¡"), ord("¬") + 1)) + list(range(ord("®"), ord("ÿ") + 1))
    cs = bs[:]
    n = 0
    for b in range(256):
        if b not in bs:
            bs.append(b)
            cs.append(256 + n)
            n += 1
    return dict(zip(bs, map(chr, cs)))


class QwenTokenizer:
    def __init__(self, path, default_system=DEFAULT_SYSTEM):
        if os.path.isdir(path):
            path = os.path.join(path, "tokenizer.json")
        with open(path, encoding="utf-8") as f:
            t = json.load(f)
        m = t["model"]
        if m.get("type") != "BPE" or m.get("byte_fallback") or m.get("dropout"):
            raise ValueError("unsupported tokenizer model")
        self.vocab = m["vocab"]
        merges = m["merges"]
        self.ranks = {}
        for i, mg in enumerate(merges):
            a, b = mg.split(" ", 1) if isinstance(mg, str) else mg
            self.ranks[(a, b)] = i
        self.ignore_merges = bool(m.get("ignore_merges"))
        self.id_to_tok = {v: k for k, v in self.vocab.items()}
        self.added = {}            # content -> id
        self.special_ids = set()
        for a in t.get("added_tokens", []):
            self.added[a["content"]] = a["id"]
            self.id_to_tok[a["id"]] = a["content"]
            if a.get("special"):
                self.special_ids.add(a["id"])
        self.added_ids = set(self.added.values())
        self.nfc = (t.get("normalizer") or {}).get("type") == "NFC"
        pat = None
        for p in (t.get("pre_tokenizer") or {}).get("pretokenizers", []):
            if p.get("type") == "Split":
                pat = p["pattern"]["Regex"]
        if pat is None:
            raise ValueError("pre_tokenizer Split regex not found")
        self.pre = regex.compile(pat)
        # longest first so that e.g. <|im_end|> wins over a shorter prefix
        alts = sorted(self.added, key=len, reverse=True)
        self.added_re = regex.compile("|".join(regex.escape(a) for a in alts)) if alts else None
        self.b2u = _bytes_to_unicode()
        self.u2b = {v: k for k, v in self.b2u.items()}
        self.cache = {}
        self.default_system = default_system
        self.eos_token_id = self.added.get("<|im_end|>")

    # --- encode ---
    def _bpe(self, word):
        if word in self.cache:
            return self.cache[word]
        if self.ignore_merges and word in self.vocab:
            return [word]
        parts = list(word)
        while len(parts) > 1:
            best, bi = None, -1
            for i in range(len(parts) - 1):
                r = self.ranks.get((parts[i], parts[i + 1]))
                if r is not None and (best is None or r < best):
                    best, bi = r, i
            if best is None:
                break
            a, b = parts[bi], parts[bi + 1]
            out, i = [], 0
            while i < len(parts):         # merge every occurrence of the best pair, left to right
                if i < len(parts) - 1 and parts[i] == a and parts[i + 1] == b:
                    out.append(a + b)
                    i += 2
                else:
                    out.append(parts[i])
                    i += 1
            parts = out
        if len(self.cache) < 100000:
            self.cache[word] = parts
        return parts

    def _encode_plain(self, text, out):
        if self.nfc:
            text = unicodedata.normalize("NFC", text)
        for piece in self.pre.findall(text):
            word = "".join(self.b2u[b] for b in piece.encode("utf-8"))
            for p in self._bpe(word):
                out.append(self.vocab[p])

    def encode(self, text):
        out = []
        pos = 0
        if self.added_re is not None:
            for mt in self.added_re.finditer(text):
                if mt.start() > pos:
                    self._encode_plain(text[pos:mt.start()], out)
                out.append(self.added[mt.group(0)])
                pos = mt.end()
        if pos < len(text):
            self._encode_plain(text[pos:], out)
        return out

    # --- decode ---
    def decode(self, ids, skip_special_tokens=False):
        out, buf = [], bytearray()
        for i in ids:
            if i in self.added_ids:
                if skip_special_tokens and i in self.special_ids:
                    continue
                if buf:
                    out.append(buf.decode("utf-8", errors="replace"))
                    buf = bytearray()
                out.append(self.id_to_tok[i])
                continue
            tk = self.id_to_tok.get(i)
            if tk is None:
                continue
            buf.extend(self.u2b[c] for c in tk)
        if buf:
            out.append(buf.decode("utf-8", errors="replace"))
        return "".join(out)

    # --- chat template (Qwen2 / TinySwallow ChatML, no tools) ---
    def chat_text(self, messages, add_generation_prompt=True):
        s = []
        if messages and messages[0]["role"] == "system":
            s.append("<|im_start|>system\n" + messages[0]["content"] + "<|im_end|>\n")
        else:
            s.append("<|im_start|>system\n" + self.default_system + "<|im_end|>\n")
        for n, m in enumerate(messages):
            role = m["role"]
            if role == "user" or (role == "system" and n > 0) or role == "assistant":
                s.append("<|im_start|>" + role + "\n" + m["content"] + "<|im_end|>\n")
        if add_generation_prompt:
            s.append("<|im_start|>assistant\n")
        return "".join(s)

    def apply_chat_template(self, messages, add_generation_prompt=True, tokenize=True):
        text = self.chat_text(messages, add_generation_prompt)
        return self.encode(text) if tokenize else text
