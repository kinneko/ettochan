// SPDX-License-Identifier: Apache-2.0 (br2-jarvis; see NOTICE)
// jarvis-haas: Japanese speech recognition with Haas-ja-v1.5, the encoder on the AX630C NPU, as an OpenAI-compatible
// server
//   jarvis-haas serve [--models <dir>] [--host 0.0.0.0] [--port 8002]
//       POST /v1/audio/transcriptions  multipart: file (WAV), response_format json | text | verbose_json;  GET
//       /v1/models, /health
//   jarvis-haas hear [--models <dir>] <in.wav>...      the same without a server
#include <chrono>
#include <csignal>
#include <fstream>
#include <memory>
#include <mutex>
#include "audio.h"
#include "encoder.h"
#define CPPHTTPLIB_PAYLOAD_MAX_LENGTH (32u << 20)
#define CPPHTTPLIB_THREAD_POOL_COUNT 4
#include "httplib.h"
#include "text.h"
static const char* MODEL = "haas-ja-v1.5";
static const float SILENCE_PEAK = 0.0031623f;  // -50 dBFS: nothing to recognise
static const float QUIET_PIECE = 0.063f;  // of a long recording: pieces 24 dB below its loudest 100 ms hold breath or
                                          // noise, which the model may read as words
// Loudest 100 ms (RMS) of x[a,b)
static float loudest(const vector<float>& x, size_t a, size_t b) {
    float m = 0;
    for (; a + 1600 <= b; a += 1600) {
        double e = 0, u = 0;
        for (size_t i = a; i < a + 1600; i++) {
            u += x[i];
            e += (double)x[i] * x[i];
        }
        m = max(m, (float)sqrt(max(0., e / 1600 - u * u / 1600 / 1600)));
    }
    return m;
}
static double now() { return chrono::duration<double, milli>(chrono::steady_clock::now().time_since_epoch()).count(); }

// Token ids -> text; port of ondevice/gguf/src/tokenizer.cpp of Haas-ASR (Apache-2.0).
struct Tokens {
    vector<int> type;
    vector<string> piece;
    Tokens(const string& p) {
        ifstream f(p);
        string l;
        while (getline(f, l)) {
            size_t t = l.find('\t');
            if (t == string::npos) throw runtime_error(p + ": bad line");
            type.push_back(stoi(l));
            piece.push_back(l.substr(t + 1));
        }
        if (piece.size() != (size_t)BLANK) throw runtime_error(p + ": wrong number of pieces");
    }
    string text(const vector<int>& ids) const {
        string s, b;
        auto flush = [&] {
            s += txt::valid_utf8(b);
            b.clear();
        };
        for (int i : ids) {
            if (type[i] == txt::BYTE) {
                b += (char)strtol(piece[i].substr(3, 2).c_str(), nullptr, 16);
                continue;
            }
            flush();
            if (type[i] == txt::UNKNOWN)
                s += " \xE2\x81\x87 ";
            else if (type[i] != txt::CONTROL) {
                string p = piece[i];
                for (size_t k; (k = p.find(txt::kWordStart)) != string::npos;) p.replace(k, 3, " ");
                s += p;
            }
        }
        flush();
        static const u32string punct = U"!\"#%&,./:?‐’“”、。";
        u32string u = txt::utf8_to_u32(s), o;
        for (size_t i = 0; i < u.size(); i++)
            if (!(txt::is_space_cp(u[i]) && i + 1 < u.size() && punct.find(u[i + 1]) != u32string::npos)) o += u[i];
        size_t a = 0, z = o.size();
        while (a < z && txt::is_space_cp(o[a])) a++;
        while (z > a && txt::is_space_cp(o[z - 1])) z--;
        return txt::u32_to_utf8(o, a, z - a);
    }
};

struct Part {
    double from, to;
    string text;
};
struct Heard {
    string text;
    double seconds = 0, mel = 0, enc = 0, dec = 0;
    vector<Part> parts;
};
struct Asr {
    Mel mel;
    Dec dec;
    Tokens tok;
    Encoder enc;
    mutex m;
    Asr(const string& d) : mel(d + "/mel.bin"), dec(d + "/dec.bin"), tok(d + "/tokens.tsv"), enc(d) {}
    Heard hear(const vector<float>& x) {
        Heard h;
        h.seconds = x.size() / 16000.;
        auto cut = pieces(x);
        float loud = cut.size() > 1 ? loudest(x, 0, x.size()) : 0;
        for (auto [a, b] : cut) {
            if (cut.size() > 1 && loudest(x, a, b) < loud * QUIET_PIECE) continue;
            vector<float> y(x.begin() + a, x.begin() + b);
            double mean = 0;
            for (float v : y) mean += v;
            if (y.size()) mean /= y.size();
            float peak = 0;
            for (float& v : y) {
                v -= (float)mean;
                peak = max(peak, fabsf(v));
            }
            if (peak < SILENCE_PEAK) continue;
            string s;
            {
                lock_guard<mutex> l(m);
                double t0 = now();
                int F = mel.run(y.data(), y.size(), enc.mel(), T_MEL);
                if (!F) continue;
                double t1 = now();
                int n = (F + 7) / 8;
                const float* e = enc.run(n);
                double t2 = now();
                auto ids = dec.run(e, n);
                h.mel += t1 - t0;
                h.enc += t2 - t1;
                h.dec += now() - t2;
                s = tok.text(ids);
            }
            // Noise may give punctuation alone: no text.
            static const u32string marks = U" 　、。，．,.!?！？…・「」-ー‐’“”\"'";
            bool word = false;
            for (char32_t c : txt::utf8_to_u32(s)) word |= marks.find(c) == u32string::npos;
            if (word) {
                auto ascii = [](char c) { return isalnum((unsigned char)c) != 0; };
                if (!h.text.empty() && ascii(h.text.back()) && ascii(s[0])) h.text += ' ';
                h.text += s;
                h.parts.push_back({a / 16000., b / 16000., s});
            }
        }
        return h;
    }
};

static string js(const string& s) {
    string o = "\"";
    for (unsigned char c : s) {
        if (c == '"' || c == '\\') {
            o += '\\';
            o += c;
        } else if (c < 0x20) {
            char b[8];
            snprintf(b, 8, "\\u%04x", c);
            o += b;
        } else
            o += c;
    }
    return o + '"';
}
static string num(double v) {
    char b[32];
    snprintf(b, 32, "%.3f", v);
    return b;
}
static void fail(httplib::Response& r, int code, const string& m) {
    r.status = code;
    r.set_content("{\"error\":{\"message\":" + js(m) + ",\"type\":\"" +
                      (code >= 500 ? "server_error" : "invalid_request_error") + "\"}}",
                  "application/json");
}
static httplib::Server* server;

static int serve(Asr& asr, const string& host, int port) {
    httplib::Server v;
    server = &v;
    v.set_payload_max_length(32u << 20);
    v.set_read_timeout(30);
    v.set_write_timeout(30);
    auto models = [](const httplib::Request&, httplib::Response& r) {
        r.set_content(string("{\"object\":\"list\",\"data\":[{\"id\":\"") + MODEL +
                          "\",\"object\":\"model\",\"created\":0,\"owned_by\":\"third-intelligence\"}]}",
                      "application/json");
    };
    auto health = [](const httplib::Request&, httplib::Response& r) {
        r.set_content("{\"status\":\"ok\"}", "application/json");
    };
    auto post = [&](const httplib::Request& q, httplib::Response& r) {
        auto field = [&](const char* k) -> string {
            return q.has_file(k) ? q.get_file_value(k).content : q.has_param(k) ? q.get_param_value(k) : "";
        };
        string f = q.is_multipart_form_data() ? field("file") : q.body, fmt = field("response_format");
        while (!fmt.empty() && isspace((unsigned char)fmt.back())) fmt.pop_back();
        if (f.empty()) return fail(r, 400, "file is required");
        if (!fmt.empty() && fmt != "json" && fmt != "text" && fmt != "verbose_json")
            return fail(r, 400,
                        "response_format " + txt::valid_utf8(fmt) + " not supported (json, text, verbose_json)");
        vector<float> x;
        try {
            x = decode_audio(f);
        } catch (exception& e) {
            return fail(r, 400, e.what());
        }
        Heard h;
        try {
            h = asr.hear(x);
        } catch (exception& e) {
            fprintf(stderr, "recognition failed: %s\n", e.what());
            return fail(r, 500, string("recognition failed: ") + e.what());
        }
        printf("asr %.2f s -> %.0f ms (mel %.0f, encoder %.0f, decoder %.0f): %s\n", h.seconds, h.mel + h.enc + h.dec,
               h.mel, h.enc, h.dec, h.text.c_str());
        fflush(stdout);
        if (fmt == "text") return r.set_content(h.text + "\n", "text/plain; charset=utf-8");
        string j = "{\"text\":" + js(h.text);
        if (fmt == "verbose_json") {
            j += ",\"task\":\"transcribe\",\"language\":\"ja\",\"duration\":" + num(h.seconds) + ",\"segments\":[";
            int i = 0;
            for (auto& p : h.parts) {
                j += (i ? "," : "") + string("{\"id\":") + to_string(i) + ",\"start\":" + num(p.from) +
                     ",\"end\":" + num(p.to) + ",\"text\":" + js(p.text) + "}";
                i++;
            }
            j += "]";
        }
        r.set_content(j + "}", "application/json");
    };
    for (string p : {"/v1", ""}) {
        v.Get(p + "/models", models);
        v.Get(p + "/health", health);
        v.Post(p + "/audio/transcriptions", post);
        v.Get(p + "/audio/transcriptions",
              [](const httplib::Request&, httplib::Response& r) { fail(r, 405, "use POST"); });
    }
    v.Get("/", health);
    v.set_error_handler([](const httplib::Request&, httplib::Response& r) {
        if (r.body.empty())
            fail(r, r.status, r.status == 404 ? "not found" : r.status == 413 ? "file too large" : "bad request");
    });
    signal(SIGPIPE, SIG_IGN);
    for (int s : {SIGTERM, SIGINT}) signal(s, [](int) { server->stop(); });
    if (!v.bind_to_port(host.c_str(), port)) {
        fprintf(stderr, "cannot listen on %s:%d\n", host.c_str(), port);
        return 1;
    }
    printf("listening on %s:%d (%s)\n", host.c_str(), port, MODEL);
    fflush(stdout);
    return v.listen_after_bind() ? 0 : 1;
}

int main(int c, char** a) {
    string cmd = c > 1 ? a[1] : "", dir = "/opt/jarvis/haas", host = "0.0.0.0";
    int port = 8002;
    vector<string> files;
    for (int i = 2; i < c; i++) {
        string k = a[i];
        if (k.rfind("--", 0)) {
            files.push_back(k);
            continue;
        }
        if (i + 1 >= c) {
            fprintf(stderr, "%s needs a value\n", a[i]);
            return 2;
        }
        string v = a[++i];
        if (k == "--models")
            dir = v;
        else if (k == "--host")
            host = v;
        else if (k == "--port")
            port = atoi(v.c_str());
        else {
            fprintf(stderr, "unknown option %s\n", k.c_str());
            return 2;
        }
    }
    if (!((cmd == "serve" && files.empty()) || (cmd == "hear" && !files.empty())) || port < 1 || port > 65535) {
        fprintf(
            stderr,
            "usage: jarvis-haas serve [--models dir] [--host addr] [--port n]  |  hear [--models dir] <in.wav>...\n");
        return 2;
    }
    try {
        double t = now();
        Asr asr(dir);
        fprintf(stderr, "models loaded in %.0f ms\n", now() - t);
        if (cmd == "serve") return serve(asr, host, port);
        for (auto& f : files) {
            ifstream s(f, ios::binary);
            if (!s) throw runtime_error(f + ": cannot open");
            string d((istreambuf_iterator<char>(s)), {});
            auto h = asr.hear(decode_audio(d));
            printf("%s\t%.2f s\t%.0f ms\t%s\n", f.c_str(), h.seconds, h.mel + h.enc + h.dec, h.text.c_str());
            fflush(stdout);
        }
        return 0;
    } catch (exception& e) {
        fprintf(stderr, "jarvis-haas: %s\n", e.what());
        return 1;
    }
}
