// SPDX-License-Identifier: Apache-2.0 (br2-jarvis; see NOTICE)
// The Haas-ja-v1.5 encoder: mel [128][1000] -> joint.enc output [125][640].
#pragma once
#include "decoder.h"
const int T_MEL = 1000, T_ENC = 125, D_ENC = 640;
#ifndef PIPE_ENCODER
// Three axmodels of 8 layers on the AX630C NPU; h1 and h2 stay in NPU memory.
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <ax_engine_api.h>
#include <ax_sys_api.h>
struct Encoder {
    struct Buf {
        AX_U64 p = 0;
        void* v = nullptr;
        unsigned n = 0;
    };
    struct Seg {
        AX_ENGINE_HANDLE h = nullptr;
        AX_ENGINE_IO_INFO_T* io = nullptr;
        AX_ENGINE_IO_BUFFER_T in[3]{}, out[1]{};
        AX_ENGINE_IO_T d{};
    } s[3];
    Buf mel_, am, fm, h1, h2, e;
    vector<Buf*> all;
    int up = 0;
    static void ck(int r, const string& w) {
        if (r) {
            char b[32];
            snprintf(b, 32, " failed (0x%x)", r);
            throw runtime_error(w + b);
        }
    }
    void al(Buf& b, unsigned n) {
        ck(AX_SYS_MemAllocCached(&b.p, &b.v, n, 128, (const AX_S8*)"haas"), "NPU memory");
        b.n = n;
        memset(b.v, 0, n);
        AX_SYS_MflushCache(b.p, b.v, n);
        all.push_back(&b);
    }
    Encoder(const string& dir) {
        try {
            open(dir);
        } catch (...) {
            close();
            throw;
        }
    }
    ~Encoder() { close(); }
    float* mel() { return (float*)mel_.v; }
    void open(const string& dir) {
        ck(AX_SYS_Init(), "AX_SYS_Init");
        up = 1;
        AX_ENGINE_NPU_ATTR_T a{};
        ck(AX_ENGINE_Init(&a), "AX_ENGINE_Init");
        up = 2;
        al(mel_, 128 * T_MEL * 4);
        al(am, T_ENC * T_ENC * 4);
        al(fm, T_ENC * 4);
        al(h1, T_ENC * 1024 * 4);
        al(h2, T_ENC * 1024 * 4);
        al(e, T_ENC * D_ENC * 4);
        Buf *x[3] = {&mel_, &h1, &h2}, *y[3] = {&h1, &h2, &e};
        for (int i = 0; i < 3; i++) {
            Seg& g = s[i];
            string p = dir + "/haas-enc" + to_string(i + 1) + ".axmodel";
            int fd = ::open(p.c_str(), O_RDONLY);
            struct stat st;
            if (fd < 0 || fstat(fd, &st)) {
                if (fd >= 0) ::close(fd);
                throw runtime_error(p + ": cannot open");
            }
            void* m = mmap(0, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
            ::close(fd);
            if (m == MAP_FAILED) throw runtime_error(p + ": mmap");
            int r = AX_ENGINE_CreateHandle(&g.h, m, st.st_size);
            munmap(m, st.st_size);
            if (r) g.h = nullptr;
            ck(r, p);
            ck(AX_ENGINE_CreateContext(g.h), p + " context");
            ck(AX_ENGINE_GetIOInfo(g.h, &g.io), p + " io");
            if (g.io->nInputSize != 3 || g.io->nOutputSize != 1) throw runtime_error(p + ": unexpected inputs");
            auto set = [&](AX_ENGINE_IO_BUFFER_T& b, const Buf& f, unsigned n) {
                if (f.n != n) throw runtime_error(p + ": unexpected size");
                b.phyAddr = f.p;
                b.pVirAddr = f.v;
                b.nSize = f.n;
            };
            for (int j = 0; j < 3; j++) {
                string n = g.io->pInputs[j].pName;
                set(g.in[j], n == "attn_mask" ? am : n == "frame_mask" ? fm : *x[i], g.io->pInputs[j].nSize);
            }
            set(g.out[0], *y[i], g.io->pOutputs[0].nSize);
            g.d.pInputs = g.in;
            g.d.nInputSize = 3;
            g.d.pOutputs = g.out;
            g.d.nOutputSize = 1;
        }
    }
    void close() {
        for (auto& g : s)
            if (g.h) {
                AX_ENGINE_DestroyHandle(g.h);
                g.h = nullptr;
            }
        for (auto* b : all) AX_SYS_MemFree(b->p, b->v);
        all.clear();
        if (up > 1) AX_ENGINE_Deinit();
        if (up) AX_SYS_Deinit();
        up = 0;
    }
    const float* run(int n) {
        float *a = (float*)am.v, *f = (float*)fm.v;
        for (int i = 0; i < T_ENC; i++) {
            f[i] = i < n;
            for (int j = 0; j < T_ENC; j++) a[i * T_ENC + j] = j < n ? 0 : -1e4f;
        }
        for (auto* b : {&mel_, &am, &fm}) AX_SYS_MflushCache(b->p, b->v, b->n);
        for (int i = 0; i < 3; i++) ck(AX_ENGINE_RunSync(s[i].h, &s[i].d), "NPU run " + to_string(i + 1));
        AX_SYS_MinvalidateCache(e.p, e.v, e.n);
        return (float*)e.v;
    }
};
#else
// For tests on a PC: another program runs the encoder. Sends n (int32) and the mel, reads [125][640]; $HAAS_PIPE_IN /
// $HAAS_PIPE_OUT are named pipes.
struct Encoder {
    FILE *o, *i;
    vector<float> m, e;
    Encoder(const string&) : m(128 * T_MEL), e(T_ENC * D_ENC) {
        o = fopen(getenv("HAAS_PIPE_IN"), "wb");
        i = fopen(getenv("HAAS_PIPE_OUT"), "rb");
        if (!o || !i) throw runtime_error("pipes");
    }
    ~Encoder() {
        fclose(o);
        fclose(i);
    }
    float* mel() { return m.data(); }
    const float* run(int n) {
        int32_t k = n;
        fwrite(&k, 4, 1, o);
        fwrite(m.data(), 4, m.size(), o);
        fflush(o);
        if (fread(e.data(), 4, e.size(), i) != e.size()) throw runtime_error("encoder pipe closed");
        return e.data();
    }
};
#endif
