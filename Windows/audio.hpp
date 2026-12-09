#pragma once

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <limits>
#include <optional>
#include <stdexcept>
#include <vector>

namespace bb {

// Interleaved, floating-point mono or stereo samples. Time in the mixer is in seconds.
struct AudioBuffer {
    std::uint32_t sampleRate = 48000;
    std::uint16_t channels = 2;
    std::vector<float> samples;

    std::size_t frames() const noexcept { return channels == 0 ? 0 : samples.size() / channels; }
    double duration() const noexcept {
        return sampleRate == 0 ? 0 : static_cast<double>(frames()) / sampleRate;
    }
};

struct TimelineFade {
    double start = 0;
    double end = 0;
    bool fadeIn = false;
    double bend = 0;
};

struct ClipGainPoint {
    double time = 0;
    double decibels = 0;
};

struct ClipPanPoint {
    double time = 0;
    double pan = 0;
};

struct MixClip {
    const AudioBuffer* audio = nullptr;
    double start = 0;
    double end = 0;
    double position = 0;
    double rate = 1;
    double fadeIn = 0;
    double fadeOut = 0;
    double fadeInBend = 0;
    double fadeOutBend = 0;
    double gainDB = 0;
    double pan = 0;
    bool muted = false;
    std::vector<TimelineFade> timelineFades;
    std::vector<ClipGainPoint> gainPoints;
    std::vector<ClipPanPoint> panPoints;
};

struct MixTrack {
    std::vector<MixClip> clips;
    double volume = 1;
    bool muted = false;
    bool solo = false;
};

struct TempoEstimate {
    double bpm;
    double firstBeat;
};

namespace audio_detail {

// Match the macOS mixer budget. At 48 kHz this covers just over eleven minutes.
constexpr std::size_t maximumMixFrames = 32'000'000;

inline double bounded(double value, double low, double high, double fallback = 0) noexcept {
    return std::isfinite(value) ? std::clamp(value, low, high) : fallback;
}

inline bool supportedRate(std::uint32_t sampleRate) noexcept {
    return sampleRate >= 8000 && sampleRate <= 192000;
}

inline bool validBuffer(const AudioBuffer& audio) noexcept {
    return supportedRate(audio.sampleRate) && (audio.channels == 1 || audio.channels == 2)
        && audio.samples.size() % audio.channels == 0;
}

inline float sample(float value) noexcept {
    return std::isfinite(value) ? std::clamp(value, -1.0f, 1.0f) : 0;
}

inline std::size_t frameCount(double seconds, std::uint32_t rate) {
    const double frames = seconds * rate;
    if (!std::isfinite(frames) || frames < 0 || frames > maximumMixFrames) {
        throw std::runtime_error("The mix exceeds the supported length.");
    }
    return static_cast<std::size_t>(std::llround(frames));
}

inline float fadeCurve(double progress, double bend) noexcept {
    const double fraction = std::clamp(progress, 0.0, 1.0);
    const double adjusted = fraction + bend * fraction * (1 - fraction);
    return static_cast<float>(adjusted * adjusted * (3 - 2 * adjusted));
}

inline float edgeGain(std::size_t distance, std::size_t frames, double bend) noexcept {
    if (distance >= frames) return 1;
    if (frames == 1) return 0;
    return fadeCurve(static_cast<double>(distance) / (frames - 1), bend);
}

struct AutomationPoint {
    double time;
    double value;
};

template <typename Point>
inline std::vector<AutomationPoint> automationPoints(const std::vector<Point>& points, double Point::*value,
                                                     double minimum, double maximum) {
    std::vector<AutomationPoint> result;
    result.reserve(points.size());
    for (auto point = points.rbegin(); point != points.rend(); ++point) {
        if (!std::isfinite(point->time) || point->time < 0 || !std::isfinite((*point).*value)) continue;
        result.push_back({point->time, std::clamp((*point).*value, minimum, maximum)});
    }
    std::stable_sort(result.begin(), result.end(), [](const auto& a, const auto& b) { return a.time < b.time; });
    result.erase(std::unique(result.begin(), result.end(), [](const auto& a, const auto& b) {
        return a.time == b.time;
    }), result.end());
    return result;
}

inline double envelopeAt(const std::vector<AutomationPoint>& points, double time, double fallback,
                         std::size_t& next) noexcept {
    if (points.empty()) return fallback;
    while (next < points.size() && points[next].time <= time) ++next;
    if (next == 0) return points.front().value;
    if (next == points.size()) return points.back().value;
    const auto& left = points[next - 1];
    const auto& right = points[next];
    const double fraction = (time - left.time) / (right.time - left.time);
    return left.value + (right.value - left.value) * fraction;
}

struct MixVoice {
    const AudioBuffer& audio;
    const MixClip& clip;
    std::size_t position;
    std::size_t length;
    double sourceStart;
    std::size_t lastSourceFrame;
    double sourceStep;
    std::size_t fadeIn;
    std::size_t fadeOut;
    double fadeInBend;
    double fadeOutBend;
    float gain;
    double pan;
    std::vector<AutomationPoint> gainPoints;
    std::vector<AutomationPoint> panPoints;
};

inline void accumulate(const MixVoice& voice, AudioBuffer& mixed) noexcept {
    const auto& source = voice.audio.samples;
    const std::size_t channels = voice.audio.channels;
    const std::size_t right = channels - 1;
    auto* destination = mixed.samples.data() + voice.position * 2;
    const double inverseRate = 1.0 / mixed.sampleRate;
    const double inverseSourceRate = 1.0 / voice.audio.sampleRate;
    std::size_t nextGain = 0;
    std::size_t nextPan = 0;
    for (std::size_t frame = 0; frame < voice.length; ++frame) {
        const double sourceFrame = voice.sourceStart + static_cast<double>(frame) * voice.sourceStep;
        const auto leftIndex = std::min(static_cast<std::size_t>(sourceFrame), voice.lastSourceFrame);
        const auto rightIndex = std::min(leftIndex + 1, voice.lastSourceFrame);
        const float fraction = static_cast<float>(sourceFrame - leftIndex);
        const auto leftOffset = leftIndex * channels;
        const auto rightOffset = rightIndex * channels;
        const float leftSample = sample(source[leftOffset]);
        const float rightSample = sample(source[leftOffset + right]);
        const float interpolatedLeft = leftSample + (sample(source[rightOffset]) - leftSample) * fraction;
        const float interpolatedRight = rightSample + (sample(source[rightOffset + right]) - rightSample) * fraction;
        float envelope = std::min(edgeGain(frame, voice.fadeIn, voice.fadeInBend),
                                  edgeGain(voice.length - 1 - frame, voice.fadeOut, voice.fadeOutBend));
        for (const auto& fade : voice.clip.timelineFades) {
            if (!std::isfinite(fade.start) || !std::isfinite(fade.end) || fade.end <= fade.start) continue;
            const double time = (voice.position + frame) * inverseRate;
            const double progress = (time - fade.start) / (fade.end - fade.start);
            envelope = std::min(envelope, fadeCurve(fade.fadeIn ? progress : 1 - progress,
                                                    bounded(fade.bend, -1, 1)));
        }
        const double sourceTime = sourceFrame * inverseSourceRate;
        const double pan = envelopeAt(voice.panPoints, sourceTime, voice.pan, nextPan);
        float level = envelope * voice.gain;
        if (!voice.gainPoints.empty()) {
            const double decibels = envelopeAt(voice.gainPoints, sourceTime, 0, nextGain);
            level *= static_cast<float>(std::pow(10, decibels / 20));
        }
        destination[frame * 2] += interpolatedLeft * level * static_cast<float>(1 - std::max(0.0, pan));
        destination[frame * 2 + 1] += interpolatedRight * level * static_cast<float>(1 + std::min(0.0, pan));
    }
}

inline void put16(std::ostream& output, std::uint16_t value) {
    const char bytes[] = {static_cast<char>(value & 0xff), static_cast<char>(value >> 8)};
    output.write(bytes, sizeof(bytes));
}

inline void put32(std::ostream& output, std::uint32_t value) {
    put16(output, static_cast<std::uint16_t>(value));
    put16(output, static_cast<std::uint16_t>(value >> 16));
}

inline void writePcm(std::ostream& output, const AudioBuffer& audio) {
    const auto dataBytes = static_cast<std::uint32_t>(audio.samples.size() * 2);
    const auto frameBytes = static_cast<std::uint16_t>(audio.channels * 2);
    output.write("RIFF", 4);
    put32(output, dataBytes + 36);
    output.write("WAVEfmt ", 8);
    put32(output, 16);
    put16(output, 1);
    put16(output, audio.channels);
    put32(output, audio.sampleRate);
    put32(output, audio.sampleRate * frameBytes);
    put16(output, frameBytes);
    put16(output, 16);
    output.write("data", 4);
    put32(output, dataBytes);

    std::array<char, 8192> bytes;
    for (std::size_t first = 0; first < audio.samples.size(); first += bytes.size() / 2) {
        const auto count = std::min(bytes.size() / 2, audio.samples.size() - first);
        for (std::size_t i = 0; i < count; ++i) {
            const float value = sample(audio.samples[first + i]);
            const auto pcm = static_cast<std::int16_t>(std::lround(value * (value < 0 ? 32768 : 32767)));
            const auto word = static_cast<std::uint16_t>(pcm);
            bytes[i * 2] = static_cast<char>(word & 0xff);
            bytes[i * 2 + 1] = static_cast<char>(word >> 8);
        }
        output.write(bytes.data(), static_cast<std::streamsize>(count * 2));
        if (!output) throw std::runtime_error("Could not finish writing the WAV file.");
    }
}

} // namespace audio_detail

inline AudioBuffer renderMix(const std::vector<MixTrack>& tracks, double masterVolume = 1,
                             std::uint32_t sampleRate = 48000) {
    using namespace audio_detail;
    if (!supportedRate(sampleRate)) throw std::runtime_error("Unsupported mix sample rate.");
    const bool hasSolo = std::any_of(tracks.begin(), tracks.end(), [](const MixTrack& track) {
        return track.solo;
    });
    std::size_t length = 0;
    std::vector<MixVoice> voices;
    for (const auto& track : tracks) {
        const float volume = static_cast<float>(bounded(track.volume, 0, 1.5, 1));
        const bool audible = volume > 0 && !track.muted && (!hasSolo || track.solo);
        for (const auto& clip : track.clips) {
            if (!std::isfinite(clip.start) || clip.start < 0 || !std::isfinite(clip.end)
                || clip.end <= clip.start) {
                throw std::runtime_error("A clip has an invalid source range.");
            }
            const double rate = bounded(clip.rate, 0.5, 2, 1);
            const double duration = (clip.end - clip.start) / rate;
            const auto position = frameCount(clip.position, sampleRate);
            const auto finish = frameCount(clip.position + duration, sampleRate);
            const auto frames = std::max<std::size_t>(1, finish - position);
            if (frames > maximumMixFrames - position) {
                throw std::runtime_error("The mix exceeds the supported length.");
            }
            length = std::max(length, position + frames);
            if (!audible || clip.muted) continue;
            if (!clip.audio || !validBuffer(*clip.audio) || clip.audio->frames() == 0) {
                throw std::runtime_error("A clip is missing supported audio media.");
            }
            const double sourceDuration = clip.audio->duration();
            if (clip.start >= sourceDuration) {
                throw std::runtime_error("A clip starts past the end of its audio.");
            }
            const double mediaEnd = std::min(clip.end, sourceDuration);
            const auto mediaFinish = frameCount(clip.position + (mediaEnd - clip.start) / rate, sampleRate);
            const auto available = std::min(frames, std::max<std::size_t>(1, mediaFinish - position));
            const double sourceRate = clip.audio->sampleRate;
            const auto lastSample = static_cast<std::size_t>(std::max(0.0, std::ceil(mediaEnd * sourceRate) - 1));
            const double pan = bounded(clip.pan, -1, 1);
            const float gain = volume * static_cast<float>(std::pow(10, bounded(clip.gainDB, -60, 18) / 20));
            voices.push_back({*clip.audio, clip, position, available, clip.start * sourceRate,
                              std::min(lastSample, clip.audio->frames() - 1), sourceRate * rate / sampleRate,
                              frameCount(bounded(clip.fadeIn, 0, duration), sampleRate),
                              frameCount(bounded(clip.fadeOut, 0, duration), sampleRate),
                              bounded(clip.fadeInBend, -1, 1), bounded(clip.fadeOutBend, -1, 1),
                              gain, pan, automationPoints(clip.gainPoints, &ClipGainPoint::decibels, -60, 18),
                              automationPoints(clip.panPoints, &ClipPanPoint::pan, -1, 1)});
        }
    }

    AudioBuffer mixed{sampleRate, 2, std::vector<float>(length * 2)};
    for (const auto& voice : voices) accumulate(voice, mixed);

    // Linked peak protection preserves the L/R balance of overloaded material.
    const float gain = static_cast<float>(bounded(masterVolume, 0, 1.5, 1));
    const float release = static_cast<float>(1 - std::exp(-1.0 / (sampleRate * 0.05)));
    float protection = 1;
    for (std::size_t frame = 0; frame < length; ++frame) {
        auto& left = mixed.samples[frame * 2];
        auto& right = mixed.samples[frame * 2 + 1];
        left *= gain;
        right *= gain;
        const float peak = std::max(std::abs(left), std::abs(right));
        const float allowed = peak > 1 ? 1 / peak : 1;
        protection = std::min(allowed, protection + (1 - protection) * release);
        left = sample(left * protection);
        right = sample(right * protection);
    }
    return mixed;
}

inline std::optional<TempoEstimate> estimateTempo(const AudioBuffer& audio) {
    using namespace audio_detail;
    if (!validBuffer(audio) || audio.duration() < 4) return std::nullopt;

    const std::size_t hop = static_cast<std::size_t>(std::lround(audio.sampleRate * 0.01));
    const double hopSeconds = static_cast<double>(hop) / audio.sampleRate;
    const auto frames = std::min(audio.frames(), static_cast<std::size_t>(audio.sampleRate) * 120);
    std::vector<float> envelope(frames / hop);
    float previous = 0;
    float strongest = 0;
    for (std::size_t i = 0; i < envelope.size(); ++i) {
        float sum = 0;
        const auto first = i * hop * audio.channels;
        const auto end = first + hop * audio.channels;
        for (auto index = first; index < end; ++index) {
            const float value = sample(audio.samples[index]);
            sum += value * value;
        }
        const float level = std::log1p(24 * std::sqrt(sum / static_cast<float>(end - first)));
        envelope[i] = std::max(0.0f, level - previous);
        strongest = std::max(strongest, envelope[i]);
        previous = std::max(level, previous * 0.82f);
    }
    if (strongest < 0.01f) return std::nullopt;

    float mean = 0;
    for (const auto onset : envelope) mean += onset;
    mean /= static_cast<float>(envelope.size());

    const auto shortest = static_cast<std::size_t>(std::floor(60 / (200 * hopSeconds)));
    const auto longest = static_cast<std::size_t>(std::ceil(60 / (55 * hopSeconds)));
    const auto maximumLag = std::min(longest * 4 + 2, envelope.size() / 2);
    std::vector<float> correlation(maximumLag + 1);
    for (std::size_t lag = 1; lag <= maximumLag; ++lag) {
        float product = 0;
        float aEnergy = 0;
        float bEnergy = 0;
        for (auto index = lag; index < envelope.size(); ++index) {
            const float a = envelope[index - lag] - mean;
            const float b = envelope[index] - mean;
            product += a * b;
            aEnergy += a * a;
            bEnergy += b * b;
        }
        correlation[lag] = product / std::max(0.000001f, std::sqrt(aEnergy * bEnergy));
    }
    auto nearbyCorrelation = [&](std::size_t lag, std::size_t tolerance) {
        if (lag > maximumLag) return 0.0f;
        const auto end = std::min(lag + tolerance, maximumLag);
        const auto start = lag > tolerance ? lag - tolerance : 1;
        return *std::max_element(correlation.begin() + start, correlation.begin() + end + 1);
    };

    std::size_t bestLag = 0;
    float bestScore = 0.2f;
    for (auto lag = shortest; lag <= longest; ++lag) {
        const float match = correlation[lag];
        if (match < 0.18f || match < correlation[lag - 1] || match < correlation[lag + 1]) continue;
        const auto bpm = 60 / (lag * hopSeconds);
        const auto preference = std::max(0.0, 1 - std::abs(std::log2(bpm / 114)));
        const auto score = 0.65f * match + 0.25f * nearbyCorrelation(2 * lag, 1)
            + 0.12f * nearbyCorrelation(4 * lag, 2) - 0.08f * std::max(0.0f, correlation[lag / 2])
            + static_cast<float>(0.09 * preference);
        if (score > bestScore) {
            bestScore = score;
            bestLag = lag;
        }
    }
    if (bestLag == 0) return std::nullopt;

    const auto a = correlation[bestLag - 1];
    const auto b = correlation[bestLag];
    const auto c = correlation[bestLag + 1];
    const auto curvature = a - 2 * b + c;
    const auto correction = curvature < -0.0001f ? (a - c) / (2 * curvature) : 0;
    double period = (bestLag + correction) * hopSeconds;

    std::vector<AutomationPoint> peaks;
    for (std::size_t i = 0; i + 1 < envelope.size(); ++i) {
        if (envelope[i] < std::max(strongest * 0.11f, mean * 2)
            || (i > 0 && envelope[i] < envelope[i - 1]) || envelope[i] <= envelope[i + 1]) continue;
        const double time = i * hopSeconds;
        if (!peaks.empty() && time - peaks.back().time < 0.09) {
            if (envelope[i] > peaks.back().value) peaks.back() = {time, envelope[i]};
        } else {
            peaks.push_back({time, envelope[i]});
        }
    }
    if (peaks.size() < 5) return std::nullopt;

    // Find the beat phase, then fit observed attacks to it to reduce long-session drift.
    const double tolerance = std::min(0.06, period * 0.16);
    const auto phaseCount = static_cast<int>(std::lround(period * 2 / hopSeconds));
    double phase = 0;
    double phaseStrength = 0;
    for (int index = 0; index < phaseCount; ++index) {
        const double candidate = (period * index) / phaseCount;
        double score = 0;
        for (const auto& peak : peaks) {
            const double distance = std::abs(std::remainder(peak.time - candidate, period));
            score += peak.value * std::max(0.0, 1 - distance / tolerance);
        }
        if (score > phaseStrength) {
            phaseStrength = score;
            phase = candidate;
        }
    }

    double firstIndex = std::numeric_limits<double>::infinity();
    double lastIndex = -1;
    double weight = 0;
    double timeSum = 0;
    double indexSum = 0;
    double squares = 0;
    double products = 0;
    std::size_t locked = 0;
    for (const auto& peak : peaks) {
        const double index = std::round((peak.time - phase) / period);
        if (std::abs(peak.time - (phase + index * period)) > tolerance) continue;
        const double strength = peak.value;
        firstIndex = std::min(firstIndex, index);
        lastIndex = std::max(lastIndex, index);
        weight += strength;
        timeSum += strength * peak.time;
        indexSum += strength * index;
        squares += strength * index * index;
        products += strength * index * peak.time;
        ++locked;
    }
    if (locked < 5 || lastIndex - firstIndex < 4) return std::nullopt;
    const double variance = weight * squares - indexSum * indexSum;
    if (variance > 0) {
        const double fittedPeriod = (weight * products - indexSum * timeSum) / variance;
        if (std::abs(fittedPeriod - period) <= period * 0.01) {
            period = fittedPeriod;
            phase = (timeSum - period * indexSum) / weight;
        }
    }
    return TempoEstimate{60 / period, std::max(0.0, phase + firstIndex * period)};
}

inline void writeWav(const std::filesystem::path& path, const AudioBuffer& audio) {
    using namespace audio_detail;
    if (!validBuffer(audio) || audio.samples.size() > (std::numeric_limits<std::uint32_t>::max() - 36) / 2) {
        throw std::runtime_error("Unsupported WAV audio format or length.");
    }
    const auto prefix = std::chrono::steady_clock::now().time_since_epoch().count();
    std::filesystem::path staging;
    for (int attempt = 0; attempt < 32; ++attempt) {
        staging = path.parent_path() / (".beatblocks-export-" + std::to_string(prefix) + "-" + std::to_string(attempt));
        if (std::filesystem::create_directory(staging)) break;
        staging.clear();
    }
    if (staging.empty()) throw std::runtime_error("Could not prepare the WAV file.");
    const auto temporary = staging / "audio.wav";
    try {
        std::ofstream output(temporary, std::ios::binary);
        if (!output) throw std::runtime_error("Could not open the WAV file for writing.");
        writePcm(output, audio);
        output.close();
        if (!output) throw std::runtime_error("Could not finish writing the WAV file.");
        std::filesystem::rename(temporary, path);
    } catch (...) {
        std::error_code ignored;
        std::filesystem::remove(temporary, ignored);
        std::filesystem::remove(staging, ignored);
        throw;
    }
    std::error_code ignored;
    std::filesystem::remove(staging, ignored);
}

} // namespace bb
