#pragma once

#include "audio.hpp"

#include <string_view>

namespace bb::clipfx {

inline constexpr std::array<const char*, 16> presets{
    "echo", "pingPong", "tapeEcho", "reverb", "roomReverb", "plateReverb",
    "lowPass", "highPass", "bandPass", "chorus", "flanger", "phaser",
    "tremolo", "gate", "bitCrusher", "overdrive"
};
inline constexpr std::array<const char*, 3> outPresets{"echoOut", "reverbOut", "vinylBrake"};
inline constexpr std::array<const char*, 4> divisions{"one", "half", "quarter", "eighth"};

inline double beatInterval(double bpm, std::string_view division) {
    double fraction = .5;
    const auto it = std::find_if(divisions.begin(), divisions.end(),
                                 [&](const char* option) { return option == division; });
    if (it != divisions.end()) fraction = 1.0 / (1 << std::distance(divisions.begin(), it));
    return 60.0 * fraction / (bpm >= 20 && bpm <= 400 ? bpm : 120);
}

inline double tailDuration(std::string_view preset, double interval) {
    if (preset == "echoOut") return std::min(8.0, 4 * interval);
    if (preset == "reverbOut") return std::min(4.0, std::max(.3, 3 * interval));
    return 0;
}

inline AudioBuffer take(const AudioBuffer& audio, double start, double end, double rate) {
    constexpr uint32_t outputRate = 48000;
    const size_t frames = std::max<size_t>(1, audio_detail::frameCount((end - start) / rate, outputRate));
    AudioBuffer trimmed{outputRate, 2, std::vector<float>(frames * 2)};
    const size_t limit = std::min(audio.frames(), static_cast<size_t>(std::ceil(end * audio.sampleRate)));
    if (!limit) return trimmed;
    for (size_t i = 0; i < frames; ++i) {
        const double index = (start + i * rate / outputRate) * audio.sampleRate;
        if (index >= limit) break;
        const auto a = static_cast<size_t>(index);
        const auto b = std::min(a + 1, limit - 1);
        const auto fraction = static_cast<float>(index - a);
        for (size_t ch = 0; ch < 2; ++ch) {
            const auto channel = std::min(ch, static_cast<size_t>(audio.channels - 1));
            const float left = audio.samples[a * audio.channels + channel];
            const float right = audio.samples[b * audio.channels + channel];
            trimmed.samples[i * 2 + ch] = left + fraction * (right - left);
        }
    }
    return trimmed;
}

inline void continuous(AudioBuffer& clip, std::string_view preset, double interval, float strength, float wet) {
    if (strength <= 0 || wet <= 0) return;
    constexpr double Tau = 6.283185307179586;
    const bool echo = preset == "echo" || preset == "pingPong" || preset == "tapeEcho";
    const bool reverb = preset == "reverb" || preset == "roomReverb" || preset == "plateReverb";
    const bool sweep = preset == "chorus" || preset == "flanger" || preset == "phaser";
    const double sampleRate = clip.sampleRate;
    const auto latency = static_cast<size_t>(std::max(2.0, (echo ? interval : reverb ? .12 : .055) * sampleRate));
    std::vector<float> delay(echo || reverb || sweep ? (latency + 1) * 2 : 0);
    std::array<float, 2> low{}, high{}, phaser{};
    const float cutoff = static_cast<float>(1 - std::exp(-Tau * (preset == "highPass"
        ? 70.0 + strength * strength * 5000.0 : 100 + (1 - strength) * 9000) / sampleRate));
    const float lower = static_cast<float>(1 - std::exp(-Tau * (100 + strength * 700) / sampleRate));
    const auto capacity = latency + 1;
    const auto quantize = std::max(4.f, 256.f * (1 - strength));
    const double modulation = Tau / (sampleRate * std::max(.025, interval));
    const float saturation = 1 + 14 * strength;
    for (size_t i = 0; i < clip.frames(); ++i) {
        const float wave = static_cast<float>(.5 + .5 * std::sin(i * modulation));
        const float flutter = static_cast<float>(.5 + .5 * std::sin(i * Tau * .51 / sampleRate));
        const auto sweepFrames = static_cast<size_t>((preset == "chorus" ? .013 + .009 * flutter
                                                                      : .001 + .005 * flutter) * sampleRate);
        const auto read = [&](size_t frames, size_t channel) {
            if (i < frames || frames >= capacity) return 0.0f;
            return delay[((i - frames) % capacity) * 2 + channel];
        };
        for (size_t ch = 0; ch < 2; ++ch) {
            auto& output = clip.samples[i * 2 + ch];
            const float dry = output;
            float effect = dry;
            if (echo) {
                effect = read(latency, preset == "pingPong" ? ch ^ 1 : ch);
                if (preset == "tapeEcho") {
                    low[ch] += .12f * (effect - low[ch]);
                    effect = std::tanh(low[ch] * 1.3f);
                }
                delay[(i % capacity) * 2 + ch] = dry + effect * (.1f + strength * .7f);
            } else if (reverb) {
                const double spacing = preset == "roomReverb" ? .012 : preset == "plateReverb" ? .023 : .017;
                for (size_t tap = 1; tap <= 4; ++tap)
                    effect += read(static_cast<size_t>(spacing * (tap + .17 * ch) * sampleRate), (ch + tap) % 2) * .19f;
                effect -= dry;
                delay[(i % capacity) * 2 + ch] = dry + effect * (.08f + strength * .35f);
            } else if (sweep) {
                if (preset == "phaser") {
                    const auto coefficient = .12f + .77f * flutter;
                    effect = coefficient * dry + phaser[ch];
                    phaser[ch] = dry - coefficient * effect;
                    effect = .5f * (effect - dry);
                } else {
                    effect = read(sweepFrames, ch);
                    delay[(i % capacity) * 2 + ch] = dry + effect * (preset == "flanger" ? strength * .55f : 0);
                }
            } else if (preset == "lowPass" || preset == "highPass" || preset == "bandPass") {
                low[ch] += cutoff * (dry - low[ch]);
                if (preset == "bandPass") {
                    high[ch] += lower * (low[ch] - high[ch]);
                    effect = low[ch] - high[ch];
                } else effect = preset == "lowPass" ? low[ch] : dry - low[ch];
            } else if (preset == "tremolo" || preset == "gate") {
                effect = dry * (1 - strength + strength * (preset == "gate" ? static_cast<float>(wave > .5f) : wave));
            } else if (preset == "overdrive") effect = std::tanh(dry * saturation) / std::tanh(saturation);
            else if (preset == "bitCrusher") effect = std::round(dry * quantize) / quantize;
            output = dry + wet * (effect - dry);
        }
    }
}

inline AudioBuffer ending(AudioBuffer& clip, std::string_view preset, double interval, float wet) {
    const auto rate = clip.sampleRate;
    const auto frames = clip.frames();
    AudioBuffer tail{rate, 2, {}};
    if (wet <= 0 || frames == 0) return tail;
    if (preset == "vinylBrake") {
        const auto count = std::max<size_t>(1, std::min(frames, static_cast<size_t>(interval * rate)));
        const auto start = frames - count;
        const auto before = clip.samples;
        for (size_t i = 0; i < count; ++i) {
            const double fraction = static_cast<double>(i) / count;
            const auto slowed = std::min(frames - 1, start + static_cast<size_t>(count * (fraction - .5 * fraction * fraction)));
            for (size_t ch = 0; ch < 2; ++ch) {
                const auto at = (start + i) * 2 + ch;
                clip.samples[at] += wet * (before[slowed * 2 + ch] * static_cast<float>(1 - fraction) - clip.samples[at]);
            }
        }
        return tail;
    }
    const auto seconds = tailDuration(preset, interval);
    if (seconds <= 0) return tail;
    const auto count = static_cast<size_t>(seconds * rate);
    const auto period = std::max<size_t>(1, static_cast<size_t>((preset == "reverbOut" ? .039 : interval) * rate));
    tail.samples.resize(count * 2);
    for (size_t i = 0; i < count; ++i) {
        const auto envelope = static_cast<float>(std::exp(-4.0 * i / count));
        const float level = wet * .72f * envelope * std::min(1.0f, static_cast<float>(count - i) / 256);
        for (size_t ch = 0; ch < 2; ++ch) {
            float signal = 0;
            if (preset == "echoOut") {
                const auto offset = period - i % period;
                if (offset <= frames) signal = clip.samples[(frames - offset) * 2 + ch];
            } else {
                for (size_t tap : {337u, 599u, 951u}) {
                    const size_t offset = 1 + ((i + tap + ch * 167) % period);
                    if (offset <= frames) signal += clip.samples[(frames - offset) * 2 + ch] / 3;
                }
            }
            tail.samples[i * 2 + ch] = level * signal;
        }
    }
    return tail;
}

inline void add(AudioBuffer& base, const AudioBuffer& layer) {
    if (base.samples.size() < layer.samples.size()) base.samples.resize(layer.samples.size());
    for (size_t i = 0; i < layer.samples.size(); ++i) base.samples[i] += layer.samples[i];
}

} // namespace bb::clipfx
