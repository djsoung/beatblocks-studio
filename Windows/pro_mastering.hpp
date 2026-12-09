#pragma once

#include "audio.hpp"

namespace bb {

struct ProMastering {
    bool enabled = false;
    double width = 1.0;
    double thresholdDB = 0.0;
    double ratio = 1.0;
    double ceilingDB = 0.0;
    double lowDB = 0.0;
    double highDB = 0.0;
};

namespace pro_mastering_detail {

inline double amplitude(double decibels) noexcept {
    return std::pow(10.0, decibels / 20.0);
}

inline double smoothing(double seconds, double sampleRate) noexcept {
    return -std::expm1(-1.0 / (seconds * sampleRate));
}

// Trapezoidal first-order low-pass. Subtract its output from the input for the complementary high-pass.
struct ShelfFilter {
    double coefficient;
    double state = 0;

    ShelfFilter(double frequency, double sampleRate) noexcept {
        constexpr double pi = 3.14159265358979323846;
        const double warped = std::tan(pi * frequency / sampleRate);
        coefficient = warped / (1.0 + warped);
    }

    double lowpass(double input) noexcept {
        const double movement = (input - state) * coefficient;
        const double low = state + movement;
        state = low + movement;
        return low;
    }
};

struct ToneChannel {
    ShelfFilter lowShelf;
    ShelfFilter highShelf;

    explicit ToneChannel(double sampleRate) noexcept : lowShelf(160, sampleRate), highShelf(2500, sampleRate) {}

    double process(double input, double lowGain, double highGain) noexcept {
        const double low = lowShelf.lowpass(input);
        const double high = input - highShelf.lowpass(input);
        return input + low * lowGain + high * highGain;
    }
};

inline double finiteSample(float sample) noexcept {
    return std::isfinite(sample) ? sample : 0.0;
}

} // namespace pro_mastering_detail

inline void applyProMastering(AudioBuffer& audio, const ProMastering& settings) {
    using audio_detail::bounded;
    using namespace pro_mastering_detail;

    if (!settings.enabled || !audio_detail::validBuffer(audio) || audio.samples.empty()) return;
    const bool stereo = audio.channels == 2;
    const double width = bounded(settings.width, 0.0, 2.0, 1.0);
    const double ratio = bounded(settings.ratio, 1.0, 20.0, 1.0);
    const double ceilingDB = bounded(settings.ceilingDB, -24.0, 0.0);
    const double lowDB = bounded(settings.lowDB, -12.0, 12.0);
    const double highDB = bounded(settings.highDB, -12.0, 12.0);
    const bool image = stereo && width != 1.0;
    const bool tone = lowDB != 0.0 || highDB != 0.0;
    const bool compress = ratio > 1.0;
    if (!image && !tone && !compress && ceilingDB == 0.0) return;

    ToneChannel leftTone(audio.sampleRate);
    ToneChannel rightTone(audio.sampleRate);
    const double lowGain = amplitude(lowDB) - 1.0;
    const double highGain = amplitude(highDB) - 1.0;
    const double threshold = amplitude(bounded(settings.thresholdDB, -60.0, 0.0));
    const double compressionSlope = 1.0 - 1.0 / ratio;
    const double attack = smoothing(0.010, audio.sampleRate);
    const double release = smoothing(0.100, audio.sampleRate);
    const double limiterRelease = smoothing(0.050, audio.sampleRate);
    const double ceiling = amplitude(ceilingDB);
    double compressorGain = 1.0;
    double limiterGain = 1.0;

    for (std::size_t offset = 0; offset < audio.samples.size(); offset += audio.channels) {
        double left = finiteSample(audio.samples[offset]);
        double right = stereo ? finiteSample(audio.samples[offset + 1]) : 0.0;
        if (tone) {
            left = leftTone.process(left, lowGain, highGain);
            if (stereo) right = rightTone.process(right, lowGain, highGain);
        }
        if (image) {
            const double mid = (left + right) * 0.5;
            const double side = (left - right) * (width * 0.5);
            left = mid + side;
            right = mid - side;
        }

        const double peak = std::max(std::abs(left), std::abs(right));
        if (compress) {
            const double target = peak > threshold ? std::pow(threshold / peak, compressionSlope) : 1.0;
            const double response = target < compressorGain ? attack : release;
            compressorGain += (target - compressorGain) * response;
        }
        const double compressedPeak = peak * compressorGain;
        const double allowed = compressedPeak > ceiling ? ceiling / compressedPeak : 1.0;
        limiterGain = std::min(allowed, limiterGain + (1.0 - limiterGain) * limiterRelease);
        const double gain = compressorGain * limiterGain;
        audio.samples[offset] = static_cast<float>(left * gain);
        if (stereo) audio.samples[offset + 1] = static_cast<float>(right * gain);
    }
}

} // namespace bb
