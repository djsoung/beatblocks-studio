#pragma once

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mmsystem.h>
#include <objbase.h>

#include "audio.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <limits>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace bb {
namespace windowsAudio {

inline void check(HRESULT result, const char* operation) {
    if (FAILED(result)) {
        throw std::runtime_error(std::string(operation) + "失敗（Windows 錯誤 " +
                                 std::to_string(static_cast<std::uint32_t>(result)) + "）。");
    }
}

inline void checkOutput(MMRESULT result, const char* operation) {
    if (result != MMSYSERR_NOERROR) {
        throw std::runtime_error(std::string(operation) + "失敗（音訊裝置錯誤 " +
                                 std::to_string(result) + "）。");
    }
}

class MediaFoundation {
    bool ownsApartment_ = false;

public:
    MediaFoundation() {
        const auto com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        // A GUI caller may already have initialized COM as STA.
        if (com != RPC_E_CHANGED_MODE) {
            check(com, "初始化 COM");
            ownsApartment_ = true;
        }
        const auto result = MFStartup(MF_VERSION);
        if (FAILED(result) && ownsApartment_) CoUninitialize();
        check(result, "啟動 Windows 音訊解碼");
    }

    ~MediaFoundation() {
        MFShutdown();
        if (ownsApartment_) CoUninitialize();
    }

    MediaFoundation(const MediaFoundation&) = delete;
    MediaFoundation& operator=(const MediaFoundation&) = delete;
};

template<class Interface>
class ComObject {
    Interface* ptr_ = nullptr;

public:
    ComObject() = default;
    ~ComObject() { if (ptr_) ptr_->Release(); }
    ComObject(const ComObject&) = delete;
    ComObject& operator=(const ComObject&) = delete;

    Interface* operator->() const noexcept { return ptr_; }
    Interface* get() const noexcept { return ptr_; }
    Interface** put() noexcept { return &ptr_; }
};

class LockedBuffer {
    IMFMediaBuffer* buffer_;

public:
    BYTE* data = nullptr;
    DWORD size = 0;

    explicit LockedBuffer(IMFMediaBuffer* buffer) : buffer_(buffer) {
        check(buffer_->Lock(&data, nullptr, &size), "讀取解碼後的音訊");
    }

    ~LockedBuffer() { buffer_->Unlock(); }
    LockedBuffer(const LockedBuffer&) = delete;
    LockedBuffer& operator=(const LockedBuffer&) = delete;
};

struct DecodedFormat {
    UINT32 rate = 0;
    UINT32 channels = 0;
    UINT32 bits = 0;
    UINT32 block = 0;
    UINT32 speakerMask = 0;
    bool floatingPoint = false;
};

inline DecodedFormat readFormat(IMFSourceReader* reader) {
    ComObject<IMFMediaType> type;
    check(reader->GetCurrentMediaType(MF_SOURCE_READER_FIRST_AUDIO_STREAM, type.put()), "讀取解碼格式");
    DecodedFormat format;
    GUID subtype{};
    check(type->GetGUID(MF_MT_SUBTYPE, &subtype), "讀取取樣格式");
    check(type->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &format.rate), "讀取取樣率");
    check(type->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &format.channels), "讀取聲道數");
    check(type->GetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, &format.bits), "讀取位元深度");
    check(type->GetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, &format.block), "讀取取樣框大小");
    type->GetUINT32(MF_MT_AUDIO_CHANNEL_MASK, &format.speakerMask);
    format.floatingPoint = IsEqualGUID(subtype, MFAudioFormat_Float);
    const auto isPCM = IsEqualGUID(subtype, MFAudioFormat_PCM);
    if ((!format.floatingPoint && !isPCM) || format.channels < 1 || format.channels > 32 ||
        format.rate < 1 || format.rate > 768000 || format.block != format.channels * (format.bits / 8) ||
        (format.floatingPoint ? format.bits != 32
            : (format.bits != 8 && format.bits != 16 && format.bits != 24 && format.bits != 32))) {
        throw std::runtime_error("這個音檔使用不支援的取樣格式。");
    }
    return format;
}

inline float decodeSample(const BYTE* bytes, const DecodedFormat& format) noexcept {
    if (format.floatingPoint) {
        float value;
        std::memcpy(&value, bytes, sizeof(value));
        return std::isfinite(value) ? value : 0.f;
    }
    if (format.bits == 8) return (static_cast<int>(*bytes) - 128) / 128.f;
    std::uint32_t value = 0;
    for (UINT32 i = 0; i < format.bits / 8; ++i) value |= std::uint32_t(bytes[i]) << (8 * i);
    const auto sign = std::int64_t{1} << (format.bits - 1);
    const auto sample = static_cast<std::int64_t>(value) - ((value & sign) ? sign * 2 : 0);
    return static_cast<float>(static_cast<double>(sample) / static_cast<double>(sign));
}

inline std::array<std::pair<float, float>, 32> stereoWeights(const DecodedFormat& format) {
    std::array<std::pair<float, float>, 32> weights{};
    if (format.channels <= 2) return weights;
    constexpr float surround = 0.707107f;
    DWORD mask = format.speakerMask;
    float leftTotal = 0;
    float rightTotal = 0;
    for (UINT32 i = 0; i < format.channels; ++i) {
        const DWORD speaker = mask & (0u - mask);
        mask &= ~speaker;
        switch (speaker) {
        case 0x1: weights[i] = {1, 0}; break;            // Front left
        case 0x2: weights[i] = {0, 1}; break;            // Front right
        case 0x8: weights[i] = {.25f, .25f}; break;      // LFE
        case 0x10: case 0x40: case 0x200: weights[i] = {surround, 0}; break;
        case 0x20: case 0x80: case 0x400: weights[i] = {0, surround}; break;
        case 0:
            if (i == 0) { weights[i] = {1, 0}; break; }
            if (i == 1) { weights[i] = {0, 1}; break; }
            [[fallthrough]];
        default: weights[i] = {surround, surround}; break;
        }
        leftTotal += weights[i].first;
        rightTotal += weights[i].second;
    }
    for (auto& [left, right] : weights) {
        left /= std::max(1.f, leftTotal);
        right /= std::max(1.f, rightTotal);
    }
    return weights;
}

inline std::int16_t toPCM(float value) noexcept {
    if (!std::isfinite(value)) return 0;
    return static_cast<std::int16_t>(std::lround(std::clamp(value, -1.f, 32767.f / 32768.f) * 32768.f));
}

} // namespace windowsAudio

inline AudioBuffer decodeAudioLimited(const std::filesystem::path& path, double maximumSeconds) {
    using namespace windowsAudio;
    MediaFoundation foundation;
    ComObject<IMFSourceReader> reader;
    const auto file = std::filesystem::absolute(path);
    check(MFCreateSourceReaderFromURL(file.c_str(), nullptr, reader.put()), "開啟音檔");
    check(reader->SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS, FALSE), "重設媒體串流");
    check(reader->SetStreamSelection(MF_SOURCE_READER_FIRST_AUDIO_STREAM, TRUE), "選取音訊串流");

    ComObject<IMFMediaType> request;
    check(MFCreateMediaType(request.put()), "建立音訊格式");
    check(request->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio), "設定音訊類型");
    check(request->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_Float), "選擇浮點取樣格式");
    if (FAILED(reader->SetCurrentMediaType(MF_SOURCE_READER_FIRST_AUDIO_STREAM, nullptr, request.get()))) {
        check(request->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM), "選擇 PCM 取樣格式");
        check(reader->SetCurrentMediaType(MF_SOURCE_READER_FIRST_AUDIO_STREAM, nullptr, request.get()), "解碼音檔");
    }

    auto format = readFormat(reader.get());
    auto downmix = stereoWeights(format);
    AudioBuffer audio;
    audio.sampleRate = format.rate;
    audio.channels = static_cast<std::uint16_t>(std::min<UINT32>(2, format.channels));
    constexpr std::size_t sampleLimit = 1024ull * 1024 * 1024 / sizeof(float);
    const bool limited = std::isfinite(maximumSeconds) && maximumSeconds > 0;
    for (;;) {
        DWORD flags = 0;
        ComObject<IMFSample> sample;
        check(reader->ReadSample(MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, nullptr, &flags, nullptr, sample.put()),
              "解碼音訊取樣");
        if (flags & MF_SOURCE_READERF_ERROR) throw std::runtime_error("Windows 無法完成這個音檔的解碼。");
        if (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) {
            const auto updated = readFormat(reader.get());
            if (updated.rate != format.rate || updated.channels != format.channels || updated.bits != format.bits ||
                updated.block != format.block || updated.speakerMask != format.speakerMask ||
                updated.floatingPoint != format.floatingPoint) {
                if (!audio.samples.empty()) throw std::runtime_error("音檔在播放途中切換了取樣格式。");
                format = updated;
                downmix = stereoWeights(format);
                audio.sampleRate = format.rate;
                audio.channels = static_cast<std::uint16_t>(std::min<UINT32>(2, format.channels));
            }
        }
        if (sample.get()) {
            ComObject<IMFMediaBuffer> buffer;
            check(sample->ConvertToContiguousBuffer(buffer.put()), "整理解碼後的音訊");
            const LockedBuffer bytes(buffer.get());
            if (bytes.size % format.block != 0) throw std::runtime_error("這個音檔有不完整的取樣資料。");
            auto samples = std::size_t(bytes.size / format.block) * audio.channels;
            std::size_t previewLimit = sampleLimit;
            if (limited) {
                const auto frames = static_cast<std::size_t>(std::clamp(maximumSeconds * audio.sampleRate, 1.,
                    static_cast<double>(sampleLimit / audio.channels)));
                previewLimit = frames * audio.channels;
                samples = std::min(samples, previewLimit - audio.samples.size());
            }
            if (samples > sampleLimit - audio.samples.size()) {
                throw std::runtime_error("解碼後的音訊超過 1 GiB。可先分成較短的音檔再匯入。");
            }
            const auto dest = audio.samples.size();
            audio.samples.resize(dest + samples);
            for (std::size_t frame = 0; frame < samples / audio.channels; ++frame) {
                const auto* source = bytes.data + frame * format.block;
                const auto output = dest + frame * audio.channels;
                const auto stride = format.bits / 8;
                if (format.channels <= 2) {
                    for (UINT32 channel = 0; channel < format.channels; ++channel) {
                        audio.samples[output + channel] = decodeSample(source + channel * stride, format);
                    }
                    continue;
                }
                for (UINT32 channel = 0; channel < format.channels; ++channel) {
                    const auto value = decodeSample(source + channel * stride, format);
                    audio.samples[output] += value * downmix[channel].first;
                    audio.samples[output + 1] += value * downmix[channel].second;
                }
            }
            if (limited && audio.samples.size() >= previewLimit) break;
        }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
    }
    if (audio.samples.empty()) throw std::runtime_error("這個檔案沒有可播放的音訊。");
    return audio;
}

inline AudioBuffer decodeAudio(const std::filesystem::path& path) {
    return decodeAudioLimited(path, 0);
}

// Keep the PCM and the WinMM header valid until the device returns the buffer.
// Use this transport from a single thread.
class SoundPlayer {
    HWAVEOUT device_ = nullptr;
    WAVEHDR header_{};
    std::vector<std::int16_t> pcm_;
    std::uint32_t rate_ = 48000;
    std::uint16_t channels_ = 2;
    std::size_t offsetFrame_ = 0;
    mutable std::size_t lastFrame_ = 0;
    bool paused_ = false;

    std::size_t frames() const noexcept { return pcm_.size() / channels_; }

    void closeDevice() noexcept {
        if (!device_) return;
        waveOutReset(device_);
        if (header_.dwFlags & WHDR_PREPARED) waveOutUnprepareHeader(device_, &header_, sizeof(header_));
        waveOutClose(device_);
        device_ = nullptr;
        header_ = {};
    }

    void queue() {
        if (offsetFrame_ >= frames()) return;
        WAVEFORMATEX format{};
        format.wFormatTag = WAVE_FORMAT_PCM;
        format.nChannels = channels_;
        format.nSamplesPerSec = rate_;
        format.wBitsPerSample = 16;
        format.nBlockAlign = channels_ * sizeof(std::int16_t);
        format.nAvgBytesPerSec = rate_ * format.nBlockAlign;
        HWAVEOUT output = nullptr;
        windowsAudio::checkOutput(waveOutOpen(&output, WAVE_MAPPER, &format, 0, 0, CALLBACK_NULL), "開啟音訊輸出裝置");
        device_ = output;
        header_.lpData = reinterpret_cast<LPSTR>(pcm_.data() + offsetFrame_ * channels_);
        header_.dwBufferLength = static_cast<DWORD>((frames() - offsetFrame_) * format.nBlockAlign);
        const auto prepared = waveOutPrepareHeader(device_, &header_, sizeof(header_));
        if (prepared != MMSYSERR_NOERROR) {
            closeDevice();
            windowsAudio::checkOutput(prepared, "準備音訊輸出");
        }
        const auto written = waveOutWrite(device_, &header_, sizeof(header_));
        if (written != MMSYSERR_NOERROR) {
            closeDevice();
            windowsAudio::checkOutput(written, "開始播放");
        }
    }

    std::size_t frameAt(double seconds) const noexcept {
        if (!std::isfinite(seconds) || seconds <= 0) return 0;
        return static_cast<std::size_t>(std::min(seconds * rate_, static_cast<double>(frames())));
    }

public:
    SoundPlayer() = default;
    ~SoundPlayer() { closeDevice(); }
    SoundPlayer(const SoundPlayer&) = delete;
    SoundPlayer& operator=(const SoundPlayer&) = delete;

    void start(const AudioBuffer& audio, double seconds = 0) {
        if (audio.sampleRate < 1 || audio.sampleRate > 768000 || (audio.channels != 1 && audio.channels != 2) ||
            audio.samples.empty() || audio.samples.size() % audio.channels ||
            audio.samples.size() > std::numeric_limits<DWORD>::max() / sizeof(std::int16_t)) {
            throw std::runtime_error("Windows 無法播放這段音訊。");
        }
        std::vector<std::int16_t> pcm(audio.samples.size());
        std::transform(audio.samples.begin(), audio.samples.end(), pcm.begin(), windowsAudio::toPCM);
        closeDevice();
        pcm_ = std::move(pcm);
        rate_ = audio.sampleRate;
        channels_ = audio.channels;
        offsetFrame_ = lastFrame_ = frameAt(seconds);
        paused_ = false;
        queue();
    }

    void stop() noexcept {
        closeDevice();
        offsetFrame_ = lastFrame_ = 0;
        paused_ = false;
    }

    void clear() noexcept {
        stop();
        std::vector<std::int16_t>().swap(pcm_);
    }

    bool playing() const noexcept { return device_ && !paused_ && !(header_.dwFlags & WHDR_DONE); }
    bool paused() const noexcept { return paused_; }
    double duration() const noexcept { return static_cast<double>(frames()) / rate_; }

    double position() const noexcept {
        if (!device_) return static_cast<double>(lastFrame_) / rate_;
        if (header_.dwFlags & WHDR_DONE) return duration();
        MMTIME time{};
        time.wType = TIME_SAMPLES;
        if (waveOutGetPosition(device_, &time, sizeof(time)) == MMSYSERR_NOERROR) {
            std::size_t played = 0;
            switch (time.wType) {
            case TIME_SAMPLES: played = time.u.sample; break;
            case TIME_BYTES: played = time.u.cb / (channels_ * sizeof(std::int16_t)); break;
            case TIME_MS: played = static_cast<std::size_t>(std::uint64_t(time.u.ms) * rate_ / 1000); break;
            default: return static_cast<double>(lastFrame_) / rate_;
            }
            lastFrame_ = std::max(lastFrame_, offsetFrame_ + std::min(played, frames() - offsetFrame_));
        }
        return static_cast<double>(lastFrame_) / rate_;
    }

    void pause() {
        if (!playing()) return;
        windowsAudio::checkOutput(waveOutPause(device_), "暫停播放");
        paused_ = true;
    }

    void resume() {
        if (pcm_.empty() || playing()) return;
        if (device_ && paused_ && !(header_.dwFlags & WHDR_DONE)) {
            windowsAudio::checkOutput(waveOutRestart(device_), "繼續播放");
            paused_ = false;
            return;
        }
        if (offsetFrame_ >= frames() || (device_ && (header_.dwFlags & WHDR_DONE))) offsetFrame_ = lastFrame_ = 0;
        closeDevice();
        queue();
        paused_ = false;
    }

    void seek(double seconds) {
        if (!std::isfinite(seconds) || pcm_.empty()) return;
        const bool continuePlaying = playing();
        closeDevice();
        offsetFrame_ = lastFrame_ = frameAt(seconds);
        if (continuePlaying) queue();
    }
};

} // namespace bb
