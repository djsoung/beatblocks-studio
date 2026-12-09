#pragma once

#include "audio.hpp"

#include <functional>
#include <string_view>

namespace bb {

inline constexpr std::array<std::string_view, 4> stemPartNames{"drums", "bass", "other", "vocals"};
inline constexpr unsigned allStemParts = (1u << stemPartNames.size()) - 1u;
using StemBank = std::array<AudioBuffer, stemPartNames.size()>;

enum class StemStage { starting, separating, receiving };

struct StemProgress {
    StemStage stage;
    double fraction = 0;
};

// Runs on the calling thread. Return false to cancel and discard any partial result.
using StemProgressCallback = std::function<bool(const StemProgress&)>;

class StemEngine {
    std::filesystem::path runtime_;

public:
    explicit StemEngine(std::filesystem::path runtime = {});
    bool available() const;
    StemBank separate(const AudioBuffer& input, const StemProgressCallback& progress = {}) const;
};

inline AudioBuffer mixStemParts(const StemBank& bank, unsigned mask) {
    AudioBuffer mix = {bank.front().sampleRate, bank.front().channels, {}};
    mix.samples.resize(bank.front().samples.size());
    for (size_t part = 0; part < bank.size(); ++part) {
        if ((mask & (1u << part)) == 0) continue;
        const auto& stem = bank[part];
        if (stem.sampleRate != mix.sampleRate || stem.channels != mix.channels || stem.samples.size() != mix.samples.size())
            throw std::runtime_error("Stem 的取樣格式不一致。");
        for (size_t sample = 0; sample < mix.samples.size(); ++sample) mix.samples[sample] += stem.samples[sample];
    }
    return mix;
}

} // namespace bb
