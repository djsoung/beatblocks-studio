#include "arrangement.hpp"

#include <iostream>

namespace {
using namespace bb;

void require(bool condition, const char* message) {
    if (!condition) throw std::runtime_error(message);
}

void testArrangement() {
    for (int pad = 0; pad < arrangementPadCount; ++pad)
        require(arrangementPadForKey(arrangementPadKeys[pad]) == pad, "Incorrect shortcut mapping.");
    require(arrangementPadForKey(L'q') == 4 && arrangementPadForKey(L'K') == -1,
            "Shortcuts should accept lowercase letters and ignore unrelated keys.");

    Session session;
    session.tracks().push_back(newTrack("track", "Existing track"));
    auto audio = AudioBuffer{48000, 2, std::vector<float>(8 * 48000, .05f)};
    session.addSource("source", makeAsset(fs::u8path("節拍測試.wav"), std::move(audio)), 100, .1);
    ArrangementProject project;
    project.bpm = 120;
    project.syncTempo = true;
    require(project.slicePads(session, {"source", .2, 2.6}, 1) == 3, "Grid slicing returned the wrong pad count.");
    require(std::abs(project.pads[0]->start - .7) < 1e-9, "Slicing ignored the source downbeat.");
    require(std::abs(project.pads[2]->end - 2.5) < 1e-9, "Slicing used incorrect source BPM.");
    require(!project.pads[3], "Partial beat was added as a full slice.");

    ArrangementScene scene{"scene", "Scene one", 1, true, {}};
    scene.hits[0].set(0);
    scene.hits[0].set(2);
    scene.hits[2].set(12);
    project.scenes.push_back(scene);
    project.song.push_back({"entry", scene.id, 2});

    auto stored = project.json();
    stored["scenes"][0]["autoNamed"] = "malformed";
    auto reopened = ArrangementProject::read(stored);
    require(!reopened.scenes[0].autoNamed && reopened.scenes[0].hits[0].test(2),
            "Invalid name hint discarded valid scene data.");
    const auto plan = reopened.plan(session, std::nullopt);
    require(plan.hits.size() == 6 && plan.duration == 4, "Incorrect repeating arrangement duration.");
    require(std::abs(plan.hits[0].sample.end - 1.0) < 1e-9 && plan.hits[0].speed == 1.2,
            "A pad was not gated by its next trigger at the synced speed.");
    require(plan.hits[3].position == 2, "The next loop was not placed on the downbeat.");

    const auto mix = renderArrangement(session, plan);
    require(mix.duration() == 4, "Preview omitted trailing silence.");
    require(std::abs(mix.samples[2 * 1000] - .05f) < 1e-6 && mix.samples.back() == 0,
            "Preview is silent or loses the trailing rest.");

    int next = 0;
    auto makeID = [&] { return "item" + std::to_string(++next); };
    const auto tracks = arrangementTracks(session, plan, 1, makeID);
    require(tracks.size() == 2 && tracks[0]["clips"].size() == 4 && tracks[1]["clips"].size() == 2,
            "Sending to multitrack did not group hits by pad.");
    require(number(tracks[0]["clips"][0], "position") == 1 &&
            number(tracks[0]["clips"][2], "position") == 3 &&
            !flag(tracks[0]["clips"][2], "preservePitch", true),
            "Inserted clips do not match preview positions and speed.");
    for (const auto& track : tracks) session.tracks().push_back(track);
    const auto inserted = session.mix();
    require(inserted.samples[2 * 49000] == mix.samples[2 * 1000],
            "Arrangement sounds different after placing it on the timeline.");

    reopened.clearPad(0);
    require(!reopened.pads[0] && reopened.scenes[0].hits[0].none(),
            "Removing a sample left its triggers behind.");
    auto empty = ArrangementProject{};
    const auto emptyRoundTrip = ArrangementProject::read(empty.json());
    require(emptyRoundTrip.json() == empty.json(), "Empty arrangement did not round-trip.");

    bool overflow = false;
    try {
        arrangementTracks(session, plan, 664, makeID);
    } catch (const std::runtime_error&) {
        overflow = true;
    }
    require(overflow, "An arrangement beyond the mix frame limit was accepted.");
}

} // namespace

int main() {
    try {
        testArrangement();
        std::cout << "Windows arrangement model and mixer PASS\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
