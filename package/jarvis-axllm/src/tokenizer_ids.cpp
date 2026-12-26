// SPDX-License-Identifier: MIT (br2-jarvis)
// Replacement for StackFlow's Tokenizer.cpp: no real tokenizer in C++.
// "Encode" parses a JSON array of token ids, "Decode" returns a JSON array of token ids.
// Tokenization (chat template) is done by the Python OpenAI wrapper.
#include <algorithm>
#include "Tokenizer/Tokenizer.hpp"
#include "json.hpp"

std::vector<int> g_eos_ids;  // set by main() before LLM::Init

class IdTokenizer : public BaseTokenizer {
public:
    bool Init(std::string) override { return true; }
    bool Init(std::string, bool, bool) override { return true; }

    bool Encode(std::string input, std::vector<int> &output, ImageInfo) override
    {
        try {
            output = nlohmann::json::parse(input).get<std::vector<int>>();
            return true;
        } catch (const std::exception &) {
            output.clear();
            return false;
        }
    }
    std::vector<int> Encode(std::string input, ImageInfo info) override
    {
        std::vector<int> out;
        Encode(input, out, info);
        return out;
    }
    std::string Decode(const std::vector<int> &input) override { return nlohmann::json(input).dump(); }
    int GetBosID() override { return -1; }
    int GetEosID() override { return g_eos_ids.empty() ? -1 : g_eos_ids[0]; }
    std::string apply_chat_template() override { return ""; }
    bool isEnd(int id) override { return std::find(g_eos_ids.begin(), g_eos_ids.end(), id) != g_eos_ids.end(); }
};

std::shared_ptr<BaseTokenizer> CreateTokenizer(TokenizerType) { return std::make_shared<IdTokenizer>(); }
