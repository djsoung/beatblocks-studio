#include "stem_engine.hpp"

#include <iostream>
#include <numeric>

using namespace bb;

int main(int argc, char** argv) {
    try {
        const std::string_view mode = argc > 1 ? argv[1] : "";
        const bool mono = mode == "--mono48";
        const bool quiet = mode == "--silence";
        const bool shortInput = mode == "--tiny";
        const bool sustained = mode == "--sustained";
        AudioBuffer input;
        input.sampleRate = mono ? 48000 : 44100;
        input.channels = mono ? 1 : 2;
        const size_t length = shortInput ? 17 : input.sampleRate * (sustained ? 32 : 3) + 37;
        input.samples.resize(length * input.channels);
        constexpr double tau = 6.283185307179586;
        for (size_t frame = 0; !quiet && frame < input.frames(); ++frame) {
            const auto t = static_cast<double>(frame) / input.sampleRate;
            const auto transient = std::exp(-35 * std::fmod(t, .4));
            const auto center = .14 * std::sin(tau * 440 * t) + .16 * transient * std::sin(tau * 75 * t);
            input.samples[frame * input.channels] = static_cast<float>(center + .09 * std::sin(tau * 294 * t));
            if (!mono) input.samples[frame * 2 + 1] = static_cast<float>(center + .09 * std::sin(tau * 378 * t));
        }

        const StemEngine engine;
        if (!engine.available()) throw std::runtime_error("Missing staged StemEngine directory.");
        bool cancelReported = false;
        try {
            engine.separate(input, [&](const StemProgress& progress) {
                cancelReported = progress.stage == StemStage::starting;
                return false;
            });
            throw std::logic_error("Cancellation did not stop separation.");
        } catch (const std::runtime_error&) {
            if (!cancelReported) throw;
        }
        if (sustained) {
            bool cancelledMidRequest = false;
            try {
                engine.separate(input, [&](const StemProgress& progress) {
                    cancelledMidRequest = progress.stage == StemStage::separating && progress.fraction > 0;
                    return !cancelledMidRequest;
                });
                throw std::logic_error("Cancellation did not stop running inference.");
            } catch (const std::runtime_error&) {
                if (!cancelledMidRequest) throw;
            }
        }

        auto lastStage = StemStage::receiving;
        auto updated = std::chrono::steady_clock::now();
        const auto start = updated;
        const auto bank = engine.separate(input, [&](const StemProgress& progress) {
            const auto now = std::chrono::steady_clock::now();
            if (progress.stage != lastStage || now - updated >= std::chrono::seconds(15)) {
                std::cout << "stage=" << int(progress.stage) << " progress=" << progress.fraction << std::endl;
                lastStage = progress.stage;
                updated = now;
            }
            return true;
        });
        const auto expectedFrames = static_cast<size_t>(std::llround(input.duration() * 44100));
        for (size_t part = 0; part < bank.size(); ++part) {
            const auto& stem = bank[part];
            if (stem.channels != 2 || stem.sampleRate != 44100 || stem.frames() != expectedFrames)
                throw std::runtime_error("Unexpected stem length or sample format.");
            const float peak = std::accumulate(stem.samples.begin(), stem.samples.end(), 0.0f,
                [](float max, float sample) { return std::max(max, std::abs(sample)); });
            if (quiet && peak != 0.f) throw std::runtime_error("Silent input generated noise.");
            if (!quiet && !shortInput) {
                if (peak < 1e-6f) throw std::runtime_error("Separated stem was silent.");
                for (size_t previous = 0; previous < part; ++previous)
                    if (stem.samples == bank[previous].samples) throw std::runtime_error("Separated stems were identical.");
            }
            if (mixStemParts(bank, 1u << part).samples != stem.samples)
                throw std::runtime_error("Stem mask selected the wrong source.");
            std::cout << stemPartNames[part] << " frames=" << stem.frames() << " peak=" << peak << '\n';
        }

        if (!quiet && !mono) {
            const auto mix = mixStemParts(bank, allStemParts);
            double squaredError = 0;
            double signal = 0;
            for (size_t i = 0; i < mix.samples.size(); ++i) {
                const double error = static_cast<double>(mix.samples[i]) - input.samples[i];
                squaredError += error * error;
                signal += static_cast<double>(input.samples[i]) * input.samples[i];
            }
            const auto snr = 10 * std::log10(signal / std::max(squaredError, 1e-30));
            std::cout << "reconstruction dB=" << snr << '\n';
            if (snr < 100) throw std::runtime_error("Full stem mix does not reconstruct its source.");
        }
        std::cout << "PASS Windows Open-Unmix HQ four-stem separation in "
            << std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count() << " seconds\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
