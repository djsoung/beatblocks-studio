#pragma once

#include "audio.hpp"
#include "json.hpp"
#include "pro_mastering.hpp"

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <functional>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

namespace bb {
namespace fs = std::filesystem;
using Json = nlohmann::json;

#ifdef BEATBLOCKS_WINDOWS_PRO
inline constexpr bool isWindowsPro = true;
#else
inline constexpr bool isWindowsPro = false;
#endif

inline double number(const Json& item, const char* name, double fallback = 0) {
    const auto field = item.find(name);
    if (field == item.end() || !field->is_number()) return fallback;
    const double value = field->get<double>();
    return std::isfinite(value) ? value : fallback;
}
inline bool flag(const Json& item, const char* name, bool fallback = false) {
    const auto field = item.find(name);
    return field != item.end() && field->is_boolean() ? field->get<bool>() : fallback;
}
inline std::string value(const Json& item, const char* name) {
    const auto field = item.find(name);
    return field != item.end() && field->is_string() ? field->get<std::string>() : std::string{};
}
inline bool has(const Json& item, const char* name) {
    auto field = item.find(name);
    return field != item.end() && !field->is_null();
}
inline double rate(const Json& clip) { return std::clamp(number(clip, "rate", 1), .5, 2.); }
inline double length(const Json& clip) {
    return (number(clip, "end") - number(clip, "start")) / rate(clip);
}
inline double finish(const Json& clip) { return number(clip, "position") + length(clip); }
inline Json newTrack(std::string id, std::string name) {
    return {{"id", std::move(id)}, {"name", std::move(name)}, {"automatic", false},
            {"muted", false}, {"volume", 1}, {"clips", Json::array()}};
}

struct Asset {
    fs::path file;
    AudioBuffer audio;
    std::vector<std::pair<float, float>> waveform;
};

inline std::shared_ptr<Asset> makeAsset(fs::path file, AudioBuffer audio) {
    auto result = std::make_shared<Asset>();
    result->file = std::move(file);
    result->audio = std::move(audio);
    const size_t frames = result->audio.frames();
    if (!frames) throw std::runtime_error("This audio file has no samples.");
    const size_t count = std::min<size_t>(16000, frames);
    result->waveform.reserve(count);
    for (size_t bin = 0; bin < count; ++bin) {
        float lo = 0, hi = 0;
        for (size_t frame = bin * frames / count; frame < (bin + 1) * frames / count; ++frame) {
            for (size_t channel = 0; channel < result->audio.channels; ++channel) {
                const float sample = result->audio.samples[frame * result->audio.channels + channel];
                lo = std::min(lo, sample);
                hi = std::max(hi, sample);
            }
        }
        result->waveform.emplace_back(lo, hi);
    }
    return result;
}

inline fs::path resolveMedia(const fs::path& document, const std::string& relativePath) {
    if (relativePath.empty() || relativePath.find('\0') != std::string::npos) return {};
    const auto path = fs::u8path(relativePath);
    if (path.is_absolute()) return path;
    if (path.has_root_path()) return {};
    for (const auto& part : path) if (part == ".." || part == ".") return {};
    auto components = path.begin();
    if (components == path.end() || (*components != "Conformed Files" && *components != "Imported Files")) return {};
    auto root = fs::weakly_canonical(document.parent_path());
    if (root.filename() == "Backup" && fs::is_regular_file(root.parent_path() / ".beatblocks-project"))
        root = root.parent_path();
    auto target = fs::weakly_canonical(root / path);
    auto inside = target.lexically_relative(root);
    if (inside.empty() || *inside.begin() == "..") return {};
    return target;
}

struct Session {
    using Decoder = std::function<AudioBuffer(const fs::path&)>;
    Json data = {{"version", 1}, {"sources", Json::array()}, {"tracks", Json::array()}, {"markers", Json::array()}};
    std::unordered_map<std::string, std::shared_ptr<Asset>> assets;
    fs::path origin;

    Json& tracks() { return data.at("tracks"); }
    const Json& tracks() const { return data.at("tracks"); }
    const Json* source(const std::string& id) const {
        const auto& sources = data.at("sources");
        const auto found = std::find_if(sources.begin(), sources.end(), [&](const Json& song) {
            return value(song, "id") == id;
        });
        return found == sources.end() ? nullptr : &*found;
    }
    const Asset* asset(const std::string& id) const {
        const auto found = assets.find(id);
        return found == assets.end() ? nullptr : found->second.get();
    }
    double duration() const {
        double end = 0;
        for (const auto& lane : tracks())
            for (const auto& clip : lane.at("clips")) end = std::max(end, finish(clip));
        return end;
    }
    void addSource(const std::string& id, std::shared_ptr<Asset> asset,
                   std::optional<double> bpm = {}, double firstBeat = 0) {
        Json source = {{"id", id}, {"path", asset->file.u8string()}, {"duration", asset->audio.duration()},
                       {"firstBeat", firstBeat}, {"segments", Json::array()}, {"waveform", Json::array()}};
        if (bpm) source["bpm"] = *bpm;
        data["sources"].push_back(std::move(source));
        assets.emplace(id, std::move(asset));
    }
    void addClip(size_t lane, const std::string& sourceId, std::string id, double position) {
        const auto* song = source(sourceId);
        if (!song || lane >= tracks().size()) return;
        tracks()[lane]["clips"].push_back({{"id", std::move(id)}, {"source", sourceId},
            {"title", fs::u8path(value(*song, "path")).stem().u8string()},
            {"start", 0}, {"end", number(*song, "duration")}, {"position", position},
            {"fadeIn", 0}, {"fadeOut", 0}, {"transition", 0}});
    }

    ProMastering proMastering() const {
        const auto stored = data.find("windowsMainOut");
        if (stored == data.end() || !stored->is_object()) return {};
        ProMastering settings;
        settings.enabled = flag(*stored, "enabled");
        settings.width = std::clamp(number(*stored, "width", 1), 0., 2.);
        settings.thresholdDB = std::clamp(number(*stored, "thresholdDB"), -60., 0.);
        settings.ratio = std::clamp(number(*stored, "ratio", 1), 1., 20.);
        settings.ceilingDB = std::clamp(number(*stored, "ceilingDB"), -24., 0.);
        settings.lowDB = std::clamp(number(*stored, "lowDB"), -12., 12.);
        settings.highDB = std::clamp(number(*stored, "highDB"), -12., 12.);
        return settings;
    }

    void setProMastering(const ProMastering& settings) {
        // Keep the Windows chain independent from the Mac mastering format.
        auto& output = data["windowsMainOut"];
        if (!output.is_object()) output = Json::object();
        output.update(Json{{"enabled", settings.enabled}, {"width", settings.width},
            {"thresholdDB", settings.thresholdDB}, {"ratio", settings.ratio},
            {"ceilingDB", settings.ceilingDB}, {"lowDB", settings.lowDB}, {"highDB", settings.highDB}});
    }

    static Session open(const fs::path& document, const Decoder& decode) {
        std::ifstream input(document, std::ios::binary);
        if (!input) throw std::runtime_error("Could not read this Session.");
        if (fs::file_size(document) > 64 * 1024 * 1024) throw std::runtime_error("The Session file is too large.");
        Session session;
        session.origin = document;
        session.data = Json::parse(input);
        if (number(session.data, "version") != 1 || !session.data.at("sources").is_array() ||
            !session.tracks().is_array() || session.tracks().empty() || session.tracks().size() > 128)
            throw std::runtime_error("Unsupported BeatBlocks Session.");
        for (const auto& song : session.data["sources"]) {
            auto id = value(song, "id");
            if (id.empty() || session.assets.count(id)) throw std::runtime_error("Invalid source ID in Session.");
            auto path = resolveMedia(document, value(song, "path"));
            if (path.empty() || !fs::is_regular_file(path))
                throw std::runtime_error("找不到原始音檔。請從 Mac 選擇攜帶媒體後，搬移整個專案資料夾。");
            auto audio = decode(path);
            session.assets.emplace(id, makeAsset(path, std::move(audio)));
        }
        for (auto& lane : session.tracks()) {
            if (!lane.at("clips").is_array()) throw std::runtime_error("Invalid track in Session.");
            for (const auto& clip : lane["clips"]) {
                const auto* media = session.asset(value(clip, "source"));
                if (!media || number(clip, "start") < 0 || length(clip) <= 0 ||
                    number(clip, "end") > media->audio.duration() + 0.1 ||
                    number(clip, "position") < 0 || finish(clip) > 3600)
                    throw std::runtime_error("A clip references an invalid audio range.");
            }
        }
        return session;
    }

    // Preserve unsupported settings for round-trip. Callers can disclose the difference before audio output.
    bool hasUnsupportedMix() const {
        if (has(data, "mastering") || has(data, "masterEffect")) return true;
        if constexpr (!isWindowsPro) {
            if (proMastering().enabled) return true;
        }
        for (const auto& source : data["sources"])
            if (has(source, "wholeSongStemParts")) return true;
        for (const auto& lane : tracks()) {
            if (has(lane, "effect") || has(lane, "djMixer")) return true;
            for (const auto& clip : lane.at("clips")) {
                if (has(clip, "stemSelection") || (has(clip, "outPreset") && flag(clip, "outEffectEnabled", true)) ||
                    has(clip, "continuousFX") || has(clip, "crossfadeFrom") ||
                    (rate(clip) != 1 && flag(clip, "preservePitch", true))) return true;
            }
        }
        return false;
    }

    AudioBuffer mix() const {
        std::vector<MixTrack> parts;
        for (const auto& lane : tracks()) {
            MixTrack part;
            part.volume = number(lane, "volume", 1);
            part.muted = flag(lane, "muted");
            part.solo = flag(lane, "solo");
            for (const auto& clip : lane.at("clips")) {
                const auto* media = asset(value(clip, "source"));
                if (!media) throw std::runtime_error("Missing audio for a clip.");
                MixClip sample;
                sample.audio = &media->audio;
                sample.start = number(clip, "start"); sample.end = number(clip, "end");
                sample.rate = rate(clip); sample.position = number(clip, "position");
                sample.gainDB = number(clip, "gainDB"); sample.pan = number(clip, "pan");
                sample.fadeIn = number(clip, "fadeIn"); sample.fadeOut = number(clip, "fadeOut");
                sample.fadeInBend = number(clip, "fadeInBend"); sample.fadeOutBend = number(clip, "fadeOutBend");
                sample.muted = flag(clip, "muted");
                if (has(clip, "gainPoints") && clip["gainPoints"].is_array())
                    for (const auto& point : clip["gainPoints"])
                        sample.gainPoints.push_back({number(point, "time"), number(point, "decibels")});
                if (has(clip, "panPoints") && clip["panPoints"].is_array())
                    for (const auto& point : clip["panPoints"])
                        sample.panPoints.push_back({number(point, "time"), number(point, "pan")});
                part.clips.push_back(sample);
            }
            parts.push_back(std::move(part));
        }
        auto mix = renderMix(parts, number(data, "masterVolume", 1));
        if constexpr (isWindowsPro) applyProMastering(mix, proMastering());
        return mix;
    }
};

// Both trim and razor keep the exact same time for the guide and the edit.
struct SnapPoint { double time; bool snapped; };
inline SnapPoint snap(const Session& session, double time, double tolerance, double lower, double upper,
                      const std::string& excludedId, double bpm, double origin, bool grid) {
    SnapPoint point{time, false};
    auto consider = [&](double candidate) {
        if (candidate < lower || candidate > upper || std::abs(candidate - time) > tolerance) return;
        if (!point.snapped || std::abs(candidate - time) < std::abs(point.time - time)) point = {candidate, true};
    };
    for (const auto& lane : session.tracks()) {
        for (const auto& clip : lane.at("clips")) {
            if (value(clip, "id") == excludedId) continue;
            consider(number(clip, "position"));
            consider(finish(clip));
        }
    }
    if (!point.snapped && grid && bpm >= 20 && bpm <= 400) {
        const double beat = 60 / bpm;
        consider(origin + std::round((time - origin) / beat) * beat);
    }
    return point;
}
}
