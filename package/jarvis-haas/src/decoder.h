// SPDX-License-Identifier: Apache-2.0 (br2-jarvis; see NOTICE)
// Greedy TDT decoder of Haas-ja-v1.5 on the CPU (float32, one thread): a KDA prediction network and the joint network,
// as ondevice/reference/{kda,tdt}.py of Haas-ASR (Apache-2.0) define them. dec.bin is written by export_model.py.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <string>
#include <vector>
using namespace std;
inline vector<float> read_floats(const string& p) {
    FILE* f = fopen(p.c_str(), "rb");
    if (!f) throw runtime_error(p + ": cannot open");
    fseek(f, 0, SEEK_END);
    vector<float> v(ftell(f) / 4);
    rewind(f);
    size_t n = fread(v.data(), 4, v.size(), f);
    fclose(f);
    if (n != v.size()) throw runtime_error(p + ": cannot read");
    return v;
}
static void mv(const float* W, const float* x, float* y, int r, int c, const float* b = nullptr) {
    int i = 0;
    for (; i + 4 <= r; i += 4) {
        const float* a = W + (size_t)i * c;
        float s0 = 0, s1 = 0, s2 = 0, s3 = 0;
#pragma omp simd reduction(+ : s0, s1, s2, s3)
        for (int j = 0; j < c; j++) {
            s0 += a[j] * x[j];
            s1 += a[j + c] * x[j];
            s2 += a[j + 2 * c] * x[j];
            s3 += a[j + 3 * c] * x[j];
        }
        y[i] = s0;
        y[i + 1] = s1;
        y[i + 2] = s2;
        y[i + 3] = s3;
    }
    for (; i < r; i++) {
        float s = 0;
        for (int j = 0; j < c; j++) s += W[(size_t)i * c + j] * x[j];
        y[i] = s;
    }
    if (b)
        for (i = 0; i < r; i++) y[i] += b[i];
}
const int H = 640, NH = 5, K = 64, D = 320, VB = 3073, ND = 5, BLANK = 3072, MAXS = 10;
struct Layer {
    const float *nw, *nb, *q, *k, *v, *qc, *kc, *vc, *f0, *f1, *b, *A, *dt, *g0, *g1, *gb, *on, *o;
    float cq[D * 4], ck[D * 4], cv[D * 4], S[NH * K * K];
};
static float sg(float x) { return 1 / (1 + expf(-x)); }
static void lnorm(const float* x, const float* w, const float* b, float* y) {
    double m = 0, s = 0;
    for (int i = 0; i < H; i++) m += x[i];
    m /= H;
    for (int i = 0; i < H; i++) s += (x[i] - m) * (x[i] - m);
    float r = 1 / sqrt(s / H + 1e-5);
    for (int i = 0; i < H; i++) y[i] = (x[i] - (float)m) * r * w[i] + b[i];
}
static void conv(float* c, const float* w, const float* x, float* y) {
    for (int i = 0; i < D; i++) {
        float* r = c + 4 * i;
        r[0] = r[1];
        r[1] = r[2];
        r[2] = r[3];
        r[3] = x[i];
        float s = r[0] * w[4 * i] + r[1] * w[4 * i + 1] + r[2] * w[4 * i + 2] + r[3] * w[4 * i + 3];
        y[i] = s * sg(s);
    }
}
struct Dec {
    vector<float> W;
    const float *emb, *fw, *fb, *jw, *jb, *ow, *ob;
    Layer L[2];
    Dec(const string& p) {
        W = read_floats(p);
        const float* a = W.data();
        auto t = [&](size_t n) {
            const float* r = a;
            a += n;
            return r;
        };
        emb = t(VB * H);
        for (auto& l : L) {
            l.nw = t(H);
            l.nb = t(H);
            l.q = t(D * H);
            l.k = t(D * H);
            l.v = t(D * H);
            l.qc = t(D * 4);
            l.kc = t(D * 4);
            l.vc = t(D * 4);
            l.f0 = t(K * H);
            l.f1 = t(D * K);
            l.b = t(NH * H);
            l.A = t(NH);
            l.dt = t(D);
            l.g0 = t(K * H);
            l.g1 = t(D * K);
            l.gb = t(D);
            l.on = t(K);
            l.o = t(H * D);
        }
        fw = t(H);
        fb = t(H);
        jw = t(H * H);
        jb = t(H);
        ow = t((VB + ND) * H);
        ob = t(VB + ND);
        if (a != W.data() + W.size()) throw runtime_error(p + ": wrong size");
    }
    void step(Layer& l, float* x) {
        float n[H], q[D], k[D], v[D], t[D], h[K], g[D], be[NH], o[D], u[D], r[H];
        lnorm(x, l.nw, l.nb, n);
        mv(l.q, n, t, D, H);
        conv(l.cq, l.qc, t, q);
        mv(l.k, n, t, D, H);
        conv(l.ck, l.kc, t, k);
        mv(l.v, n, t, D, H);
        conv(l.cv, l.vc, t, v);
        mv(l.f0, n, h, K, H);
        mv(l.f1, h, g, D, K);
        mv(l.b, n, be, NH, H);
        mv(l.g0, n, h, K, H);
        mv(l.g1, h, u, D, K, l.gb);
        for (int a = 0; a < NH; a++) {
            float *Q = q + a * K, *Y = k + a * K, *S = l.S + a * K * K, *O = o + a * K;
            float sq = 1e-6f, sk = 1e-6f, A = -expf(l.A[a]), B = sg(be[a]);
            for (int i = 0; i < K; i++) {
                sq += Q[i] * Q[i];
                sk += Y[i] * Y[i];
            }
            sq = 1 / sqrtf(sq) / sqrtf(K);
            sk = 1 / sqrtf(sk);
            float p[K] = {0}, d[K];
            for (int i = 0; i < K; i++) {
                Q[i] *= sq;
                Y[i] *= sk;
                float z = g[a * K + i] + l.dt[a * K + i], e = expf(A * (z > 20 ? z : log1pf(expf(z))));
                for (int j = 0; j < K; j++) {
                    S[i * K + j] *= e;
                    p[j] += Y[i] * S[i * K + j];
                }
            }
            for (int j = 0; j < K; j++) {
                d[j] = (v[a * K + j] - p[j]) * B;
                O[j] = 0;
            }
            for (int i = 0; i < K; i++)
                for (int j = 0; j < K; j++) {
                    S[i * K + j] += Y[i] * d[j];
                    O[j] += Q[i] * S[i * K + j];
                }
            float m = 0;
            for (int j = 0; j < K; j++) m += O[j] * O[j];
            m = 1 / sqrtf(m / K + 1e-5f);
            for (int j = 0; j < K; j++) O[j] *= m * l.on[j] * sg(u[a * K + j]);
        }
        mv(l.o, o, r, H, D);
        for (int i = 0; i < H; i++) x[i] += r[i];
    }
    void pred(int id, float* p) {
        float x[H], y[H];
        memcpy(x, emb + (size_t)id * H, sizeof x);
        for (auto& l : L) step(l, x);
        lnorm(x, fw, fb, y);
        mv(jw, y, p, H, H, jb);
    }
    int joints = 0;
    vector<int> run(const float* f, int n) {
        for (auto& l : L) {
            memset(l.cq, 0, sizeof l.cq);
            memset(l.ck, 0, sizeof l.ck);
            memset(l.cv, 0, sizeof l.cv);
            memset(l.S, 0, sizeof l.S);
        }
        float p[H], x[H], y[VB + ND];
        pred(BLANK, p);
        vector<int> out;
        int t = 0, last = -1, rep = 0;
        joints = 0;
        while (t < n) {
            int at = t, lab, du;
            auto J = [&] {
                const float* e = f + (size_t)min(t, n - 1) * H;
                for (int i = 0; i < H; i++) x[i] = max(0.f, e[i] + p[i]);
                mv(ow, x, y, VB + ND, H, ob);
                joints++;
                lab = max_element(y, y + VB) - y;
                du = max_element(y + VB, y + VB + ND) - (y + VB);
                if (lab == BLANK && !du) du = 1;
            };
            J();
            t += du;
            while (lab == BLANK && t < n) {
                at = t;
                J();
                t += du;
            }
            if (lab == BLANK) continue;
            out.push_back(lab);
            rep = last == at ? rep + 1 : 1;
            last = at;
            pred(lab, p);
            if (t < n && rep >= MAXS && last == t) t++;
        }
        return out;
    }
};
