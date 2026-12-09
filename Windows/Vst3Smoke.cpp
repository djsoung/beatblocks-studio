#include "vst3.hpp"

#include <algorithm>
#include <cmath>
#include <iostream>
#include <stdexcept>

namespace {
void require(bool condition, const char* failure) {
    if (!condition) throw std::runtime_error(failure);
}
}

int main() {
    try {
        auto effects = bb::vst3::discover();
        const auto found = std::find_if(effects.begin(), effects.end(), [](const bb::vst3::Effect& effect) {
            return effect.name == "mda Overdrive";
        });
        require(found != effects.end(), "mda Overdrive not discovered");
        auto effect = *found;
        const auto parameters = bb::vst3::parameters(effect);
        const auto drive = std::find_if(parameters.begin(), parameters.end(), [](const auto& parameter) {
            return parameter.name == "Drive";
        });
        require(drive != parameters.end(), "Drive parameter not detected");

        const constexpr std::uint32_t rate = 44100;
        bb::AudioBuffer input{rate, 2, std::vector<float>(rate)};
        for (std::size_t i = 0; i < input.frames(); ++i) {
            input.samples[i * 2] = static_cast<float>(0.4 * std::sin(1382.3 * i / rate));
            input.samples[i * 2 + 1] = static_cast<float>(0.1 * std::sin(1885.0 * i / rate));
        }
        effect.parameterValues[drive->id] = 0.85;
        const auto stored = bb::vst3::effectToJson(effect).dump();
        const auto reopened = bb::vst3::effectFromJson(bb::vst3::Json::parse(stored));
        require(reopened && reopened->classID == effect.classID &&
            reopened->bundle == effect.bundle && reopened->parameterValues.at(drive->id) == 0.85,
            "saved effect or override did not round-trip");
        const auto output = bb::vst3::process(input, *reopened);
        require(output.sampleRate == rate && output.channels == 2 && output.frames() >= input.frames(),
            "processed audio rate, channels or length did not match");
        double difference = 0;
        for (std::size_t i = 0; i < input.samples.size(); ++i)
            difference += std::abs(input.samples[i] - output.samples[i]);
        require(difference > 1, "plug-in did not transform audio");

        auto lowered = *reopened;
        lowered.parameterValues[drive->id] = 0.05;
        const auto light = bb::vst3::process(input, lowered);
        double change = 0;
        for (std::size_t i = 0; i < input.samples.size(); ++i)
            change += std::abs(light.samples[i] - output.samples[i]);
        require(change > 1, "Drive change did not alter output");

        lowered.bypassed = true;
        require(bb::vst3::process(input, lowered).samples == input.samples, "Bypass altered audio");
        lowered.bypassed = false;
        lowered.classID = "00000000000000000000000000000000";
        bool failed = false;
        try { bb::vst3::process(input, lowered); }
        catch (const std::runtime_error&) { failed = true; }
        require(failed, "invalid plug-in class was not surfaced");
        require(bb::vst3::process(input, *reopened).samples == output.samples,
            "plug-in could not process again after failure");
        std::cout << "VST3 pass. " << effects.size() << " effects; "
            << parameters.size() << " parameters; stereo frames " << output.frames() << "; preset delta " << change << '\n';
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
