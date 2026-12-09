#pragma once

#include "audio.hpp"
#include "clip_effects.hpp"
#include "stem_engine.hpp"
#if defined(_WIN32) && defined(BEATBLOCKS_WINDOWS_PRO)
#include "vst3.hpp"
#endif
#include "json.hpp"
#include "pro_mastering.hpp"

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <deque>
#include <fstream>
#include <functional>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <unordered_set>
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

inline constexpr std::array<const char*, 4> projectStemNames{"drums", "bass", "melody", "vocals"};

inline unsigned stemMask(const Json& parts) {
    if (!parts.is_array()) return allStemParts;
    unsigned mask = 0;
    for (size_t part = 0; part < projectStemNames.size(); ++part)
        if (std::find(parts.begin(), parts.end(), projectStemNames[part]) != parts.end() ||
            (part == 2 && std::find(parts.begin(), parts.end(), "other") != parts.end()))
            mask |= 1u << part;
    return mask;
}

inline Json stemNames(unsigned mask) {
    auto result = Json::array();
    for (size_t part = 0; part < projectStemNames.size(); ++part)
        if ((mask & (1u << part)) != 0) result.push_back(projectStemNames[part]);
    return result;
}

inline unsigned continuousEffectRoute(const Json& effect) {
    return has(effect, "route") ? stemMask(effect.at("route")) : allStemParts;
}

inline bool hasEndingEffect(const Json& clip) {
    return has(clip, "outPreset") && flag(clip, "outEffectEnabled", true);
}

struct Session {
    using Decoder = std::function<AudioBuffer(const fs::path&)>;
    Json data = {{"version", 1}, {"sources", Json::array()}, {"tracks", Json::array()}, {"markers", Json::array()}};
    std::unordered_map<std::string, std::shared_ptr<Asset>> assets;
    fs::path origin;
    std::unordered_map<std::string, std::shared_ptr<const StemBank>> stems;
    std::unordered_set<std::string> pendingStemFiles;

    Json& tracks() { return data.at("tracks"); }
    const Json& tracks() const { return data.at("tracks"); }
    const Json* source(const std::string& id) const {
        const auto& sources = data.at("sources");
        const auto found = std::find_if(sources.begin(), sources.end(), [&](const Json& song) {
            return value(song, "id") == id;
        });
        return found == sources.end() ? nullptr : &*found;
    }
    Json* mutableSource(const std::string& id) {
        for (auto& song : data.at("sources"))
            if (value(song, "id") == id) return &song;
        return nullptr;
    }
    const StemBank* stemBank(const std::string& id) const {
        const auto item = stems.find(id);
        return item == stems.end() ? nullptr : item->second.get();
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
            if (isWindowsPro && has(song, "stemPaths") && song["stemPaths"].is_object()) {
                StemBank bank;
                bool complete = true;
                for (size_t part = 0; part < bank.size(); ++part) {
                    const auto stem = resolveMedia(document, value(song["stemPaths"], projectStemNames[part]));
                    if (stem.empty() || !fs::is_regular_file(stem)) { complete = false; break; }
                    try { bank[part] = decode(stem); }
                    catch (const std::exception&) { complete = false; break; }
                    if (part && (bank[part].channels != bank[0].channels ||
                        bank[part].sampleRate != bank[0].sampleRate || bank[part].samples.size() != bank[0].samples.size())) {
                        complete = false;
                        break;
                    }
                }
                if (complete) session.stems.emplace(id, std::make_shared<StemBank>(std::move(bank)));
            }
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
            for (const auto& song : data.at("sources")) {
                if ((has(song, "wholeSongStemParts") && stemMask(song["wholeSongStemParts"]) != allStemParts) ||
                    (has(song, "windowsSourceVST") && !flag(song["windowsSourceVST"], "bypassed")) ||
                    (has(song, "windowsSourceFX") && hasEndingEffect(song.at("windowsSourceFX")))) return true;
            }
        }
        for (const auto& lane : tracks()) {
            if (has(lane, "djMixer")) return true;
#if defined(_WIN32) && defined(BEATBLOCKS_WINDOWS_PRO)
            if (has(lane, "effect") && !vst3::effectFromJson(lane["effect"]) && !flag(lane["effect"], "bypassed"))
                return true;
#else
            if (!isWindowsPro && has(lane, "effect") && !flag(lane["effect"], "bypassed")) return true;
#endif
            for (const auto& clip : lane.at("clips")) {
                if constexpr (!isWindowsPro) {
                    if ((has(clip, "stemSelection") && stemMask(clip["stemSelection"]) != allStemParts) ||
                        hasEndingEffect(clip)) return true;
                }
                if (has(clip, "crossfadeFrom") || (rate(clip) != 1 && flag(clip, "preservePitch", true))) return true;
            }
        }
        return false;
    }

    std::optional<AudioBuffer> processedSource(const std::string& id) const {
        const auto* song = source(id);
        if (!song || !has(*song, "wholeSongStemParts")) return {};
        const unsigned mask = stemMask(song->at("wholeSongStemParts"));
        if (mask == allStemParts) return {};
        if (!mask) {
            const auto* recording = asset(id);
            if (!recording) return {};
            const auto& audio = recording->audio;
            return AudioBuffer{audio.sampleRate, audio.channels, std::vector<float>(audio.samples.size())};
        }
        const auto* bank = stemBank(id);
        if (!bank) throw std::runtime_error("找不到這首歌曲的 Stem。請重新分離，或還原原音。");
        return mixStemParts(*bank, mask);
    }

    void addProcessedClip(MixTrack& track, MixClip voice, const Json& clip, const std::string& id,
                          std::deque<AudioBuffer>& buffers) const {
        const Json empty = Json::object();
        const auto& fx = has(clip, "continuousFX") ? clip.at("continuousFX") : empty;
        if constexpr (!isWindowsPro) {
            if (!flag(fx, "enabled")) {
                track.clips.push_back(std::move(voice));
                return;
            }
        }
        const auto* song = source(id);
        unsigned mask = allStemParts;
        if constexpr (isWindowsPro) {
            if (has(clip, "stemSelection")) mask = stemMask(clip.at("stemSelection"));
            else if (song && has(*song, "wholeSongStemParts")) mask = stemMask(song->at("wholeSongStemParts"));
        }
        const auto preset = value(fx, "preset");
        const auto strength = static_cast<float>(std::clamp(number(fx, "strength", .55), 0., 1.));
        const auto wet = static_cast<float>(std::clamp(number(fx, "wet", .35), 0., 1.));
        const auto continuousRoute = isWindowsPro ? continuousEffectRoute(fx) : allStemParts;
        const bool continuous = flag(fx, "enabled") && strength > 0 && wet > 0 &&
            (continuousRoute & mask) != 0;
        const auto ending = isWindowsPro && flag(clip, "outEffectEnabled", true) ? value(clip, "outPreset") : "";
        const auto outWet = static_cast<float>(std::clamp(number(clip, "outEffectStrength", 1), 0., 1.));
        const auto outRoute = has(clip, "outEffectRoute") ? stemMask(clip.at("outEffectRoute")) : allStemParts;
        const bool out = !ending.empty() && outWet > 0 && (outRoute & mask) != 0;
        if (voice.muted || (!continuous && !out && mask == allStemParts)) {
            track.clips.push_back(std::move(voice));
            return;
        }
        const auto bpm = song ? number(*song, "bpm") * voice.rate : 120;
        const auto beat = clipfx::beatInterval(bpm, value(fx, "division"));
        auto outDivision = value(clip, "outBeatDivision");
        if (outDivision.empty()) outDivision = "one";
        const auto outBeat = clipfx::beatInterval(bpm, outDivision);
        AudioBuffer mixed{48000, 2, {}}, tail{48000, 2, {}};
        const auto apply = [&](const AudioBuffer& part, bool useContinuous, bool useOut) {
            auto audio = clipfx::take(part, voice.start, voice.end, voice.rate);
            if (useContinuous) clipfx::continuous(audio, preset, beat, strength, wet);
            if (useOut) clipfx::add(tail, clipfx::ending(audio, ending, outBeat, outWet));
            clipfx::add(mixed, audio);
        };
        const bool routed = (continuous && continuousRoute != allStemParts) || (out && outRoute != allStemParts);
        if (mask == 0) {
            mixed.samples.resize(2 * std::max<size_t>(1, audio_detail::frameCount(
                (voice.end - voice.start) / voice.rate, mixed.sampleRate)));
        } else if (mask != allStemParts || routed) {
            const auto* bank = stemBank(id);
            if (!bank) throw std::runtime_error("片段所選的 Stem 或效果路由缺少分離音軌。");
            for (size_t part = 0; part < bank->size(); ++part) {
                const auto bit = 1u << part;
                if (mask & bit) apply((*bank)[part], continuous && (continuousRoute & bit), out && (outRoute & bit));
            }
        } else apply(*voice.audio, continuous, out);

        const double duration = (voice.end - voice.start) / voice.rate;
        buffers.push_back(std::move(mixed));
        voice.audio = &buffers.back();
        voice.start = 0;
        voice.end = duration;
        voice.rate = 1;
        if (!tail.samples.empty()) {
            buffers.push_back(std::move(tail));
            MixClip ring;
            ring.audio = &buffers.back();
            ring.position = voice.position + duration;
            ring.end = ring.audio->duration();
            ring.gainDB = voice.gainDB;
            ring.pan = voice.pan;
            track.clips.push_back(std::move(ring));
        }
        track.clips.push_back(std::move(voice));
    }

    bool hasSourceClipEffects(const Json& song) const {
        if (!has(song, "windowsSourceFX")) return false;
        if constexpr (isWindowsPro) return true;
        const auto& editor = song.at("windowsSourceFX");
        if (!has(editor, "continuousFX")) return false;
        const auto& effect = editor.at("continuousFX");
        return flag(effect, "enabled") && number(effect, "strength", .55) > 0 && number(effect, "wet", .35) > 0;
    }

    AudioBuffer renderSource(const std::string& id) const {
        const auto* recording = asset(id);
        const auto* song = source(id);
        if (!recording || !song) throw std::runtime_error("找不到單曲音檔。");
        std::optional<AudioBuffer> processed;
        if (hasSourceClipEffects(*song)) {
            MixTrack track;
            MixClip whole;
            whole.audio = &recording->audio;
            whole.end = recording->audio.duration();
            std::deque<AudioBuffer> buffers;
            addProcessedClip(track, whole, song->at("windowsSourceFX"), id, buffers);
            processed = renderMix({std::move(track)});
        }
        if constexpr (isWindowsPro) if (!processed) processed = processedSource(id);
#if defined(_WIN32) && defined(BEATBLOCKS_WINDOWS_PRO)
        if (has(*song, "windowsSourceVST")) {
            const auto effect = vst3::effectFromJson(song->at("windowsSourceVST"));
            if (effect && !effect->bypassed) return vst3::process(processed ? *processed : recording->audio, *effect);
        }
#endif
        if (processed) return std::move(*processed);
        return recording->audio;
    }

    AudioBuffer mix() const {
        std::vector<MixTrack> parts;
        std::deque<AudioBuffer> buffers;
        const bool soloing = std::any_of(tracks().begin(), tracks().end(), [](const Json& lane) {
            return flag(lane, "solo");
        });
        for (const auto& lane : tracks()) {
            MixTrack part;
            part.volume = number(lane, "volume", 1);
            part.muted = flag(lane, "muted");
            part.solo = flag(lane, "solo");
            const bool audible = !part.muted && (!soloing || part.solo) && part.volume > 0;
            for (const auto& clip : lane.at("clips")) {
                const auto id = value(clip, "source");
                const auto* media = asset(id);
                if (!media) throw std::runtime_error("Missing audio for a clip.");
                MixClip sample;
                sample.audio = &media->audio;
                sample.start = number(clip, "start"); sample.end = number(clip, "end");
                sample.rate = rate(clip); sample.position = number(clip, "position");
                sample.gainDB = number(clip, "gainDB"); sample.pan = number(clip, "pan");
                sample.fadeIn = number(clip, "fadeIn"); sample.fadeOut = number(clip, "fadeOut");
                sample.fadeInBend = number(clip, "fadeInBend"); sample.fadeOutBend = number(clip, "fadeOutBend");
                sample.muted = flag(clip, "muted") || !audible;
                if (has(clip, "gainPoints") && clip["gainPoints"].is_array())
                    for (const auto& point : clip["gainPoints"])
                        sample.gainPoints.push_back({number(point, "time"), number(point, "decibels")});
                if (has(clip, "panPoints") && clip["panPoints"].is_array())
                    for (const auto& point : clip["panPoints"])
                        sample.panPoints.push_back({number(point, "time"), number(point, "pan")});
                addProcessedClip(part, std::move(sample), clip, id, buffers);
            }
#if defined(_WIN32) && defined(BEATBLOCKS_WINDOWS_PRO)
            if (audible && has(lane, "effect")) {
                const auto effect = vst3::effectFromJson(lane["effect"]);
                if (effect && !effect->bypassed && !part.clips.empty()) {
                    MixTrack beforeFader{std::move(part.clips), 1, false, false};
                    auto signal = renderMix({std::move(beforeFader)}, 1, 48000);
                    buffers.push_back(vst3::process(signal, *effect));
                    MixClip processed;
                    processed.audio = &buffers.back();
                    processed.end = processed.audio->duration();
                    if (processed.end > 0) part.clips.push_back(processed);
                }
            }
#endif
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
