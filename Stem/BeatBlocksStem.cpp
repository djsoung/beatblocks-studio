// Open-Unmix spectrogram inference and overlap-add use the Windows Stem engine's
// processing from commit 7cdd1ec. This helper takes PCM already converted by Core Audio.
#include "onnxruntime_cxx_api.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

namespace {

namespace fs = std::filesystem;
using Complex = std::complex<float>;
inline constexpr std::array<std::string_view, 4> stemPartNames{"drums", "bass", "other", "vocals"};
using StemBank = std::array<std::vector<float>, stemPartNames.size()>;

constexpr int modelRate = 44100;
constexpr int fftSize = 4096;
constexpr int hop = 1024;
constexpr int bins = fftSize / 2 + 1;
constexpr int chunkFrames = 12 * modelRate;
constexpr int overlapFrames = 2 * modelRate;
constexpr int chunkStep = chunkFrames - overlapFrames;
constexpr double pi = 3.14159265358979323846;
constexpr std::uintmax_t modelBytes = 35625585;

void printProgress(double fraction) {
    std::cout << fraction << std::endl;
}

class FourierTransform {
    std::array<unsigned, fftSize> reversed_{};
    std::array<Complex, fftSize> roots_{};

public:
    std::array<float, fftSize> hann{};

    FourierTransform() {
        for (unsigned i = 0; i < fftSize; ++i) {
            unsigned reversed = 0;
            for (unsigned bits = i, remaining = fftSize; remaining > 1; remaining >>= 1, bits >>= 1)
                reversed = (reversed << 1) | (bits & 1u);
            reversed_[i] = reversed;
            roots_[i] = std::polar(1.f, static_cast<float>(-2 * pi * i / fftSize));
            hann[i] = .5f - .5f * roots_[i].real();
        }
    }

    void run(std::array<Complex, fftSize>& buffer, bool inverse) const {
        for (unsigned i = 0; i < fftSize; ++i)
            if (i < reversed_[i]) std::swap(buffer[i], buffer[reversed_[i]]);
        for (unsigned block = 2; block <= fftSize; block *= 2) {
            for (unsigned offset = 0; offset < fftSize; offset += block) {
                for (unsigned i = 0; i < block / 2; ++i) {
                    const auto root = roots_[i * fftSize / block];
                    const auto even = buffer[offset + i];
                    const auto odd = buffer[offset + i + block / 2] * (inverse ? std::conj(root) : root);
                    buffer[offset + i] = even + odd;
                    buffer[offset + i + block / 2] = even - odd;
                }
            }
        }
    }
};

int reflectedFrame(int index, int length) {
    if (index >= 0 && index < length) return index;
    if (length == 1) return 0;
    const int period = (length - 1) * 2;
    const int wrapped = (index % period + period) % period;
    return wrapped < length ? wrapped : period - wrapped;
}

class OpenUnmix {
    Ort::Env environment_{ORT_LOGGING_LEVEL_ERROR, "BeatBlocksStem"};
    std::vector<Ort::Session> sessions_;
    const FourierTransform fft_;

public:
    explicit OpenUnmix(const fs::path& models) {
        environment_.DisableTelemetryEvents();
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(2);
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
        options.AddConfigEntry("session.intra_op.allow_spinning", "0");
        options.AddConfigEntry("session.inter_op.allow_spinning", "0");
        sessions_.reserve(stemPartNames.size());
        for (const auto part : stemPartNames) {
            const auto model = models / ("umxhq_" + std::string(part) + ".onnx");
            if (fs::file_size(model) != modelBytes) throw std::runtime_error("Incomplete Open-Unmix model.");
            sessions_.emplace_back(environment_, model.c_str(), options);
        }
    }

    void separate(const float* input, int count, int start, int total, StemBank& stems,
                  double chunk, double chunks) {
        if (std::all_of(input, input + count * 2, [](float sample) { return sample == 0.f; })) return;

        const int frames = 1 + count / hop;
        const auto spectrumSize = static_cast<size_t>(2) * bins * frames;
        const auto index = [=](int channel, int bin, int frame) {
            return (static_cast<size_t>(channel) * bins + bin) * frames + frame;
        };
        std::vector<Complex> spectrum(spectrumSize);
        std::vector<float> magnitude(spectrumSize);
        for (int channel = 0; channel < 2; ++channel) {
            for (int frame = 0; frame < frames; ++frame) {
                std::array<Complex, fftSize> buffer;
                for (int i = 0; i < fftSize; ++i) {
                    const auto position = reflectedFrame(frame * hop + i - fftSize / 2, count);
                    const float value = input[position * 2 + channel];
                    buffer[i] = fft_.hann[i] * (std::isfinite(value) ? value : 0.f);
                }
                fft_.run(buffer, false);
                for (int bin = 0; bin < bins; ++bin) {
                    const auto destination = index(channel, bin, frame);
                    spectrum[destination] = buffer[bin];
                    magnitude[destination] = std::abs(buffer[bin]);
                }
            }
        }

        const auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        const std::array<int64_t, 4> shape{1, 2, bins, frames};
        auto inputTensor = Ort::Value::CreateTensor<float>(memory, magnitude.data(), magnitude.size(), shape.data(), shape.size());
        constexpr const char* inputName = "mag";
        constexpr const char* outputName = "estimate";
        std::vector<Ort::Value> outputs;
        outputs.reserve(stemPartNames.size());
        std::array<const float*, 4> estimates{};
        std::vector<float> totalEstimate(spectrumSize);
        for (size_t part = 0; part < sessions_.size(); ++part) {
            printProgress((chunk + static_cast<double>(part) / 5.) / chunks);
            auto result = sessions_[part].Run(Ort::RunOptions{nullptr}, &inputName, &inputTensor, 1, &outputName, 1);
            outputs.push_back(std::move(result.front()));
            const auto info = outputs.back().GetTensorTypeAndShapeInfo();
            const auto outputShape = info.GetShape();
            if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || outputShape.size() != shape.size() ||
                !std::equal(outputShape.begin(), outputShape.end(), shape.begin()))
                throw std::runtime_error("Open-Unmix 回傳了不相符的音軌格式。");
            estimates[part] = outputs.back().GetTensorData<float>();
            for (size_t i = 0; i < spectrumSize; ++i) {
                const auto value = estimates[part][i];
                if (!std::isfinite(value)) throw std::runtime_error("Open-Unmix 回傳了無效的取樣資料。");
                totalEstimate[i] += std::max(0.f, value);
            }
        }

        std::vector<float> windowGain(count);
        for (int frame = 0; frame < frames; ++frame) {
            for (int i = 0; i < fftSize; ++i) {
                const int position = frame * hop + i - fftSize / 2;
                if (position >= 0 && position < count) windowGain[position] += fft_.hann[i] * fft_.hann[i];
            }
        }
        for (int i = 0; i < count; ++i) {
            const float fadeIn = start > 0 ? std::min(1.f, static_cast<float>(i) / overlapFrames) : 1.f;
            const float fadeOut = start + count < total ? std::min(1.f, static_cast<float>(count - i) / overlapFrames) : 1.f;
            windowGain[i] = std::min(fadeIn, fadeOut) / (fftSize * windowGain[i]);
        }

        // Use the estimated magnitudes as masks for the original complex spectrum.
        // The remaining Other signal is filled from the original mixture after overlap-add.
        constexpr std::array used{0, 1, 3};
        for (size_t stem = 0; stem < used.size(); ++stem) {
            const int part = used[stem];
            printProgress((chunk + .8 + .2 * static_cast<double>(stem) / used.size()) / chunks);
            auto& output = stems[part];
            for (int channel = 0; channel < 2; ++channel) {
                for (int frame = 0; frame < frames; ++frame) {
                    std::array<Complex, fftSize> buffer{};
                    for (int bin = 0; bin < bins; ++bin) {
                        const auto position = index(channel, bin, frame);
                        const auto sum = totalEstimate[position];
                        const float mask = sum > 1e-12f ? std::max(0.f, estimates[part][position]) / sum : 0.f;
                        buffer[bin] = spectrum[position] * mask;
                        if (bin != 0 && bin != bins - 1) buffer[fftSize - bin] = std::conj(buffer[bin]);
                    }
                    fft_.run(buffer, true);
                    for (int i = 0; i < fftSize; ++i) {
                        const int position = frame * hop + i - fftSize / 2;
                        if (position >= 0 && position < count) {
                            output[(start + position) * 2 + channel] +=
                                buffer[i].real() * fft_.hann[i] * windowGain[position];
                        }
                    }
                }
            }
        }
    }
};

std::vector<float> readPCM(const fs::path& path) {
    const auto bytes = fs::file_size(path);
    constexpr auto maxBytes = static_cast<std::uintmax_t>(600) * modelRate * 2 * sizeof(float);
    if (bytes < 2 * sizeof(float) || bytes > maxBytes || bytes % (2 * sizeof(float)) != 0) {
        throw std::runtime_error("Expected stereo float32 audio at 44.1 kHz, up to ten minutes long.");
    }
    std::vector<float> samples(bytes / sizeof(float));
    std::ifstream input(path, std::ios::binary);
    if (!input.read(reinterpret_cast<char*>(samples.data()), static_cast<std::streamsize>(bytes))) {
        throw std::runtime_error("Could not read the prepared audio file.");
    }
    for (auto& sample : samples) {
        if (!std::isfinite(sample)) sample = 0.f;
    }
    return samples;
}

void writePCM(const fs::path& path, const std::vector<float>& audio) {
    std::ofstream output(path, std::ios::binary | std::ios::trunc);
    output.write(reinterpret_cast<const char*>(audio.data()),
                 static_cast<std::streamsize>(audio.size() * sizeof(float)));
    output.close();
    if (!output) throw std::runtime_error("Could not write the separated stems.");
}

void separate(const fs::path& models, const std::vector<float>& input, const fs::path& destination) {
    if (!fs::is_directory(destination) || !fs::is_empty(destination)) {
        throw std::runtime_error("The output must be an empty directory.");
    }
    const int frames = static_cast<int>(input.size() / 2);
    const int chunks = frames <= chunkFrames ? 1 : 1 + (frames - chunkFrames + chunkStep - 1) / chunkStep;
    StemBank stems;
    for (auto& stem : stems) stem.resize(input.size());

    OpenUnmix mixer(models);
    for (int chunk = 0; chunk < chunks; ++chunk) {
        const int start = chunk * chunkStep;
        mixer.separate(input.data() + start * 2, std::min(chunkFrames, frames - start),
                       start, frames, stems, chunk, chunks);
    }
    for (size_t i = 0; i < input.size(); ++i) {
        stems[2][i] = input[i] - (stems[0][i] + stems[1][i] + stems[3][i]);
    }
    for (size_t part = 0; part < stems.size(); ++part) {
        writePCM(destination / (std::string(stemPartNames[part]) + ".pcm"), stems[part]);
    }
    printProgress(1.);
}

} // namespace

int main(int argc, char** argv) {
    if (argc != 4) {
        std::cerr << "Usage: BeatBlocksStem <models> <stereo-f32le-pcm> <output-directory>\n";
        return 2;
    }
    try {
        separate(argv[1], readPCM(argv[2]), argv[3]);
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
