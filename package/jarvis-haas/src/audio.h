// SPDX-License-Identifier: Apache-2.0 (br2-jarvis; see NOTICE)
// WAV -> 16 kHz mono, pieces of at most 10 s, and log-mel features.
#pragma once
#include <climits>
#include <complex>
#include <cstdint>
#include "decoder.h"

// A WAV file (PCM 8/16/24/32 bit or 32-bit float, any channels and rate), or raw 16-bit 16 kHz mono. Same rules as
// jarvis-chibi's audio.rs.
inline vector<float> decode_audio(const string& d) {
    auto u16 = [&](size_t i) { return (unsigned)(uint8_t)d[i] | (unsigned)(uint8_t)d[i + 1] << 8; };
    auto u32 = [&](size_t i) { return u16(i) | (uint32_t)u16(i + 2) << 16; };
    unsigned tag = 1, ch = 1, bits = 16;
    uint32_t rate = 16000;
    size_t at = 0, len = d.size();
    if (len >= 12 && !d.compare(0, 4, "RIFF") && !d.compare(8, 4, "WAVE")) {
        bool found = false;
        size_t p = 12;
        ch = 0;
        while (p + 8 <= d.size()) {
            size_t size = u32(p + 4), b = p + 8, end = b + min(size, d.size() - b);
            if (!d.compare(p, 4, "fmt ") && end - b >= 16) {
                tag = u16(b);
                ch = u16(b + 2);
                rate = u32(b + 4);
                bits = u16(b + 14);
                if (tag == 0xFFFE && end - b >= 26) tag = u16(b + 24);
            } else if (!d.compare(p, 4, "data")) {
                found = true;
                at = b;
                len = end - b;
                break;
            }
            p = end + (size & 1);
        }
        if (!found) throw runtime_error("WAV without data");
        if (!ch || rate < 4000 || rate > 384000)
            throw runtime_error("unsupported WAV: " + to_string(ch) + " channels, " + to_string(rate) + " Hz");
    } else
        for (auto& m : {make_pair(string("OggS"), "Ogg"), make_pair(string("fLaC"), "FLAC"),
                        make_pair(string("ID3"), "MP3"), make_pair(string("\x1a\x45\xdf\xa3"), "WebM")})
            if (!d.compare(0, m.first.size(), m.first))
                throw runtime_error(string(m.second) + " is not supported; send WAV");
    if (!((tag == 1 && (bits == 8 || bits == 16 || bits == 24 || bits == 32)) || (tag == 3 && bits == 32)))
        throw runtime_error("unsupported WAV: format " + to_string(tag) + ", " + to_string(bits) + " bit");
    size_t w = bits / 8, n = len / w / ch;
    vector<float> x(n);
    for (size_t i = 0; i < n; i++) {
        float s = 0;
        for (unsigned c = 0; c < ch; c++) {
            size_t p = at + (i * ch + c) * w;
            float v = 0;
            if (tag == 3) {
                uint32_t u = u32(p);
                memcpy(&v, &u, 4);
                if ((u >> 23 & 255) == 255) v = 0;
            } else if (w == 1)
                v = ((uint8_t)d[p] - 128) / 128.f;
            else if (w == 2)
                v = (int16_t)u16(p) / 32768.f;
            else if (w == 3)
                v = (float)((int32_t)((u16(p) | (uint32_t)(uint8_t)d[p + 2] << 16) << 8) >> 8) / 8388608.f;
            else
                v = (float)(int32_t)u32(p) / 2147483648.f;
            s += v;
        }
        x[i] = s / ch;
    }
    if (rate == 16000 || x.empty()) return x;
    // Lower rate: mean over each output sample's span; higher rate: linear interpolation.
    double r = rate / 16000.;
    size_t m = (size_t)(n / r), last = n - 1;
    vector<float> y(m);
    for (size_t i = 0; i < m; i++) {
        double p = i * r;
        size_t j = (size_t)p;
        if (r > 1) {
            double s = 0;
            for (; j < p + r; j++) s += x[min(j, last)] * max(0., min(p + r, j + 1.) - max(p, (double)j));
            y[i] = (float)(s / r);
        } else {
            float f = (float)(p - j), a = x[min(j, last)];
            y[i] = a + (x[min(j + 1, last)] - a) * f;
        }
    }
    return y;
}

const size_t MAX_PIECE = 160000, MIN_CUT = 80000, TAIL = 16000, PAUSE = 4800;  // 10 s, 5 s, 1 s, 300 ms
// Pieces [from,to) of at most 10 s: cut in the quietest 300 ms between 5 and 10 s, leaving at least 1 s.
inline vector<pair<size_t, size_t>> pieces(const vector<float>& x) {
    vector<pair<size_t, size_t>> o;
    size_t a = 0;
    while (x.size() - a > MAX_PIECE) {
        size_t hi = min(MAX_PIECE, x.size() - a - TAIL), best = a + MAX_PIECE;
        double low = 1e300;
        for (size_t s = MIN_CUT; s + PAUSE <= hi; s += 800) {
            double e = 0;
            for (size_t i = 0; i < PAUSE; i++) e += (double)x[a + s + i] * x[a + s + i];
            if (e < low) {
                low = e;
                best = a + s + PAUSE / 2;
            }
        }
        o.push_back({a, best});
        a = best;
    }
    o.push_back({a, x.size()});
    return o;
}

// NeMo's log-mel features with per-feature normalisation; port of ondevice/gguf/src/mel.cpp of Haas-ASR (Apache-2.0).
struct Mel {
    static const int N = 512, WIN = 400, HOP = 160, BINS = 257, MELS = 128;
    vector<float> w, fb;
    vector<int> k0, k1;
    vector<complex<float>> tw;
    Mel(const string& p) {
        auto v = read_floats(p);
        if (v.size() != (size_t)WIN + MELS * BINS) throw runtime_error(p + ": wrong size");
        w.assign(v.begin(), v.begin() + WIN);
        fb.assign(v.begin() + WIN, v.end());
        for (int m = 0; m < MELS; m++) {
            int a = 0, b = BINS;
            const float* f = &fb[m * BINS];
            while (a < b && !f[a]) a++;
            while (b > a && !f[b - 1]) b--;
            k0.push_back(a);
            k1.push_back(b);
        }
        for (int k = 0; k < N / 2; k++) tw.emplace_back(cos(2 * M_PI * k / N), -sin(2 * M_PI * k / N));
    }
    void fft(complex<float>* a) const {
        for (int i = 1, j = 0; i < N; i++) {
            int b = N >> 1;
            for (; j & b; b >>= 1) j ^= b;
            j ^= b;
            if (i < j) swap(a[i], a[j]);
        }
        for (int l = 2; l <= N; l <<= 1)
            for (int i = 0, s = N / l; i < N; i += l)
                for (int k = 0; k < l / 2; k++) {
                    auto u = a[i + k], q = a[i + k + l / 2], t = tw[k * s];
                    complex<float> v(q.real() * t.real() - q.imag() * t.imag(),
                                     q.real() * t.imag() + q.imag() * t.real());
                    a[i + k] = u + v;
                    a[i + k + l / 2] = u - v;
                }
    }
    // out: [MELS][T], zero after the returned number of frames
    int run(const float* x, size_t n, float* out, int T) const {
        int F = min((int)(n / HOP), T);
        memset(out, 0, sizeof(float) * MELS * T);
        if (F < 2) return 0;
        // Two real frames per complex FFT.
        complex<float> b[N];
        auto at = [&](long i) -> float { return i < 0 || i >= (long)n ? 0 : i ? x[i] - 0.97f * x[i - 1] : x[0]; };
        const long off = (N - WIN) / 2 - N / 2;
        for (int t = 0; t < F; t += 2) {
            for (auto& z : b) z = 0;
            for (int i = 0; i < WIN; i++)
                b[(N - WIN) / 2 + i] = {at((long)t * HOP + off + i) * w[i],
                                        t + 1 < F ? at((long)(t + 1) * HOP + off + i) * w[i] : 0};
            fft(b);
            float p[2][BINS];
            for (int k = 0; k < BINS; k++) {
                auto u = b[k], v = conj(b[(N - k) % N]);
                p[0][k] = norm(u + v) / 4;
                p[1][k] = norm(u - v) / 4;
            }
            for (int j = 0; j < 2 && t + j < F; j++)
                for (int m = 0; m < MELS; m++) {
                    float s = 0;
                    const float* f = &fb[m * BINS];
                    for (int k = k0[m]; k < k1[m]; k++) s += f[k] * p[j][k];
                    out[m * T + t + j] = logf(s + 0x1p-24f);
                }
        }
        for (int m = 0; m < MELS; m++) {
            float* r = out + m * T;
            double s = 0, q = 0;
            for (int t = 0; t < F; t++) s += r[t];
            s /= F;
            for (int t = 0; t < F; t++) q += (r[t] - s) * (r[t] - s);
            float i = 1 / ((float)sqrt(q / (F - 1)) + 1e-5f);
            for (int t = 0; t < F; t++) r[t] = (r[t] - (float)s) * i;
        }
        return F;
    }
};
