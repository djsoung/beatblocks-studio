#include "stem_engine.hpp"

#define ORT_API_MANUAL_INIT
#include "onnxruntime_cxx_api.h"

#include <windows.h>

#include <complex>
#include <memory>

namespace bb {
namespace {

namespace fs = std::filesystem;
using Complex = std::complex<float>;

constexpr int modelRate = 44100;
constexpr int fftSize = 4096;
constexpr int hop = 1024;
constexpr int bins = fftSize / 2 + 1;
constexpr int chunkFrames = 12 * modelRate;
constexpr int overlapFrames = 2 * modelRate;
constexpr int chunkStep = chunkFrames - overlapFrames;
constexpr double pi = 3.14159265358979323846;
constexpr std::uintmax_t modelBytes = 35625585;

struct CloseLibrary {
    void operator()(HMODULE handle) const { FreeLibrary(handle); }
};
using LibraryHandle = std::unique_ptr<std::remove_pointer_t<HMODULE>, CloseLibrary>;

void report(const StemProgressCallback& callback, StemStage stage, double fraction = 0) {
    if (callback && !callback({stage, fraction})) throw std::runtime_error("已取消 Stem 分離。");
}

fs::path appDirectory() {
    std::wstring path(32768, L'\0');
    const auto size = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
    if (size == 0 || size >= path.size()) throw std::runtime_error("無法找到 Stem 引擎的安裝位置。");
    path.resize(size);
    return fs::path(path).parent_path();
}

fs::path modelPath(const fs::path& runtime, std::string_view part) {
    return runtime / L"models" / ("umxhq_" + std::string(part) + ".onnx");
}

class OnnxRuntime {
    LibraryHandle library_;
    std::unique_ptr<Ort::Env> environment_;

public:
    explicit OnnxRuntime(const fs::path& directory) {
        const auto filename = directory / L"onnxruntime.dll";
        library_.reset(LoadLibraryExW(filename.c_str(), nullptr,
            LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS));
        if (!library_) {
            const auto code = GetLastError();
            if (code == ERROR_MOD_NOT_FOUND)
                throw std::runtime_error("Stem 引擎需要 Microsoft Visual C++ 執行元件。請重新執行 BeatBlocks 安裝程式。");
            throw std::runtime_error("無法載入 Stem 執行環境（Windows 錯誤 " + std::to_string(code) + "）。");
        }
        using GetApi = const OrtApiBase* (ORT_API_CALL*)();
        const auto getApiBase = reinterpret_cast<GetApi>(GetProcAddress(library_.get(), "OrtGetApiBase"));
        const auto* api = getApiBase ? getApiBase()->GetApi(ORT_API_VERSION) : nullptr;
        if (!api) throw std::runtime_error("Stem 執行環境與這個 BeatBlocks 版本不相容。");
        Ort::InitApi(api);
        environment_ = std::make_unique<Ort::Env>(ORT_LOGGING_LEVEL_ERROR, "BeatBlocksStem");
        environment_->DisableTelemetryEvents();
    }

    const Ort::Env& environment() const { return *environment_; }
};

const Ort::Env& onnxEnvironment(const fs::path& runtime) {
    static const OnnxRuntime loaded(runtime);
    return loaded.environment();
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

AudioBuffer resampleStereo(const AudioBuffer& input, const StemProgressCallback& progress) {
    AudioBuffer prepared{modelRate, 2, {}};
    const auto frames = std::max<size_t>(1, static_cast<size_t>(std::llround(input.duration() * modelRate)));
    prepared.samples.resize(frames * 2);
    if (input.sampleRate == modelRate) {
        for (size_t i = 0; i < frames; ++i) {
            if (i % modelRate == 0) report(progress, StemStage::starting);
            const float value = input.samples[i];
            prepared.samples[i * 2] = prepared.samples[i * 2 + 1] = std::isfinite(value) ? value : 0.f;
        }
        return prepared;
    }

    constexpr int taps = 32;
    constexpr int phases = 128;
    std::array<std::array<float, taps>, phases> kernel{};
    const double cutoff = .96 * std::min(1., static_cast<double>(modelRate) / input.sampleRate);
    for (int phase = 0; phase < phases; ++phase) {
        double sum = 0;
        for (int tap = 0; tap < taps; ++tap) {
            const double x = tap - taps / 2 + 1 - static_cast<double>(phase) / phases;
            const double angle = pi * cutoff * x;
            const double sinc = angle == 0 ? 1. : std::sin(angle) / angle;
            const double window = .5 + .5 * std::cos(pi * x / (taps / 2));
            sum += kernel[phase][tap] = static_cast<float>(sinc * window);
        }
        for (auto& coefficient : kernel[phase]) coefficient /= static_cast<float>(sum);
    }

    const double step = static_cast<double>(input.sampleRate) / modelRate;
    const int length = static_cast<int>(input.frames());
    for (size_t frame = 0; frame < frames; ++frame) {
        if (frame % modelRate == 0) report(progress, StemStage::starting);
        const double exactPosition = frame * step;
        const int center = static_cast<int>(exactPosition);
        const int phase = static_cast<int>((exactPosition - center) * phases);
        float left = 0.f;
        float right = 0.f;
        for (int tap = 0; tap < taps; ++tap) {
            const auto source = reflectedFrame(center + tap - taps / 2 + 1, length) * input.channels;
            const auto l = input.samples[source];
            const auto r = input.samples[source + input.channels - 1];
            const auto weight = kernel[phase][tap];
            if (std::isfinite(l)) left += weight * l;
            if (std::isfinite(r)) right += weight * r;
        }
        prepared.samples[frame * 2] = left;
        prepared.samples[frame * 2 + 1] = right;
    }
    return prepared;
}

class OpenUnmix {
    std::vector<Ort::Session> sessions_;
    const FourierTransform fft_;

public:
    OpenUnmix(const fs::path& runtime, const StemProgressCallback& progress) {
        const auto& environment = onnxEnvironment(runtime);
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(2);
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
        options.AddConfigEntry("session.intra_op.allow_spinning", "0");
        options.AddConfigEntry("session.inter_op.allow_spinning", "0");
        sessions_.reserve(stemPartNames.size());
        for (const auto part : stemPartNames) {
            report(progress, StemStage::starting);
            sessions_.emplace_back(environment, modelPath(runtime, part).c_str(), options);
        }
    }

    void separate(const float* input, int count, int start, int total, StemBank& stems,
                  double chunk, double chunks, const StemProgressCallback& progress) {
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
            report(progress, StemStage::separating, (chunk + static_cast<double>(part) / 5.) / chunks);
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
            report(progress, StemStage::separating, (chunk + .8 + .2 * static_cast<double>(stem) / used.size()) / chunks);
            auto& output = stems[part].samples;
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

} // namespace

StemEngine::StemEngine(fs::path runtime)
    : runtime_(runtime.empty() ? appDirectory() / L"StemEngine" : fs::absolute(std::move(runtime))) {}

bool StemEngine::available() const {
    std::error_code error;
    return fs::is_regular_file(runtime_ / L"onnxruntime.dll", error) &&
        std::all_of(stemPartNames.begin(), stemPartNames.end(), [&](const auto part) {
            return fs::file_size(modelPath(runtime_, part), error) == modelBytes;
        });
}

StemBank StemEngine::separate(const AudioBuffer& source, const StemProgressCallback& progress) const {
    if (!audio_detail::validBuffer(source) || source.frames() == 0)
        throw std::runtime_error("這個音檔無法進行 Stem 分離。");
    if (source.duration() > 600) throw std::runtime_error("Stem 分離支援 10 分鐘以內的音檔。");
    if (!available()) throw std::runtime_error("安裝資料夾缺少完整的 Open-Unmix Stem 引擎或模型。");
    report(progress, StemStage::starting);

    const AudioBuffer resampled = source.sampleRate == modelRate && source.channels == 2
        ? AudioBuffer{} : resampleStereo(source, progress);
    const auto& input = resampled.samples.empty() ? source : resampled;
    const int frames = static_cast<int>(input.frames());
    const int chunks = frames <= chunkFrames ? 1 : 1 + (frames - chunkFrames + chunkStep - 1) / chunkStep;
    StemBank stems;
    for (auto& stem : stems) stem = {modelRate, 2, std::vector<float>(input.samples.size())};

    try {
        OpenUnmix mixer(runtime_, progress);
        for (int chunk = 0; chunk < chunks; ++chunk) {
            const int start = chunk * chunkStep;
            report(progress, StemStage::separating, static_cast<double>(chunk) / chunks);
            mixer.separate(input.samples.data() + start * 2, std::min(chunkFrames, frames - start),
                start, frames, stems, chunk, chunks, progress);
        }
    } catch (const Ort::Exception& error) {
        throw std::runtime_error(std::string("Open-Unmix Stem 分離失敗。") + error.what());
    }

    auto& other = stems[2].samples;
    for (size_t i = 0; i < input.samples.size(); ++i) {
        if (i % (modelRate * 2) == 0)
            report(progress, StemStage::receiving, static_cast<double>(i) / input.samples.size());
        const auto sample = std::isfinite(input.samples[i]) ? input.samples[i] : 0.f;
        other[i] = sample - (stems[0].samples[i] + stems[1].samples[i] + stems[3].samples[i]);
    }
    report(progress, StemStage::receiving, 1.);
    return stems;
}

} // namespace bb
