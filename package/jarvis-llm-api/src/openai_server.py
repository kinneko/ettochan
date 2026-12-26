# SPDX-License-Identifier: MIT (br2-jarvis)
"""OpenAI-compatible chat API for TinySwallow on axllm-p128 (no StackFlow).

  python3 openai_server.py [--port 8000] [--backend http://127.0.0.1:8090]

POST /v1/chat/completions (stream and non-stream), GET /v1/models. A stream comes a sentence at a time, or with
"split": "clause" in the request also in parts that end at a 、, for speech that starts sooner.
The model prefills at most PREFILL tokens (128) in one go, so the prompt is fitted into that window:
a long system prompt is replaced by SHORT_SYSTEM, older turns are dropped, and as a last resort the
start of the last user message is cut.
"""
import argparse
import http.client
import json
import logging
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
import sys
from urllib.parse import urlparse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # python3 -I does not add the script dir
from qwen_tokenizer import QwenTokenizer  # noqa: E402  (replaces transformers.AutoTokenizer)

MODEL_ID = "tinyswallow-1.5b-ax630c"
TOKENIZER_DIR = "/opt/jarvis/models/tinyswallow-1.5b-ax630c/tokenizer"
SHORT_SYSTEM = "あなたは日本語の音声アシスタントです。答えは1〜2文で短く丁寧にまとめます。記号や絵文字や箇条書きは使いません。"
MAX_SYSTEM_TOKENS = 48
DEFAULT_MAX_TOKENS = 256
MAX_REPLY_TOKENS = 80     # cap on max_tokens (2.8 token/s: about 30 s)
SENTENCE_ENDS = "。！？!?\n"
MIN_CLAUSE = 8            # "split": "clause" sends no piece shorter than this at a 、
log = logging.getLogger("tinyswallow-api")
tok = None
backend = None      # (host, port)
prefill = 128


def ids_of(messages):
    return tok.apply_chat_template(messages, add_generation_prompt=True)


def fit_prompt(messages):
    """Return (token_ids, note) fitting the single prefill window."""
    msgs = [{"role": m.get("role", "user"), "content": content_text(m.get("content"))} for m in messages]
    msgs = [m for m in msgs if m["role"] in ("system", "user", "assistant") and m["content"]]
    system = [m for m in msgs if m["role"] == "system"][:1]
    turns = [m for m in msgs if m["role"] != "system"]
    if not turns or turns[-1]["role"] != "user":
        turns.append({"role": "user", "content": "続けてください。"})
    notes = []
    if system and len(tok.encode(system[0]["content"])) > MAX_SYSTEM_TOKENS:
        system = [{"role": "system", "content": SHORT_SYSTEM}]
        notes.append("system->short")
    if not system:
        system = [{"role": "system", "content": SHORT_SYSTEM}]
    kept = [turns[-1]]
    for m in reversed(turns[:-1]):                 # add older turns while they fit
        if len(ids_of(system + [m] + kept)) > prefill:
            break
        kept.insert(0, m)
    while kept and kept[0]["role"] != "user":       # a conversation should start with a user turn
        kept.pop(0)
    if len(kept) < len(turns):
        notes.append(f"dropped {len(turns) - len(kept)} turns")
    ids = ids_of(system + kept)
    if len(ids) > prefill:                          # last user message alone is too long: keep its end
        text = kept[-1]["content"]
        while len(ids) > prefill and len(text) > 1:
            text = text[max(1, len(text) // 8):]
            ids = ids_of(system + [{"role": "user", "content": text}])
        notes.append("user message cut")
    return ids, ", ".join(notes)


def trim_to_sentence(text):
    """Cut text after its last sentence end; unchanged if it has none."""
    i = max(text.rfind(c) for c in SENTENCE_ENDS)
    return text[:i + 1].rstrip() if i >= 0 else text


def ready_part(text, sent, clauses):
    """What of text can be streamed when sent has been: whole sentences, or with clauses also parts up to a 、."""
    part = trim_to_sentence(text) if any(c in text for c in SENTENCE_ENDS) else ""
    if clauses:
        i = text.rfind("、") + 1
        if i > len(part) and i - max(len(sent), len(part)) >= MIN_CLAUSE:
            part = text[:i]
    return part


def content_text(c):
    if isinstance(c, str):
        return c
    if isinstance(c, list):   # OpenAI content parts
        return "".join(p.get("text", "") for p in c if isinstance(p, dict) and p.get("type") == "text")
    return "" if c is None else str(c)


def generate(ids, max_new):
    """Yield lists of new token ids from the backend; the final item is ("done", all_tokens)."""
    conn = http.client.HTTPConnection(*backend, timeout=600)
    try:
        conn.request("POST", "/generate", json.dumps({"token_ids": ids, "max_new_tokens": max_new}),
                     {"Content-Type": "application/json"})
        r = conn.getresponse()
        if r.status != 200:
            raise RuntimeError(f"backend {r.status}: {r.read()[:200]!r}")
        for line in r:
            if not line.strip():
                continue
            j = json.loads(line)
            if j.get("done"):
                yield ("done", j.get("tokens", []))
                return
            yield j.get("tokens", [])
    finally:
        conn.close()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        log.info("%s %s", self.address_string(), fmt % args)

    def _json(self, code, obj):
        b = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def _err(self, code, msg):
        self._json(code, {"error": {"message": msg, "type": "invalid_request_error"}})

    def do_GET(self):
        p = self.path.split("?")[0].rstrip("/")
        if p in ("/v1/models", "/models"):
            return self._json(200, {"object": "list", "data": [{"id": MODEL_ID, "object": "model", "created": 0,
                                                                 "owned_by": "local"}]})
        if p in ("", "/health"):
            return self._json(200, {"status": "ok"})
        self._err(404, "not found")

    def do_POST(self):
        p = self.path.split("?")[0].rstrip("/")
        if p not in ("/v1/chat/completions", "/chat/completions"):
            return self._err(404, "not found")
        try:
            req = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        except ValueError:
            return self._err(400, "invalid JSON")
        messages = req.get("messages") or []
        if not messages:
            return self._err(400, "messages is empty")
        max_new = int(req.get("max_tokens") or req.get("max_completion_tokens") or DEFAULT_MAX_TOKENS)
        max_new = max(1, min(max_new, MAX_REPLY_TOKENS))
        ids, note = fit_prompt(messages)
        cid, created = f"chatcmpl-{uuid.uuid4()}", int(time.time())
        log.info("chat: %d prompt tokens%s, max_new %d, stream %s", len(ids), f" ({note})" if note else "",
                 max_new, bool(req.get("stream")))
        t0 = time.time()
        if req.get("stream"):
            self._stream(ids, max_new, cid, created, t0, req.get("split") == "clause")
        else:
            self._whole(ids, max_new, cid, created, t0)

    def _whole(self, ids, max_new, cid, created, t0):
        try:
            toks = []
            for item in generate(ids, max_new):
                if isinstance(item, tuple):
                    toks = item[1]
        except Exception as e:
            log.exception("generation failed")
            return self._err(502, f"generation failed: {e}")
        toks = toks[:max_new]
        text = tok.decode(toks, skip_special_tokens=True).strip()
        if len(toks) >= max_new:
            text = trim_to_sentence(text)
        log.info("done: %d tokens in %.1fs%s", len(toks), time.time() - t0,
                 " (length, trimmed to sentence)" if len(toks) >= max_new else "")
        self._json(200, {"id": cid, "object": "chat.completion", "created": created, "model": MODEL_ID,
                         "choices": [{"index": 0, "message": {"role": "assistant", "content": text},
                                      "finish_reason": "length" if len(toks) >= max_new else "stop"}],
                         "usage": {"prompt_tokens": len(ids), "completion_tokens": len(toks),
                                   "total_tokens": len(ids) + len(toks)}})

    def _chunk(self, obj):
        data = b"data: " + json.dumps(obj, ensure_ascii=False).encode() + b"\n\n"
        self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
        self.wfile.flush()

    def _send_upto(self, base, text, sent):
        """Send the part of text beyond what was already sent (self._sent tracks it)."""
        self._sent = sent
        if text.endswith("\ufffd"):
            return
        if len(text) > len(sent) and text.startswith(sent):
            self._chunk({**base, "choices": [{"index": 0, "delta": {"content": text[len(sent):]},
                                              "finish_reason": None}]})
            self._sent = text

    def _stream(self, ids, max_new, cid, created, t0, clauses=False):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        base = {"id": cid, "object": "chat.completion.chunk", "created": created, "model": MODEL_ID}
        toks, sent, finish = [], "", "stop"
        try:
            self._chunk({**base, "choices": [{"index": 0, "delta": {"role": "assistant"}, "finish_reason": None}]})
            for item in generate(ids, max_new):
                if isinstance(item, tuple):
                    break
                toks.extend(item)
                if len(toks) >= max_new:
                    toks, finish = toks[:max_new], "length"
                text = tok.decode(toks, skip_special_tokens=True)
                if text.endswith("�"):           # incomplete UTF-8 sequence: wait for more tokens
                    continue
                text = text.lstrip()
                if finish == "length":
                    break
                self._send_upto(base, ready_part(text, sent, clauses), sent)
                sent = self._sent
            text = tok.decode(toks, skip_special_tokens=True).strip().rstrip("\ufffd")
            if finish == "length":
                text = trim_to_sentence(text)     # drop the unfinished last sentence
            self._send_upto(base, text, sent)
            self._chunk({**base, "choices": [{"index": 0, "delta": {}, "finish_reason": finish}]})
            data = b"data: [DONE]\n\n"
            self.wfile.write(b"%x\r\n%s\r\n0\r\n\r\n" % (len(data), data))
            self.wfile.flush()
            log.info("done: %d tokens in %.1fs%s", len(toks), time.time() - t0,
                     " (length, trimmed to sentence)" if finish == "length" else "")
        except (BrokenPipeError, ConnectionResetError):
            log.info("client disconnected after %d tokens", len(toks))
        except Exception:
            log.exception("stream failed")
            self.close_connection = True


def main():
    global tok, backend, prefill, MODEL_ID
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="0.0.0.0")
    ap.add_argument("--port", type=int, default=8000)
    ap.add_argument("--backend", default="http://127.0.0.1:8090")
    ap.add_argument("--tokenizer", default=TOKENIZER_DIR)
    ap.add_argument("--model-id", default=MODEL_ID)
    a = ap.parse_args()
    MODEL_ID = a.model_id
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    u = urlparse(a.backend)
    backend = (u.hostname, u.port or 80)
    tok = QwenTokenizer(a.tokenizer)
    for i in range(120):                              # wait for axllm-p128 to finish loading
        try:
            c = http.client.HTTPConnection(*backend, timeout=5)
            c.request("GET", "/info")
            prefill = json.loads(c.getresponse().read())["prefill_token_num"]
            break
        except OSError:
            time.sleep(2)
    log.info("ready: model %s, prefill window %d tokens, backend %s, listening on %s:%d",
             MODEL_ID, prefill, a.backend, a.host, a.port)
    ThreadingHTTPServer((a.host, a.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
