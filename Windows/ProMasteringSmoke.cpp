#include "pro_mastering.hpp"

#include <cstdio>
#include <cstring>

namespace {

void require(bool condition, const char* explanation) {
    if (!condition) throw std::runtime_error(explanation);
}

bool near(double actual, double expected, double tolerance = 1e-5) {
    return std::abs(actual - expected) < tolerance;
}

void testBypass() {
    const auto nan = std::numeric_limits<float>::quiet_NaN();
    const bb::AudioBuffer original{48000, 2, {-0.0f, nan, 1.25f, -2.0f}};
    auto audio = original;
    bb::applyProMastering(audio, {false, 0.2, -30, 4, -8, 8, -3});
    bb::applyProMastering(audio, {true});
    require(std::memcmp(audio.samples.data(), original.samples.data(), sizeof(float) * audio.samples.size()) == 0,
            "Disabled or enabled neutral settings changed the original samples");

    bb::AudioBuffer mono{48000, 1, {0.4f, 0.6f}};
    bb::applyProMastering(mono, {true, 0.5});
    require(mono.samples == std::vector<float>{0.4f, 0.6f}, "Stereo width altered mono samples");
    bb::AudioBuffer malformed{48000, 2, {0.7f}};
    bb::applyProMastering(malformed, {true, 0.5, -12, 4});
    require(malformed.samples == std::vector<float>{0.7f}, "Incomplete stereo frame was modified");
}

void testStereoWidth() {
    const bb::AudioBuffer original{48000, 2, {0.6f, 0.2f, -0.2f, 0.2f}};
    auto narrow = original;
    bb::applyProMastering(narrow, {true, 0});
    require(near(narrow.samples[0], 0.4) && near(narrow.samples[1], 0.4)
            && near(narrow.samples[2], 0) && near(narrow.samples[3], 0),
            "Width zero must preserve Mid and remove Side");

    auto wide = original;
    bb::applyProMastering(wide, {true, 2});
    require(near(wide.samples[0], 0.8) && near(wide.samples[1], 0)
            && near(wide.samples[2], -0.4) && near(wide.samples[3], 0.4),
            "Wide imaging must double the Side without changing Mid");
}

void testCompression() {
    constexpr std::size_t loudFrames = 6000;
    bb::AudioBuffer audio{48000, 2, std::vector<float>(24000, 0.08f)};
    for (std::size_t frame = 0; frame < loudFrames; ++frame) {
        audio.samples[frame * 2] = 0.8f;
        audio.samples[frame * 2 + 1] = 0.16f;
    }
    bb::applyProMastering(audio, {true, 1, -12, 4});
    const double stable = audio.samples[(loudFrames - 1) * 2];
    require(audio.samples.front() > 0.79 && stable < 0.4 && stable > 0.3,
            "Unexpected compressor attack or steady-state level");
    require(near(audio.samples[(loudFrames - 1) * 2 + 1], stable * 0.2), "Compressor shifted L/R balance");
    require(audio.samples[loudFrames * 2] < audio.samples.back() && audio.samples.back() < 0.08,
            "Compressor release did not gradually restore loudness");
}

double toneEnergy(double frequency, double lowDB, double highDB) {
    constexpr unsigned rate = 48000;
    constexpr double twoPi = 6.28318530717958647692;
    bb::AudioBuffer audio{rate, 1, std::vector<float>(rate / 4)};
    for (std::size_t frame = 0; frame < audio.frames(); ++frame) {
        audio.samples[frame] = static_cast<float>(0.2 * std::sin(twoPi * frequency * frame / rate));
    }
    bb::applyProMastering(audio, {true, 1, 0, 1, 0, lowDB, highDB});
    double energy = 0;
    for (std::size_t frame = rate / 20; frame < audio.frames(); ++frame) {
        energy += audio.samples[frame] * audio.samples[frame];
    }
    return energy;
}

void testTone() {
    const double deepBass = toneEnergy(40, 0, 0);
    const double brightTreble = toneEnergy(10000, 0, 0);
    require(toneEnergy(40, 6, 0) / deepBass > 3.0, "Low shelf did not boost bass");
    require(toneEnergy(10000, 6, 0) / brightTreble < 1.02, "Low shelf boosted unrelated treble");
    require(toneEnergy(10000, 0, -6) / brightTreble < 0.35, "High shelf did not reduce treble");
    require(toneEnergy(40, 0, -6) / deepBass > 0.98, "High shelf reduced unrelated bass");
}

void testLimiter() {
    const auto nan = std::numeric_limits<float>::quiet_NaN();
    const auto inf = std::numeric_limits<float>::infinity();
    const bb::AudioBuffer source{8000, 2, {0.8f, 0.4f, 0.1f, -0.05f, nan, inf, -2.0f, 0.5f}};
    auto first = source;
    auto second = source;
    const bb::ProMastering settings{true, nan, nan, nan, -6, nan, nan};
    bb::applyProMastering(first, settings);
    bb::applyProMastering(second, settings);
    const double ceiling = std::pow(10.0, -6.0 / 20.0);
    require(first.samples == second.samples && first.samples[4] == 0 && first.samples[5] == 0,
            "Active processing failed to sanitize non-finite values deterministically");
    require(near(first.samples[0], ceiling) && near(first.samples[1], ceiling * 0.5)
            && near(first.samples[6], -ceiling) && near(first.samples[7], ceiling * 0.25),
            "Peak limit or channel linking was inaccurate");
    require(first.samples[2] > 0.06 && first.samples[2] < 0.065,
            "Limiter did not recover with a smooth release");
}

} // namespace

int main() {
    try {
        testBypass();
        testStereoWidth();
        testCompression();
        testTone();
        testLimiter();
        std::puts("Windows PRO mastering smoke checks passed");
        return 0;
    } catch (const std::exception& error) {
        std::fprintf(stderr, "%s\n", error.what());
        return 1;
    }
}
