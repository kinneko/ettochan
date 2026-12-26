/* SPDX-License-Identifier: MIT (br2-jarvis)
 * Wake word scoring for jarvis-talk: a wakeforge featurizer (waveform [1, N] -> features [1, T, dim]) and a
 * classifier head (features -> logit), both ONNX, on the ONNX Runtime C API. */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "onnxruntime_c_api.h"

typedef struct { OrtSession *s; char in[128], out[128]; } Net;
typedef struct { const OrtApi *a; OrtEnv *env; OrtMemoryInfo *mem; Net fe, head; int dim; } Wake;

static int bad(const OrtApi *a, OrtStatus *st) {
	if (!st) return 0;
	fprintf(stderr, "jarvis-wake: %s\n", a->GetErrorMessage(st));
	a->ReleaseStatus(st);
	return 1;
}

static int name_of(const OrtApi *a, OrtSession *s, OrtAllocator *al, int output, char *dst) {
	char *n = NULL;
	if (bad(a, output ? a->SessionGetOutputName(s, 0, al, &n) : a->SessionGetInputName(s, 0, al, &n))) return 1;
	int r = snprintf(dst, 128, "%s", n) >= 128;
	bad(a, a->AllocatorFree(al, n));
	return r;
}

static int net_open(Wake *w, const char *path, const OrtSessionOptions *so, Net *n) {
	OrtAllocator *al;
	return bad(w->a, w->a->CreateSession(w->env, path, so, &n->s)) || bad(w->a, w->a->GetAllocatorWithDefaultOptions(&al))
		|| name_of(w->a, n->s, al, 0, n->in) || name_of(w->a, n->s, al, 1, n->out);
}

void wake_close(Wake *w) {
	if (!w) return;
	if (w->mem) w->a->ReleaseMemoryInfo(w->mem);
	if (w->fe.s) w->a->ReleaseSession(w->fe.s);
	if (w->head.s) w->a->ReleaseSession(w->head.s);
	if (w->env) w->a->ReleaseEnv(w->env);
	free(w);
}

/* dim: features per frame. Returns NULL on error (reported on stderr). */
Wake *wake_open(const char *featurizer, const char *head, int dim) {
	const OrtApi *a = OrtGetApiBase()->GetApi(ORT_API_VERSION);
	Wake *w = a && dim > 0 ? calloc(1, sizeof *w) : NULL;
	OrtSessionOptions *so = NULL;
	if (!w) return NULL;
	w->a = a; w->dim = dim;
	int e = bad(a, a->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "jarvis-wake", &w->env)) || bad(a, a->CreateSessionOptions(&so))
		|| bad(a, a->SetIntraOpNumThreads(so, 1)) || bad(a, a->SetInterOpNumThreads(so, 1))
		|| bad(a, a->SetSessionGraphOptimizationLevel(so, ORT_ENABLE_ALL))
		|| bad(a, a->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &w->mem))
		|| net_open(w, featurizer, so, &w->fe) || net_open(w, head, so, &w->head);
	if (so) a->ReleaseSessionOptions(so);
	if (e) { wake_close(w); return NULL; }
	return w;
}

static OrtValue *run(Wake *w, Net *n, float *x, const int64_t *dims, size_t rank, float **y, size_t *count) {
	const OrtApi *a = w->a;
	const char *in[1] = {n->in}, *out[1] = {n->out};
	OrtValue *v = NULL, *r = NULL;
	OrtTensorTypeAndShapeInfo *info = NULL;
	size_t c = 1;
	for (size_t i = 0; i < rank; i++) c *= dims[i];
	int e = bad(a, a->CreateTensorWithDataAsOrtValue(w->mem, x, c * sizeof *x, dims, rank, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v))
		|| bad(a, a->Run(n->s, NULL, in, (const OrtValue *const *)&v, 1, out, 1, &r))
		|| bad(a, a->GetTensorTypeAndShape(r, &info)) || bad(a, a->GetTensorShapeElementCount(info, count))
		|| bad(a, a->GetTensorMutableData(r, (void **)y));
	if (info) a->ReleaseTensorTypeAndShapeInfo(info);
	if (v) a->ReleaseValue(v);
	if (e && r) { a->ReleaseValue(r); r = NULL; }
	return r;
}

/* What the microphone hears at the level of the speech the head was trained on: no DC, an even level (at most GAIN_MAX,
 * so that hiss stays hiss). Without it about half of the wake words are missed on the built-in microphone. */
#define LEVEL 0.06f
#define GAIN_MAX 30.0f
static void prepare(float *x, int n) {
	double m = 0, e = 0;
	for (int i = 0; i < n; i++) m += x[i];
	m /= n;
	for (int i = 0; i < n; i++) e += (x[i] - m) * (x[i] - m);
	float g = LEVEL / (sqrt(e / n) + 1e-9);
	if (g > GAIN_MAX) g = GAIN_MAX;
	for (int i = 0; i < n; i++) {
		float v = (x[i] - m) * g;
		x[i] = v > 1 ? 1 : v < -1 ? -1 : v;
	}
}

/* The probability (0..1) that the n samples hold the wake word, or -1 on error. mic: 1 for the built-in microphone,
 * 0 to score the samples as they are. */
float wake_score(Wake *w, const int16_t *pcm, int n, int mic) {
	float p = -1, *f, *l;
	size_t nf, nl;
	float *x = n > 0 ? malloc(n * sizeof *x) : NULL;
	if (!x) return p;
	for (int i = 0; i < n; i++) x[i] = pcm[i] / 32768.0f;
	if (mic) prepare(x, n);
	OrtValue *fv = run(w, &w->fe, x, (int64_t[]){1, n}, 2, &f, &nf);
	if (fv && nf >= (size_t)w->dim) {
		OrtValue *lv = run(w, &w->head, f, (int64_t[]){1, nf / w->dim, w->dim}, 3, &l, &nl);
		if (lv) {
			if (nl) p = 1 / (1 + expf(-l[0]));
			w->a->ReleaseValue(lv);
		}
	}
	if (fv) w->a->ReleaseValue(fv);
	free(x);
	return p;
}
