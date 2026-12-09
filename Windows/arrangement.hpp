#pragma once

#include "session.hpp"

#include <array>
#include <bitset>
#include <limits>
#include <set>
#include <string_view>

namespace bb {

inline constexpr int arrangementPadCount = 16;
inline constexpr int arrangementStepsPerBar = 16;
inline constexpr int arrangementMaxBars = 8;
inline constexpr int arrangementMaxScenes = 32;
inline constexpr int arrangementMaxSongEntries = 64;
inline constexpr int arrangementMaxHits = 19999;
inline constexpr int arrangementMixRate = 48000;
inline constexpr wchar_t arrangementPadKeys[] = L"1234QWERASDFZXCV";

inline int arrangementPadForKey(wchar_t key) {
    if (key >= L'a' && key <= L'z') key -= L'a' - L'A';
    const std::wstring_view keys(arrangementPadKeys);
    const auto position = keys.find(key);
    return position == keys.npos ? -1 : static_cast<int>(position);
}

struct ArrangementSample {
    std::string source;
    double start = 0;
    double end = 0;

    bool fits(double sourceDuration) const {
        return !source.empty() && std::isfinite(sourceDuration) && std::isfinite(start) && std::isfinite(end) &&
            start >= 0 && end <= sourceDuration && end - start >= .010 - 1e-9;
    }
};

struct ArrangementScene {
    std::string id;
    std::string name;
    int bars = 1;
    std::optional<bool> autoNamed;
    std::array<std::bitset<arrangementMaxBars * arrangementStepsPerBar>, arrangementPadCount> hits{};

    int steps() const { return bars * arrangementStepsPerBar; }
};

struct ArrangementEntry {
    std::string id;
    std::string scene;
    int repeats = 1;
};

struct ArrangementHit {
    int pad;
    ArrangementSample sample;
    double position;
    double speed;

    double fade() const { return std::min(.004, (sample.end - sample.start) / speed / 4); }
};

struct ArrangementPlan {
    std::vector<ArrangementHit> hits;
    double duration = 0;
};

struct ArrangementProject {
    double bpm = 120;
    // The Windows mixer resamples at the selected speed. Its UI labels this as speed adjustment.
    bool syncTempo = false;
    std::array<std::optional<ArrangementSample>, arrangementPadCount> pads{};
    std::vector<ArrangementScene> scenes;
    std::vector<ArrangementEntry> song;

    static int validBars(double bars) {
        for (const auto count : {1, 2, 4, 8}) if (bars == count) return count;
        return 1;
    }

    static ArrangementProject read(const Json& data) {
        ArrangementProject project;
        if (!data.is_object()) return project;
        const double bpm = number(data, "bpm", 120);
        if (bpm >= 40 && bpm <= 240) project.bpm = bpm;
        project.syncTempo = flag(data, "syncTempo");
        auto savedPads = data.find("pads");
        if (savedPads != data.end() && savedPads->is_array()) {
            for (size_t i = 0; i < std::min(savedPads->size(), project.pads.size()); ++i) {
                const auto& item = (*savedPads)[i];
                ArrangementSample sample{value(item, "sourceID"), number(item, "start", -1), number(item, "end", -1)};
                if (sample.fits(std::numeric_limits<double>::max())) project.pads[i] = std::move(sample);
            }
        }
        std::set<std::string> sceneIDs;
        auto savedScenes = data.find("scenes");
        if (savedScenes != data.end() && savedScenes->is_array()) {
            for (size_t i = 0; i < std::min<size_t>(savedScenes->size(), arrangementMaxScenes); ++i) {
                const auto& item = (*savedScenes)[i];
                ArrangementScene scene;
                scene.id = value(item, "id");
                if (scene.id.empty() || !sceneIDs.insert(scene.id).second) continue;
                scene.name = value(item, "name");
                if (scene.name.empty()) scene.name = "場景 " + std::to_string(i + 1);
                scene.bars = validBars(number(item, "bars"));
                const auto automatic = item.find("autoNamed");
                if (automatic != item.end() && automatic->is_boolean()) scene.autoNamed = automatic->get<bool>();
                auto savedHits = item.find("hits");
                if (savedHits != item.end() && savedHits->is_array()) {
                    const auto maxHits = arrangementPadCount * arrangementMaxBars * arrangementStepsPerBar;
                    for (size_t n = 0; n < std::min<size_t>(savedHits->size(), maxHits); ++n) {
                        const auto& hit = (*savedHits)[n];
                        const double pad = number(hit, "pad", -1);
                        const double step = number(hit, "step", -1);
                        if (pad >= 0 && pad < arrangementPadCount && pad == std::floor(pad) &&
                            step >= 0 && step < scene.steps() && step == std::floor(step) &&
                            project.pads[static_cast<size_t>(pad)]) {
                            scene.hits[static_cast<size_t>(pad)].set(static_cast<size_t>(step));
                        }
                    }
                }
                project.scenes.push_back(std::move(scene));
            }
        }
        std::set<std::string> entryIDs;
        auto savedSong = data.find("song");
        if (savedSong != data.end() && savedSong->is_array()) {
            for (size_t i = 0; i < std::min<size_t>(savedSong->size(), arrangementMaxSongEntries); ++i) {
                const auto& item = (*savedSong)[i];
                ArrangementEntry entry{value(item, "id"), value(item, "sceneID"),
                    static_cast<int>(std::clamp(number(item, "repeats", 1), 1., 8.))};
                if (!entry.id.empty() && sceneIDs.count(entry.scene) && entryIDs.insert(entry.id).second)
                    project.song.push_back(std::move(entry));
            }
        }
        return project;
    }

    Json json() const {
        auto data = Json{{"bpm", bpm}, {"syncTempo", syncTempo}, {"pads", Json::array()},
            {"scenes", Json::array()}, {"song", Json::array()}};
        for (const auto& pad : pads)
            data["pads"].push_back(pad ? Json{{"sourceID", pad->source}, {"start", pad->start}, {"end", pad->end}} : Json{});
        for (const auto& scene : scenes) {
            auto item = Json{{"id", scene.id}, {"name", scene.name}, {"bars", scene.bars}, {"hits", Json::array()}};
            if (scene.autoNamed) item["autoNamed"] = *scene.autoNamed;
            for (int step = 0; step < scene.steps(); ++step)
                for (int pad = 0; pad < arrangementPadCount; ++pad)
                    if (pads[pad] && scene.hits[pad].test(step)) item["hits"].push_back({{"step", step}, {"pad", pad}});
            data["scenes"].push_back(std::move(item));
        }
        for (const auto& entry : song)
            data["song"].push_back({{"id", entry.id}, {"sceneID", entry.scene}, {"repeats", entry.repeats}});
        return data;
    }

    const ArrangementScene* scene(const std::string& id) const {
        const auto match = std::find_if(scenes.begin(), scenes.end(), [&](const auto& item) { return item.id == id; });
        return match == scenes.end() ? nullptr : &*match;
    }

    bool playable(const Session& session, const ArrangementSample& sample) const {
        const auto* asset = session.asset(sample.source);
        return asset && session.source(sample.source) && sample.fits(asset->audio.duration());
    }

    double speedFor(const Session& session, const ArrangementSample& sample) const {
        const auto* source = session.source(sample.source);
        const auto sourceBPM = source ? number(*source, "bpm") : 0;
        if (!syncTempo || sourceBPM < 20 || sourceBPM > 400) return 1;
        double speed = bpm / sourceBPM;
        while (speed > 2) speed /= 2;
        while (speed < .5) speed *= 2;
        return speed;
    }

    void clearPad(int pad) {
        pads.at(pad).reset();
        for (auto& scene : scenes) scene.hits[pad].reset();
    }

    // Fill up to eight free pads, using the calibrated beat phase where it falls within the selected source range.
    int slicePads(const Session& session, const ArrangementSample& selection, int beats) {
        const auto* source = session.source(selection.source);
        if (!source || !playable(session, selection)) return 0;
        const auto sourceBPM = number(*source, "bpm");
        const auto firstBeat = number(*source, "firstBeat", -1);
        if (sourceBPM < 20 || sourceBPM > 400 || firstBeat < 0 || firstBeat >= selection.end || beats < 1)
            return 0;
        const double beat = 60 / sourceBPM;
        const double width = beats * beat;
        const double first = firstBeat + std::max(0., std::ceil((selection.start - firstBeat) / beat - 1e-9)) * beat;
        int filled = 0;
        for (auto& pad : pads) {
            if (pad) continue;
            const double begin = first + filled * width;
            const double end = begin + width;
            if (end > selection.end + 1e-9) break;
            pad = ArrangementSample{selection.source, std::max(selection.start, begin), std::min(selection.end, end)};
            if (++filled == 8) break;
        }
        return filled;
    }

    ArrangementPlan plan(const Session& session, const std::optional<std::string>& sceneID) const {
        std::vector<std::pair<const ArrangementScene*, int>> order;
        if (sceneID) {
            order.emplace_back(scene(*sceneID), 1);
        } else {
            for (const auto& entry : song) order.emplace_back(scene(entry.scene), entry.repeats);
        }
        if (order.empty()) throw std::runtime_error("請先把場景加入歌曲順序。");
        const double stepDuration = 15 / bpm;
        int stepOffset = 0;
        ArrangementPlan result;
        for (const auto& [current, repeats] : order) {
            if (!current) throw std::runtime_error("找不到編曲場景。");
            const auto steps = current->steps();
            if ((stepOffset + steps * repeats) * stepDuration > 600)
                throw std::runtime_error("編曲試聽與送到多軌的長度上限為 10 分鐘。");
            std::vector<ArrangementHit> oneScene;
            for (int pad = 0; pad < arrangementPadCount; ++pad) {
                if (!pads[pad]) continue;
                std::vector<int> hits;
                for (int step = 0; step < steps; ++step)
                    if (current->hits[pad].test(step)) hits.push_back(step);
                if (hits.empty()) continue;
                const auto& sample = *pads[pad];
                if (!playable(session, sample)) throw std::runtime_error("有取樣的音檔或範圍已失效。");
                const double speed = speedFor(session, sample);
                hits.push_back(steps);
                for (size_t i = 0; i + 1 < hits.size(); ++i) {
                    auto gated = sample;
                    gated.end = std::min(sample.end, sample.start + (hits[i + 1] - hits[i]) * stepDuration * speed);
                    oneScene.push_back({pad, std::move(gated), hits[i] * stepDuration, speed});
                }
            }
            if (oneScene.size() * repeats > arrangementMaxHits - result.hits.size())
                throw std::runtime_error("編曲片段過多，請先縮短歌曲順序。");
            std::sort(oneScene.begin(), oneScene.end(), [](const auto& a, const auto& b) {
                return a.position == b.position ? a.pad < b.pad : a.position < b.position;
            });
            for (int r = 0; r < repeats; ++r) {
                for (auto hit : oneScene) {
                    hit.position += stepOffset * stepDuration;
                    result.hits.push_back(std::move(hit));
                }
                stepOffset += steps;
            }
        }
        result.duration = stepOffset * stepDuration;
        if (result.hits.empty()) throw std::runtime_error("請先指派取樣，並點亮至少一個節拍。");
        return result;
    }
};

inline std::string arrangementSourceName(const Json& source) {
    auto name = value(source, "label");
    return name.empty() ? fs::u8path(value(source, "path")).stem().u8string() : name;
}

inline AudioBuffer renderArrangement(const Session& session, const ArrangementPlan& plan) {
    MixTrack track;
    for (const auto& hit : plan.hits) {
        const auto* asset = session.asset(hit.sample.source);
        if (!asset) throw std::runtime_error("找不到取樣使用的音檔。");
        MixClip clip;
        clip.audio = &asset->audio;
        clip.start = hit.sample.start;
        clip.end = hit.sample.end;
        clip.position = hit.position;
        clip.rate = hit.speed;
        clip.fadeIn = clip.fadeOut = hit.fade();
        track.clips.push_back(std::move(clip));
    }
    // Keep the tail of the scene silent so repeat playback stays on the next downbeat.
    const AudioBuffer silence{arrangementMixRate, 2, {0, 0}};
    const double frame = 1.0 / arrangementMixRate;
    MixClip end;
    end.audio = &silence;
    end.end = frame;
    end.position = std::max(0., plan.duration - frame);
    track.clips.push_back(end);
    return renderMix({std::move(track)}, 1, arrangementMixRate);
}

inline Json arrangementTracks(const Session& session, const ArrangementPlan& plan, double insertion,
                             const std::function<std::string()>& newID) {
    const double outputDuration = std::max(session.duration(), insertion + plan.duration);
    if (!std::isfinite(insertion) || insertion < 0 ||
        outputDuration * arrangementMixRate > audio_detail::maximumMixFrames)
        throw std::runtime_error("加入後會超過目前的混音長度上限。請先移動播放頭或縮短編曲。");
    std::set<std::string> names;
    for (const auto& lane : session.tracks()) names.insert(value(lane, "name"));
    std::array<Json, arrangementPadCount> lanes{};
    for (const auto& hit : plan.hits) {
        const auto* source = session.source(hit.sample.source);
        if (!source) throw std::runtime_error("找不到取樣使用的音檔。");
        const auto title = arrangementSourceName(*source);
        auto& lane = lanes.at(hit.pad);
        if (lane.is_null()) {
            const auto base = "Pad " + std::to_string(hit.pad + 1) + " · " + title;
            auto name = base;
            for (int number = 2; names.count(name); ++number) name = base + " " + std::to_string(number);
            names.insert(name);
            lane = newTrack(newID(), name);
        }
        lane["clips"].push_back({{"id", newID()}, {"source", hit.sample.source}, {"title", title},
            {"start", hit.sample.start}, {"end", hit.sample.end}, {"position", insertion + hit.position},
            {"rate", hit.speed}, {"preservePitch", false}, {"transition", 0},
            {"fadeIn", hit.fade()}, {"fadeOut", hit.fade()}});
    }

    size_t currentClips = 0;
    for (const auto& lane : session.tracks()) currentClips += lane.at("clips").size();
    if (plan.hits.size() + currentClips > 20000)
        throw std::runtime_error("加入後會超過 20,000 個混音片段的上限。");
    Json result = Json::array();
    for (auto& lane : lanes) if (!lane.is_null()) result.push_back(std::move(lane));
    if (result.size() + session.tracks().size() > 128)
        throw std::runtime_error("加入後會超過 128 條音軌的上限。");
    return result;
}

} // namespace bb
