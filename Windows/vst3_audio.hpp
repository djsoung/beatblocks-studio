#pragma once

#include "audio.hpp"

#include <array>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <stdexcept>

namespace bb::vst3Audio {

// The helper and the app exchange little-endian stereo float samples.
inline constexpr std::uint32_t signature = 0x31564242;
inline constexpr std::size_t frameLimit = audio_detail::maximumMixFrames;

struct Header {
    std::uint32_t magic;
    std::uint32_t sampleRate;
    std::uint64_t frames;
};
static_assert(sizeof(Header) == 16);
static_assert(sizeof(float) == 4);

inline Header readHeader(std::ifstream& stream) {
    Header header{};
    if (!stream.read(reinterpret_cast<char*>(&header), sizeof(header)) ||
        header.magic != signature || !audio_detail::supportedRate(header.sampleRate) ||
        header.frames == 0 || header.frames > frameLimit) {
        throw std::runtime_error("Invalid VST3 scratch audio header.");
    }
    return header;
}

inline void writeHeader(std::ofstream& stream, std::uint32_t rate, std::uint64_t frames) {
    const Header header{signature, rate, frames};
    if (!stream.write(reinterpret_cast<const char*>(&header), sizeof(header))) {
        throw std::runtime_error("Could not write the VST3 scratch audio header.");
    }
}

inline void writeInput(const std::filesystem::path& path, const AudioBuffer& input) {
    if (!audio_detail::validBuffer(input) || input.frames() == 0 || input.frames() > frameLimit) {
        throw std::runtime_error("VST3 處理的音訊長度或格式不支援。");
    }
    std::ofstream stream(path, std::ios::binary);
    writeHeader(stream, input.sampleRate, input.frames());
    constexpr std::size_t block = 4096;
    std::array<float, block * 2> stereo{};
    for (std::size_t start = 0; start < input.frames(); start += block) {
        const auto frames = std::min(block, input.frames() - start);
        for (std::size_t offset = 0; offset < frames; ++offset) {
            const auto source = (start + offset) * input.channels;
            const float left = input.samples[source];
            const float right = input.samples[source + input.channels - 1];
            stereo[offset * 2] = std::isfinite(left) ? left : 0;
            stereo[offset * 2 + 1] = std::isfinite(right) ? right : 0;
        }
        stream.write(reinterpret_cast<const char*>(stereo.data()), frames * 2 * sizeof(float));
    }
    stream.close();
    if (!stream) throw std::runtime_error("無法寫入 VST3 暫存音訊。");
}

inline AudioBuffer readOutput(const std::filesystem::path& path, const AudioBuffer& input) {
    std::ifstream stream(path, std::ios::binary);
    const auto header = readHeader(stream);
    const auto bytes = header.frames * 2 * sizeof(float);
    if (header.sampleRate != input.sampleRate || header.frames < input.frames() ||
        header.frames - input.frames() > header.sampleRate * 10ull ||
        std::filesystem::file_size(path) != sizeof(Header) + bytes) {
        throw std::runtime_error("VST3 傳回的音訊格式不正確。");
    }
    AudioBuffer audio{header.sampleRate, 2, std::vector<float>(static_cast<std::size_t>(header.frames) * 2)};
    if (!stream.read(reinterpret_cast<char*>(audio.samples.data()), bytes)) {
        throw std::runtime_error("無法讀取 VST3 處理後的音訊。");
    }
    for (float& sample : audio.samples) if (!std::isfinite(sample)) sample = 0;
    return audio;
}

} // namespace bb::vst3Audio
