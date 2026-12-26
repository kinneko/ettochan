// SPDX-License-Identifier: MIT (br2-jarvis)
// axllm-p128: standalone NPU LLM server for single-prefill ("p128"/"p256") ax630c models,
// using M5Stack StackFlow's LLM runner (class LLM in main_llm/src/runner/LLM.hpp, MIT) without StackFlow.
//
// POST /generate  {"token_ids":[...], "max_new_tokens":N}
//   -> application/x-ndjson stream: {"tokens":[...],"tps":x} ... then {"done":true,"tokens":[all],"tps":x,"ms":t}
//   or {"error":"..."} (HTTP 400) when the prompt does not fit the single prefill window.
// GET  /info      model limits (prefill_token_num, max_token_len, ...)
// POST /stop      stops the running generation
#include <atomic>
#include <chrono>
#include <csignal>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <mutex>
#include <string>

#include "LLM.hpp"
#include "httplib.h"
#include "json.hpp"

extern std::vector<int> g_eos_ids;

static LLM g_llm;
static std::mutex g_gen_mutex;

struct GenCtx {
    httplib::DataSink *sink = nullptr;
    int emitted              = 0;
    int max_new              = 0;
    bool client_gone         = false;
};
static GenCtx *g_ctx = nullptr;  // only touched while g_gen_mutex is held

static void on_tokens(int *p, int n, const char *, float tps, void *)
{
    GenCtx *c = g_ctx;
    if (!c) return;
    nlohmann::json j;
    j["tokens"] = std::vector<int>(p, p + n);
    j["tps"]    = tps;
    std::string line = j.dump() + "\n";
    if (!c->client_gone && !c->sink->write(line.data(), line.size())) {
        c->client_gone = true;
        g_llm.Stop();
    }
    c->emitted += n;
    if (c->max_new > 0 && c->emitted >= c->max_new) g_llm.Stop();
}

static httplib::Server *g_svr = nullptr;
static volatile sig_atomic_t g_quit = 0;
static void on_signal(int)
{
    g_quit = 1;
    g_llm.Stop();
    if (g_svr) g_svr->stop();
}

static std::string arg(int argc, char **argv, const char *key, const char *def)
{
    for (int i = 1; i + 1 < argc; i++)
        if (std::string(argv[i]) == key) return argv[i + 1];
    return def;
}

int main(int argc, char **argv)
{
    // Model files (defaults: TinySwallow 1.5B for ModuleLLM, package llm-model-tinyswallow-1.5b-ax630c)
    std::string dir = arg(argc, argv, "--model_dir", "/opt/m5stack/data/tinyswallow-1.5b-ax630c");
    LLMAttrType attr;
    attr.template_filename_axmodel = dir + "/" + arg(argc, argv, "--template", "qwen2_p128_l%d_together.axmodel");
    attr.axmodel_num               = std::atoi(arg(argc, argv, "--axmodel_num", "28").c_str());
    attr.filename_post_axmodel     = dir + "/" + arg(argc, argv, "--post", "qwen2_post.axmodel");
    attr.filename_tokens_embed     = dir + "/" + arg(argc, argv, "--embed", "model.embed_tokens.weight.bfloat16.bin");
    attr.tokens_embed_num          = std::atoi(arg(argc, argv, "--embed_num", "151936").c_str());
    attr.tokens_embed_size         = std::atoi(arg(argc, argv, "--embed_size", "1536").c_str());
    attr.post_config_path          = arg(argc, argv, "--post_config", "");
    attr.max_token_len             = std::atoi(arg(argc, argv, "--max_token_len", "100000").c_str());  // clamped by the model
    attr.b_use_mmap_load_embed     = true;
    attr.tokenizer_type            = TKT_HTTP;  // ignored: tokenizer_ids.cpp

    // Sampling (applied on top of post_config; LLM::Init re-applies these fields)
    attr.enable_temperature        = true;
    attr.temperature               = std::atof(arg(argc, argv, "--temperature", "0.7").c_str());
    attr.enable_top_k_sampling     = true;
    attr.top_k                     = std::atoi(arg(argc, argv, "--top_k", "10").c_str());
    attr.enable_top_p_sampling     = false;
    attr.enable_repetition_penalty = std::atof(arg(argc, argv, "--repetition_penalty", "1.1").c_str()) > 1.0f;
    attr.repetition_penalty        = std::atof(arg(argc, argv, "--repetition_penalty", "1.1").c_str());
    attr.penalty_window            = 50;
    attr.runing_callback           = on_tokens;

    g_eos_ids.clear();
    {
        std::string eos = arg(argc, argv, "--eos", "151645,151643");  // <|im_end|>, <|endoftext|>
        size_t s = 0;
        while (s < eos.size()) {
            size_t e = eos.find(',', s);
            if (e == std::string::npos) e = eos.size();
            g_eos_ids.push_back(std::atoi(eos.substr(s, e - s).c_str()));
            s = e + 1;
        }
    }
    std::string host = arg(argc, argv, "--host", "127.0.0.1");
    int port         = std::atoi(arg(argc, argv, "--port", "8090").c_str());

    // NPU system init (StackFlow's llm_llm main.cpp does this before LLM::Init)
    if (AX_SYS_Init() != 0) fprintf(stderr, "AX_SYS_Init failed\n");
    {
        AX_ENGINE_NPU_ATTR_T npu_attr;
        memset(&npu_attr, 0, sizeof(npu_attr));
        int ret = AX_ENGINE_Init(&npu_attr);
        if (ret != 0) {
            fprintf(stderr, "AX_ENGINE_Init failed 0x%x\n", ret);
            AX_SYS_Deinit();
            return 1;
        }
    }
    if (!g_llm.Init(attr)) {
        fprintf(stderr, "LLM init failed\n");
        AX_ENGINE_Deinit();
        AX_SYS_Deinit();
        return 1;
    }
    LLMAttrType *a = g_llm.getAttr();
    fprintf(stderr, "ready: prefill_token_num=%d max_token_len=%d kv_cache_num=%d\n", a->prefill_token_num,
            a->max_token_len, a->kv_cache_num);

    httplib::Server svr;
    svr.Get("/info", [](const httplib::Request &, httplib::Response &res) {
        LLMAttrType *a = g_llm.getAttr();
        nlohmann::json j;
        j["prefill_token_num"] = a->prefill_token_num;
        j["max_token_len"]     = a->max_token_len;
        j["kv_cache_num"]      = a->kv_cache_num;
        j["eos"]               = g_eos_ids;
        res.set_content(j.dump(), "application/json");
    });
    svr.Post("/stop", [](const httplib::Request &, httplib::Response &res) {
        g_llm.Stop();
        res.set_content("{\"ok\":true}", "application/json");
    });
    svr.Post("/generate", [](const httplib::Request &req, httplib::Response &res) {
        std::vector<int> ids;
        int max_new = 0;
        try {
            auto j  = nlohmann::json::parse(req.body);
            ids     = j.at("token_ids").get<std::vector<int>>();
            max_new = j.value("max_new_tokens", 0);
        } catch (const std::exception &e) {
            res.status = 400;
            res.set_content(nlohmann::json({{"error", std::string("bad request: ") + e.what()}}).dump(), "application/json");
            return;
        }
        LLMAttrType *a = g_llm.getAttr();
        if (ids.empty() || (int)ids.size() > a->prefill_token_num) {
            res.status = 400;
            res.set_content(nlohmann::json({{"error", "prompt has " + std::to_string(ids.size()) +
                                                          " tokens; must be 1.." + std::to_string(a->prefill_token_num)}})
                                .dump(),
                            "application/json");
            return;
        }
        res.set_chunked_content_provider(
            "application/x-ndjson", [ids, max_new](size_t, httplib::DataSink &sink) {
                std::lock_guard<std::mutex> lk(g_gen_mutex);
                GenCtx ctx;
                ctx.sink    = &sink;
                ctx.max_new = max_new;
                g_ctx       = &ctx;
                auto t0     = std::chrono::steady_clock::now();
                std::string all = g_llm.Run(nlohmann::json(ids).dump());
                g_ctx           = nullptr;
                double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
                nlohmann::json j;
                j["done"] = true;
                try {
                    j["tokens"] = nlohmann::json::parse(all);
                } catch (...) {
                    j["tokens"] = nlohmann::json::array();
                }
                j["ms"]          = ms;
                std::string line = j.dump() + "\n";
                if (!ctx.client_gone) sink.write(line.data(), line.size());
                sink.done();
                return true;
            });
    });
    // SIGTERM/SIGINT: stop generation and the server, then release the models and the NPU (frees CMM)
    g_svr = &svr;
    signal(SIGTERM, on_signal);
    signal(SIGINT, on_signal);
    fprintf(stderr, "listening on %s:%d\n", host.c_str(), port);
    bool ok = svr.listen(host.c_str(), port);
    fprintf(stderr, "shutting down\n");
    {
        std::lock_guard<std::mutex> lk(g_gen_mutex);
        g_llm.Deinit();
    }
    AX_ENGINE_Deinit();
    AX_SYS_Deinit();
    return ok || g_quit ? 0 : 1;
}
