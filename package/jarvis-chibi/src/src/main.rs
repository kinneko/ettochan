// SPDX-License-Identifier: Apache-2.0 (br2-jarvis; see NOTICE)
//! OpenAI-compatible speech servers for the Module LLM:
//!
//!   jarvis-chibi tts [--models <dir>] [--host 0.0.0.0] [--port 8001] [--threads N] [--voice mio] [--reader lexibit|yomi] [--speed S] [--semitones P]
//!       POST /v1/audio/speech          model, input, voice, speed, response_format pcm (24 kHz s16le mono, sent while
//!                                      it is made) or wav
//!   jarvis-chibi asr [--models <dir>] [--host 0.0.0.0] [--port 8002] [--threads N]
//!       POST /v1/audio/transcriptions  multipart: file (WAV), response_format json | text | verbose_json
//!   both: GET /v1/models, /health
//!   jarvis-chibi say <text> <out.wav>  and  jarvis-chibi hear <in.wav>...   the same without a server
//!   jarvis-chibi read [--reader R]     lines of stdin -> what the voice model is given for them
mod asr;
mod audio;
mod engine;
#[allow(dead_code)]
mod frontend;
mod http;
mod lexibit;
mod text;

use std::io;
use std::net::TcpListener;
use std::sync::{Mutex, MutexGuard};
use std::time::Instant;

use serde_json::{Value, json};

use asr::Asr;
use engine::{Aligned, Engine, Reader};
use http::{Reply, Request};

const MAX_INPUT_CHARS: usize = 4096;
/// Below this peak (-50 dBFS) there is no speech to recognise.
const SILENCE_PEAK: f32 = 0.003_162_3;
/// Longer audio is recognised in pieces.
const MAX_PIECE: usize = 20 * 16000;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// A voice's pace and pitch at speed 1. mio's were chosen by ear on the THINKLET (2026-12-22).
#[derive(Clone, Copy)]
struct Style {
    speed: f32,
    semitones: f32,
}

struct Tts {
    engine: Mutex<Engine>,
    voices: Vec<String>,
    rate: u32,
    voice: usize,
    speed: Option<f32>,
    semitones: Option<f32>,
}

impl Tts {
    fn style(&self, voice: usize) -> Style {
        let d = if self.voices[voice] == "mio" { Style { speed: 0.9, semitones: -2.0 } } else { Style { speed: 1.0, semitones: 0.0 } };
        Style { speed: self.speed.unwrap_or(d.speed), semitones: self.semitones.unwrap_or(d.semitones) }
    }

    /// The voice a request means: by its "voice", else by its "model" (chibi-tts-<voice>); the names of the nonkiTTS
    /// server this replaces still work, and any other name (OpenAI's "alloy") gives the default voice.
    fn pick(&self, voice: &str, model: &str) -> usize {
        let named = |n: &str| {
            let n = n.strip_prefix("chibi-tts-").or(n.strip_prefix("nonkitts-")).unwrap_or(n);
            let n = match n {
                "female2" => "mio",
                "man2" => "yamato",
                n => n,
            };
            self.voices.iter().position(|v| v == n)
        };
        named(voice).or_else(|| named(model)).unwrap_or(self.voice)
    }

    /// Gives `on_audio` the audio piece by piece. The engine is free for others between pieces.
    fn speak(&self, input: &str, voice: usize, speed: f32, short_first: bool, on_audio: &mut dyn FnMut(Vec<f32>) -> io::Result<()>) -> Result<(), String> {
        let st = self.style(voice);
        let speed = (st.speed * speed).clamp(0.25, 4.0);
        let mut give = |a: Vec<f32>| on_audio(a).map_err(|e| format!("client: {e}"));
        if let Some(r) = text::reading(input) {
            let e = lock(&self.engine);
            let a = e.synthesize(&e.reading_utterances(&r, "。")?, voice, speed, st.semitones)?;
            drop(e);
            return give(a);
        }
        for (i, s) in text::sentences(input).iter().enumerate() {
            let pieces = if i == 0 && short_first { text::first_pieces(s) } else { vec![s.clone()] };
            for p in pieces {
                let e = lock(&self.engine);
                let a = e.synthesize(&e.utterances(&p), voice, speed, st.semitones)?;
                drop(e);
                if !a.is_empty() {
                    give(a)?;
                }
            }
        }
        Ok(())
    }

    fn handle(&self, q: &Request, r: &mut Reply) -> io::Result<()> {
        let v: Value = match serde_json::from_slice(&q.body) {
            Ok(v @ Value::Object(_)) => v,
            _ => return r.error(400, "invalid JSON body"),
        };
        let field = |k: &str| v[k].as_str().unwrap_or("").trim();
        let input = field("input");
        if input.is_empty() {
            return r.error(400, "input is empty");
        }
        if input.chars().count() > MAX_INPUT_CHARS {
            return r.error(400, &format!("input longer than {MAX_INPUT_CHARS} characters"));
        }
        let speed = match &v["speed"] {
            Value::Null => 1.0,
            s => match s.as_f64() {
                Some(s) if (0.25..=4.0).contains(&s) => s as f32,
                _ => return r.error(400, "speed must be 0.25 to 4"),
            },
        };
        let format = match field("response_format") {
            "" => "pcm",
            f => f,
        };
        if !["pcm", "wav"].contains(&format) {
            return r.error(400, &format!("response_format {format} not supported (pcm, wav)"));
        }
        let voice = self.pick(field("voice"), field("model"));
        let t = Instant::now();
        let ms = || t.elapsed().as_millis();
        let (mut samples, mut first) = (0usize, None);
        let mut started = false;
        let done = if format == "pcm" {
            self.speak(input, voice, speed, true, &mut |a| {
                first.get_or_insert_with(ms);
                samples += a.len();
                if !started {
                    started = true;
                    r.start("audio/pcm")?;
                }
                r.chunk(&audio::pcm16(&a))
            })
        } else {
            let mut all = Vec::new();
            self.speak(input, voice, speed, false, &mut |a| {
                all.extend(a);
                Ok(())
            })
            .map(|()| {
                samples = all.len();
                all
            })
            .and_then(|all| if all.is_empty() { Ok(()) } else { r.send(200, "audio/wav", &audio::wav(&all, self.rate)).map_err(|e| format!("client: {e}")) })
        };
        println!(
            "tts {} {} chars -> {:.2} s audio in {} ms (first {} ms): {}",
            self.voices[voice],
            input.chars().count(),
            samples as f64 / self.rate as f64,
            ms(),
            first.unwrap_or_else(ms),
            input.chars().take(40).collect::<String>().replace('\n', " ")
        );
        match done {
            Ok(()) if started => r.finish(),
            Ok(()) if samples == 0 => r.error(400, "nothing to read in the input"),
            Ok(()) => Ok(()),
            // Too late for an error answer: cut the connection, so that the client sees that the audio is not whole.
            Err(e) if started || e.starts_with("client: ") => Err(io::Error::other(e)),
            Err(e) => r.error(500, &format!("synthesis failed: {e}")),
        }
    }
}

struct Heard {
    text: String,
    kana: String,
    seconds: f64,
    ms: f64,
}

fn recognize(asr: &Mutex<Asr>, x: &[f32]) -> Heard {
    let mut h = Heard { text: String::new(), kana: String::new(), seconds: x.len() as f64 / 16000.0, ms: 0.0 };
    for p in audio::pieces(x, MAX_PIECE) {
        if p.iter().fold(0f32, |m, v| m.max(v.abs())) < SILENCE_PEAK {
            continue;
        }
        let r = lock(asr).recognize(p);
        h.ms += r.ms;
        // Noise gives a lone 。 at times: no text.
        if r.text.chars().any(char::is_alphanumeric) {
            h.text.push_str(r.text.trim());
            h.kana.push_str(&r.kana);
        }
    }
    h
}

fn transcribe(asr: &Mutex<Asr>, q: &Request, r: &mut Reply) -> io::Result<()> {
    let ctype = q.header("content-type").unwrap_or("");
    let fields = if ctype.to_ascii_lowercase().starts_with("multipart/") {
        match http::multipart(ctype, &q.body) {
            Ok(f) => f,
            Err(e) => return r.error(400, &e),
        }
    } else {
        vec![("file".to_string(), q.body.clone())]
    };
    let field = |k: &str| fields.iter().find(|(n, _)| n == k).map(|(_, v)| v.as_slice()).unwrap_or(b"");
    if field("file").is_empty() {
        return r.error(400, "file is required");
    }
    let x = match audio::decode(field("file")) {
        Ok(x) => x,
        Err(e) => return r.error(400, &e),
    };
    let h = recognize(asr, &x);
    println!("asr {:.2} s -> {:.0} ms: {} ({})", h.seconds, h.ms, h.text, h.kana);
    match String::from_utf8_lossy(field("response_format")).trim() {
        "" | "json" => r.json(200, &json!({"text": h.text})),
        "text" => r.send(200, "text/plain; charset=utf-8", format!("{}\n", h.text).as_bytes()),
        "verbose_json" => r.json(200, &json!({
            "task": "transcribe", "language": "ja", "duration": h.seconds, "text": h.text, "kana": h.kana,
            "segments": [{"id": 0, "start": 0.0, "end": h.seconds, "text": h.text}]
        })),
        f => r.error(400, &format!("response_format {f} not supported (json, text, verbose_json)")),
    }
}

struct Args {
    models: String,
    host: String,
    port: Option<u16>,
    threads: usize,
    voice: String,
    reader: String,
    speed: Option<f32>,
    semitones: Option<f32>,
    rest: Vec<String>,
}

fn args(list: &[String]) -> Result<Args, String> {
    let mut a = Args {
        models: "/opt/jarvis/chibi".into(),
        host: "0.0.0.0".into(),
        port: None,
        threads: 0,
        voice: "mio".into(),
        reader: "lexibit".into(),
        speed: None,
        semitones: None,
        rest: Vec::new(),
    };
    let mut it = list.iter();
    while let Some(k) = it.next() {
        if !k.starts_with("--") {
            a.rest.push(k.clone());
            continue;
        }
        let v = it.next().ok_or(format!("{k} needs a value"))?;
        let number = || v.parse::<f32>().ok().filter(|v| v.is_finite()).ok_or(format!("{k}: {v} is not a number"));
        match k.as_str() {
            "--models" => a.models = v.clone(),
            "--host" => a.host = v.clone(),
            "--port" => a.port = Some(v.parse().map_err(|_| format!("bad port {v}"))?),
            "--threads" => a.threads = v.parse().map_err(|_| format!("bad threads {v}"))?,
            "--voice" => a.voice = v.clone(),
            "--reader" => a.reader = v.clone(),
            "--speed" => a.speed = Some(number()?),
            "--semitones" => a.semitones = Some(number()?),
            _ => return Err(format!("unknown option {k}")),
        }
    }
    Ok(a)
}

fn open_tts(a: &Args) -> Result<Tts, String> {
    let path = |n: &str| format!("{}/{n}", a.models);
    let bytes = |n: &str| std::fs::read(path(n)).map_err(|e| format!("{}: {e}", path(n)));
    let reader = match a.reader.as_str() {
        "lexibit" => Reader::lexibit(&bytes("dictionary.lyx")?, &bytes("lexibit-yomi-standard.lbq")?)?,
        "yomi" => Reader::yomi(Aligned::read(&path("chibi-yomi-int8.gguf"))?, &String::from_utf8_lossy(&bytes("words.tsv")?))?,
        r => return Err(format!("no reader {r} (lexibit, yomi)")),
    };
    let e = Engine::open(Aligned::read(&path("chibi-tts-int8.gguf"))?, reader, a.threads)?;
    let voices = e.voices().to_vec();
    let voice = voices.iter().position(|v| *v == a.voice).ok_or(format!("no voice {} (voices: {voices:?})", a.voice))?;
    Ok(Tts { rate: e.sample_rate(), engine: Mutex::new(e), voices, voice, speed: a.speed, semitones: a.semitones })
}

fn open_asr(a: &Args) -> Result<Asr, String> {
    Asr::open(Aligned::read(&format!("{}/chibi-asr-int8.gguf", a.models))?, a.threads)
}

fn models(ids: &[String]) -> Value {
    let data: Vec<Value> = ids.iter().map(|m| json!({"id": m, "object": "model", "created": 0, "owned_by": "simulacra-inc"})).collect();
    json!({"object": "list", "data": data})
}

/// Serves GET /v1/models and /health, and `post` at `path` (with or without /v1). Listens only once the model is open,
/// so that an open port means ready.
fn serve(a: &Args, port: u16, ids: Vec<String>, path: &'static str, post: impl Fn(&Request, &mut Reply) -> io::Result<()> + Send + Sync + 'static) -> Result<(), String> {
    let at = (a.host.as_str(), a.port.unwrap_or(port));
    let listener = TcpListener::bind(at).map_err(|e| format!("{}:{}: {e}", at.0, at.1))?;
    println!("listening on {}:{} ({}; {} threads)", at.0, at.1, ids.join(", "), engine::threads());
    http::serve(listener, move |q, r| {
        let p = q.path.strip_prefix("/v1").unwrap_or(&q.path);
        match (q.method.as_str(), p) {
            ("GET" | "HEAD", "/models") => r.json(200, &models(&ids)),
            ("GET" | "HEAD", "" | "/health") => r.json(200, &json!({"status": "ok"})),
            ("POST", p) if p == path => post(q, r),
            (_, p) if p == path => r.error(405, "use POST"),
            _ => r.error(404, "not found"),
        }
    })
}

fn run(list: &[String]) -> Result<(), String> {
    let usage = "usage: jarvis-chibi tts | asr [options], say <text> <out.wav>, hear <in.wav>..., read < text  (options: --models --host --port --threads --voice --reader --speed --semitones)";
    let (command, rest) = list.split_first().ok_or(usage)?;
    let a = args(rest)?;
    match (command.as_str(), a.rest.as_slice()) {
        ("tts", []) => {
            let tts = open_tts(&a)?;
            let mut ids = vec!["chibi-tts".to_string()];
            ids.extend(tts.voices.iter().map(|v| format!("chibi-tts-{v}")));
            serve(&a, 8001, ids, "/audio/speech", move |q, r| tts.handle(q, r))
        }
        ("asr", []) => {
            let asr = Mutex::new(open_asr(&a)?);
            serve(&a, 8002, vec!["chibi-asr".into()], "/audio/transcriptions", move |q, r| transcribe(&asr, q, r))
        }
        ("say", [text, out]) => {
            let tts = open_tts(&a)?;
            let t = Instant::now();
            let mut all = Vec::new();
            tts.speak(text, tts.voice, 1.0, false, &mut |x| {
                all.extend(x);
                Ok(())
            })?;
            println!("{:.2} s audio in {} ms", all.len() as f64 / tts.rate as f64, t.elapsed().as_millis());
            std::fs::write(out, audio::wav(&all, tts.rate)).map_err(|e| format!("{out}: {e}"))
        }
        ("read", []) => {
            let tts = open_tts(&a)?;
            let e = lock(&tts.engine);
            for line in io::stdin().lines() {
                let line = line.map_err(|e| e.to_string())?;
                let t = Instant::now();
                let l = e.layer1(&text::nfkc(&line));
                let ms = t.elapsed().as_secs_f64() * 1000.0;
                let u: Vec<String> = e.utterances(&text::nfkc(&line)).iter().map(|u| u.text()).collect();
                println!("{}", match l {
                    Ok(l) => json!({"text": line, "ms": ms, "symbols": l.symbols, "pitch": l.pitch, "utterances": u}),
                    Err(e) => json!({"text": line, "ms": ms, "error": e, "utterances": u}),
                });
            }
            Ok(())
        }
        ("hear", files) if !files.is_empty() => {
            let asr = Mutex::new(open_asr(&a)?);
            for f in files {
                let h = recognize(&asr, &audio::decode(&std::fs::read(f).map_err(|e| format!("{f}: {e}"))?)?);
                println!("{f}\t{:.2} s\t{:.0} ms\t{}", h.seconds, h.ms, h.text);
            }
            Ok(())
        }
        _ => Err(usage.into()),
    }
}

fn main() {
    let list: Vec<String> = std::env::args().skip(1).collect();
    if let Err(e) = run(&list) {
        eprintln!("jarvis-chibi: {e}");
        std::process::exit(1);
    }
}
