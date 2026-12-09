#include "audio.hpp"

#include <cstdio>
#include <iterator>
#include <string>

namespace {

void require(bool condition, const char* explanation) {
    if (!condition) throw std::runtime_error(explanation);
}

bool near(double actual, double expected, double tolerance = 1e-5) {
    return std::abs(actual - expected) < tolerance;
}

void testMixing() {
    constexpr auto rate = 8000u;
    bb::AudioBuffer mono{rate, 1, std::vector<float>(rate, 0.5f)};
    bb::AudioBuffer stereo{rate, 2, std::vector<float>(rate * 2)};
    for (std::size_t i = 0; i < stereo.frames(); ++i) {
        stereo.samples[i * 2] = 0.125f;
        stereo.samples[i * 2 + 1] = 0.25f;
    }
    bb::MixClip first;
    first.audio = &mono;
    first.start = 0.25;
    first.end = 0.75;
    first.position = 0.5;
    first.rate = 2;
    first.fadeIn = 0.1;
    first.fadeOut = 0.05;
    first.gainDB = -6.020599913279624;
    first.pan = -0.5;
    bb::MixClip second;
    second.audio = &stereo;
    second.end = 0.75;
    second.position = 0.25;

    const bb::MixTrack a{{first}, 0.5};
    const bb::MixTrack b{{second}};
    const auto rendered = bb::renderMix({a, b}, 0.5, rate);
    const auto tap = [&](std::size_t frame, std::size_t channel) {
        return rendered.samples[frame * 2 + channel];
    };
    require(rendered.channels == 2 && rendered.frames() == rate && near(rendered.duration(), 1), "Timeline length or channels");
    require(tap(0, 0) == 0 && near(tap(2000, 0), 0.0625) && near(tap(2000, 1), 0.125), "Placement or stereo channels");
    require(near(tap(4000, 0), tap(2000, 0)) && near(tap(5999, 1), tap(2000, 1)), "Fade endpoints");
    require(near(tap(5000, 0), 0.125) && near(tap(5000, 1), 0.15625), "Fade plateau, gain, pan or master volume");

    auto solo = a;
    solo.solo = true;
    auto silent = b;
    silent.clips.front().audio = nullptr;
    const auto isolated = bb::renderMix({solo, silent}, 1, rate);
    require(isolated.frames() == rate && isolated.samples[4000] == 0
            && near(isolated.samples[10000], 0.125), "Solo preview or silent tail");

    first.fadeIn = 0;
    first.fadeOut = 0;
    first.panPoints = {{0.25, -1}, {0.75, 1}, {0.25, 0}};
    first.gainPoints = {{0.25, 0}, {0.75, -12}};
    const auto automated = bb::renderMix({{{first}}}, 1, rate);
    const auto level = automated.samples[10001];
    require(near(level, 0.1252968) && near(automated.samples[10000], level * 0.5),
            "Source-relative automation after trim and rate change");

    first.panPoints.clear();
    first.gainPoints.clear();
    first.gainDB = 12;
    const auto protectedMix = bb::renderMix({{{first, first}}}, 1, rate);
    require(near(protectedMix.samples[8000], 1) && near(protectedMix.samples[8001], 0.5),
            "Linked peak protection changed balance");

    first.position = 1e9;
    bool rejected = false;
    try {
        (void)bb::renderMix({{{first}}}, 1, rate);
    } catch (const std::runtime_error&) {
        rejected = true;
    }
    require(rejected, "Invalid positions must be rejected before allocation");

    bb::MixClip cutLeft;
    cutLeft.audio = &mono;
    cutLeft.position = 0.4 / rate;
    cutLeft.end = 4000.3 / rate;
    auto cutRight = cutLeft;
    cutRight.position += cutLeft.end;
    cutRight.start = cutLeft.end;
    cutRight.end = mono.duration();
    const auto splice = bb::renderMix({{{cutLeft, cutRight}}}, 1, rate);
    require(splice.frames() == rate && near(splice.samples[8000], 0.5),
            "A non-integer cut point inserted a one-sample gap or overlap");
}

void testTempo() {
    constexpr auto rate = 48000u;
    constexpr double start = 0.23;
    constexpr double period = 0.5;
    bb::AudioBuffer clicks{rate, 2, std::vector<float>(rate * 10 * 2)};
    require(!bb::estimateTempo(clicks), "Silence was returned as a beat grid");
    for (int beat = 0; beat < 20; ++beat) {
        const auto at = static_cast<std::size_t>(std::llround((start + beat * period) * rate));
        const float accent = beat % 4 == 0 ? 1 : 0.62f;
        for (std::size_t i = 0; i < 480; ++i) {
            clicks.samples[(at + i) * 2] = accent * static_cast<float>(1 - i / 480.0);
        }
    }
    const auto result = bb::estimateTempo(clicks);
    require(result && near(result->bpm, 120, 0.2) && near(result->firstBeat, start, 0.025),
            "Tempo or first-beat phase for 120 BPM clicks");
}

void testWav() {
    const auto stamp = std::chrono::steady_clock::now().time_since_epoch().count();
    const auto path = std::filesystem::temp_directory_path() / ("BeatBlocksAudioSmoke-" + std::to_string(stamp) + ".wav");
    bb::writeWav(path, {48000, 2, {-1, 1, 0, std::numeric_limits<float>::quiet_NaN()}});
    std::ifstream stream(path, std::ios::binary);
    const std::string file{std::istreambuf_iterator<char>(stream), std::istreambuf_iterator<char>()};
    stream.close();
    std::filesystem::remove(path);
    require(file.size() == 52 && file.compare(0, 4, "RIFF") == 0 && file.compare(8, 8, "WAVEfmt ") == 0
            && file.compare(36, 4, "data") == 0, "RIFF/WAV structure");
    const std::string pcm{"\x00\x80\xff\x7f\x00\x00\x00\x00", 8};
    require(file.compare(44, 8, pcm) == 0, "Signed little-endian PCM or nonfinite sample handling");
}

} // namespace

int main() {
    try {
        testMixing();
        testTempo();
        testWav();
        std::puts("BeatBlocks Windows audio smoke passed");
        return 0;
    } catch (const std::exception& error) {
        std::fprintf(stderr, "%s\n", error.what());
        return 1;
    }
}
