#pragma once

#include "arrangement.hpp"
#include "windows_audio.hpp"

#include <climits>
#include <cwchar>
#include <future>
#include <thread>

namespace bb {

struct ArrangementResult {
    Json project;
    Json addedTracks = Json::array();
    double insertion = 0;
    std::optional<double> endMarker;
};

namespace arrangement_ui {

inline std::wstring wide(const std::string& text) {
    if (text.empty() || text.size() > INT_MAX) return {};
    auto length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                                      static_cast<int>(text.size()), nullptr, 0);
    if (length <= 0) return {};
    std::wstring result(length, L'\0');
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()), result.data(), length);
    return result;
}

inline std::string utf8(const std::wstring& text) {
    if (text.empty()) return {};
    auto length = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
                                      static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
    if (length <= 0) return {};
    std::string result(length, '\0');
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()), result.data(),
                        length, nullptr, nullptr);
    return result;
}

inline constexpr COLORREF base = RGB(22, 26, 31);
inline constexpr COLORREF surface = RGB(32, 40, 49);
inline constexpr COLORREF field = RGB(42, 52, 63);
inline constexpr COLORREF ink = RGB(232, 240, 245);
inline constexpr COLORREF secondary = RGB(171, 186, 197);
inline constexpr COLORREF accent = RGB(183, 237, 127);

inline void fill(HDC dc, const RECT& bounds, COLORREF color) {
    SetDCBrushColor(dc, color);
    FillRect(dc, &bounds, static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
}

struct Window {
    enum Control {
        Source = 300, Start, Finish, Assign, ClearPad, Slice, Scene, Name, Rename, Bars, AddScene, RemoveScene,
        PreviousBar, NextBar, Song, AddEntry, RemoveEntry, Up, Down, Repeats, Mode, Play, Stop, Loop, TempoSync,
        Tempo, Save, Cancel, SendToTimeline, PadFirst = 400, StepFirst = 500
    };

    HWND hwnd{}, sourceBox{}, startBox{}, finishBox{}, sceneBox{}, nameBox{}, barsBox{}, songBox{}, repeatBox{};
    HWND modeBox{}, loopBox{}, syncBox{}, tempoBox{}, padCaption{}, barCaption{}, statusBox{};
    std::array<HWND, arrangementPadCount> padButtons{};
    std::array<HWND, arrangementStepsPerBar> stepButtons{};
    HFONT font{};
    HBRUSH backgroundBrush{}, inputBrush{};

    const Session& session;
    const std::function<std::string()>& newID;
    const double insertion;
    const Json original;
    ArrangementProject draft;
    Json baseline;
    std::vector<std::string> sourceIDs;
    int selectedPad = 0;
    int selectedScene = 0;
    int selectedEntry = 0;
    int bar = 0;
    bool done = false;
    bool loopOption = false, syncOption = false;
    std::wstring initialTempoText;
    std::optional<ArrangementResult> result;

    SoundPlayer player;
    std::future<AudioBuffer> render;
    std::string soundKey, pendingKey;
    bool repeatSound = false, playPending = false;

    Window(const Session& session, const std::function<std::string()>& newID, double insertion)
        : session(session), newID(newID), insertion(insertion),
          original(session.data.value("arrangement", Json{})), draft(ArrangementProject::read(original)),
          baseline(draft.json()) {}

    ~Window() {
        if (hwnd) DestroyWindow(hwnd);
        if (font) DeleteObject(font);
        if (backgroundBrush) DeleteObject(backgroundBrush);
        if (inputBrush) DeleteObject(inputBrush);
    }

    HWND control(const wchar_t* type, const wchar_t* text, DWORD flags, int id,
                 int x, int y, int width, int height) const {
        auto widget = CreateWindowExW(0, type, text, WS_CHILD | WS_VISIBLE | flags, x, y, width, height,
                                    hwnd, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),
                                    GetModuleHandleW(nullptr), nullptr);
        if (!widget) throw std::runtime_error("無法開啟編曲控制項。");
        SendMessageW(widget, WM_SETFONT, reinterpret_cast<WPARAM>(font), FALSE);
        return widget;
    }

    HWND label(const wchar_t* text, int x, int y, int width, int height = 24) const {
        return control(L"STATIC", text, SS_LEFT | SS_NOPREFIX, 0, x, y, width, height);
    }

    HWND button(const wchar_t* text, int id, int x, int y, int width, int height = 29) const {
        return control(L"BUTTON", text, WS_TABSTOP | BS_OWNERDRAW, id, x, y, width, height);
    }

    HWND check(const wchar_t* text, int id, int x, int y, int width) const {
        return button(text, id, x, y, width, 25);
    }

    HWND combo(int id, int x, int y, int width) const {
        return control(L"COMBOBOX", L"", WS_TABSTOP | CBS_DROPDOWNLIST | WS_VSCROLL, id, x, y, width, 170);
    }

    HWND edit(int id, int x, int y, int width, int limit = 24) const {
        auto widget = control(L"EDIT", L"", WS_TABSTOP | WS_BORDER | ES_AUTOHSCROLL, id, x, y, width, 24);
        SendMessageW(widget, EM_SETLIMITTEXT, limit, 0);
        return widget;
    }

    static void addChoice(HWND widget, const std::wstring& text) {
        SendMessageW(widget, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(text.c_str()));
    }

    static int choice(HWND widget) { return static_cast<int>(SendMessageW(widget, CB_GETCURSEL, 0, 0)); }
    static void choose(HWND widget, int selection) { SendMessageW(widget, CB_SETCURSEL, selection, 0); }

    static std::wstring readText(HWND widget) {
        wchar_t value[96]{};
        GetWindowTextW(widget, value, 96);
        return value;
    }

    static void setNumber(HWND widget, double value, int precision) {
        wchar_t text[48]{};
        std::swprintf(text, 48, L"%.*f", precision, value);
        SetWindowTextW(widget, text);
    }

    static double readNumber(HWND widget, double minimum, double maximum, const char* error) {
        auto text = readText(widget);
        wchar_t* end = nullptr;
        const double value = std::wcstod(text.c_str(), &end);
        if (end == text.c_str() || *end || !std::isfinite(value) || value < minimum || value > maximum)
            throw std::runtime_error(error);
        return value;
    }

    void status(const std::wstring& text) const { SetWindowTextW(statusBox, text.c_str()); }

    ArrangementScene* currentScene() {
        return selectedScene >= 0 && selectedScene < static_cast<int>(draft.scenes.size()) ?
            &draft.scenes[selectedScene] : nullptr;
    }

    void setup(const Json* selected, const std::string& sourceId) {
        font = CreateFontW(-15, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                           0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
        backgroundBrush = CreateSolidBrush(base);
        inputBrush = CreateSolidBrush(surface);
        label(L"取樣來源", 20, 14, 66);
        sourceBox = combo(Source, 95, 11, 301);
        label(L"起點（秒）", 20, 50, 86);
        startBox = edit(Start, 108, 46, 92);
        label(L"結束（秒）", 207, 50, 86);
        finishBox = edit(Finish, 294, 46, 102);
        button(L"指派所選 Pad", Assign, 20, 81, 119);
        button(L"每拍切到空 Pad", Slice, 147, 81, 135);
        button(L"清除 Pad", ClearPad, 290, 81, 106);

        padCaption = label(L"", 20, 126, 376);
        for (int i = 0; i < arrangementPadCount; ++i)
            padButtons[i] = button(L"", PadFirst + i, 20 + 96 * (i % 4), 153 + 57 * (i / 4), 88, 49);

        label(L"場景", 420, 14, 43);
        sceneBox = combo(Scene, 467, 11, 220);
        button(L"新增", AddScene, 698, 10, 61);
        button(L"刪除", RemoveScene, 766, 10, 61);
        label(L"名稱", 420, 50, 43);
        nameBox = edit(Name, 467, 46, 147, 64);
        button(L"改名", Rename, 622, 43, 57);
        label(L"小節", 694, 50, 36);
        barsBox = combo(Bars, 738, 46, 89);
        for (auto bars : {1, 2, 4, 8}) addChoice(barsBox, std::to_wstring(bars));

        button(L"‹", PreviousBar, 420, 78, 28);
        barCaption = label(L"", 459, 84, 325);
        button(L"›", NextBar, 799, 78, 28);
        for (int i = 0; i < arrangementStepsPerBar; ++i) {
            const auto title = std::to_wstring(i + 1);
            const int x = 420 + i * 24 + i / 4 * 7;
            stepButtons[i] = button(title.c_str(), StepFirst + i, x, 116, 22, 37);
        }

        label(L"歌曲順序", 420, 167, 97);
        button(L"加入目前場景", AddEntry, 680, 161, 147);
        songBox = control(L"LISTBOX", L"", WS_TABSTOP | LBS_NOTIFY | LBS_NOINTEGRALHEIGHT | WS_VSCROLL | WS_BORDER,
                          Song, 420, 195, 407, 122);
        button(L"上移", Up, 420, 325, 66);
        button(L"下移", Down, 493, 325, 66);
        button(L"移除", RemoveEntry, 566, 325, 66);
        label(L"重複次數", 652, 331, 76);
        repeatBox = combo(Repeats, 738, 325, 89);
        for (int i = 1; i <= 8; ++i) addChoice(repeatBox, std::to_wstring(i));

        label(L"BPM", 20, 398, 48);
        tempoBox = edit(Tempo, 70, 394, 75);
        setNumber(tempoBox, draft.bpm, 2);
        initialTempoText = readText(tempoBox);
        syncBox = check(L"依 BPM 變速（音高隨速度變化）", TempoSync, 160, 394, 250);
        syncOption = draft.syncTempo;

        label(L"播放範圍", 420, 398, 67);
        modeBox = combo(Mode, 497, 394, 126);
        addChoice(modeBox, L"目前場景");
        addChoice(modeBox, L"歌曲順序");
        choose(modeBox, 0);
        loopBox = check(L"循環", Loop, 632, 394, 67);
        button(L"播放", Play, 701, 391, 60);
        button(L"停止", Stop, 767, 391, 60);

        statusBox = label(L"", 20, 445, 807);
        button(L"取消", Cancel, 20, 481, 84, 34);
        button(L"完成", Save, 571, 481, 87, 34);
        button(L"送到多軌", SendToTimeline, 670, 481, 157, 34);

        int defaultSource = -1;
        const auto suggested = selected ? value(*selected, "source") : sourceId;
        for (const auto& source : session.data.at("sources")) {
            auto id = value(source, "id");
            if (!session.asset(id)) continue;
            if (id == suggested) defaultSource = static_cast<int>(sourceIDs.size());
            sourceIDs.push_back(std::move(id));
            addChoice(sourceBox, wide(arrangementSourceName(source)));
        }
        choose(sourceBox, defaultSource >= 0 ? defaultSource : 0);
        loadSourceRange();
        if (selected && defaultSource >= 0) {
            setNumber(startBox, number(*selected, "start"), 6);
            setNumber(finishBox, number(*selected, "end"), 6);
        }
        refreshScenes();
        refreshSong();
        refreshPads();
        status(sourceIDs.empty() ? L"先回剪輯畫面匯入一首歌，再指派取樣。" :
            L"用 1–4、QWER、ASDF、ZXCV 試聽取樣。選取 Pad 後，點亮要播放的節拍。");
        SetTimer(hwnd, 1, 25, nullptr);
    }

    void loadSourceRange() {
        const int index = choice(sourceBox);
        if (index < 0 || index >= static_cast<int>(sourceIDs.size())) return;
        if (const auto* asset = session.asset(sourceIDs[index])) {
            setNumber(startBox, 0, 6);
            setNumber(finishBox, asset->audio.duration(), 6);
        }
    }

    ArrangementSample selectedRange() const {
        const int index = choice(sourceBox);
        if (index < 0 || index >= static_cast<int>(sourceIDs.size()))
            throw std::runtime_error("請先匯入並選擇要取樣的音檔。");
        const auto* asset = session.asset(sourceIDs[index]);
        if (!asset) throw std::runtime_error("取樣音檔已不存在。");
        const double limit = asset->audio.duration();
        const double start = readNumber(startBox, 0, limit, "請輸入音檔內的有效取樣起點。");
        const double end = readNumber(finishBox, 0, limit + .00000051, "請輸入音檔內的有效取樣結束點。");
        ArrangementSample range{sourceIDs[index], start, std::min(end, limit)};
        if (!range.fits(limit)) throw std::runtime_error("取樣至少要有 10 毫秒。");
        return range;
    }

    void refreshPads() {
        const auto& pad = draft.pads[selectedPad];
        std::wstring caption = L"取樣 Pad  " + std::to_wstring(selectedPad + 1) + L"  ·  ";
        caption += (pad && session.source(pad->source)) ? wide(arrangementSourceName(*session.source(pad->source))) :
            L"未指派";
        SetWindowTextW(padCaption, caption.c_str());
        for (int i = 0; i < arrangementPadCount; ++i) {
            auto title = std::to_wstring(i + 1);
            if (i < 9) title.insert(title.begin(), L'0');
            title += draft.pads[i] ? L"    [" : L" ＋ [";
            title.push_back(arrangementPadKeys[i]);
            title.push_back(L']');
            SetWindowTextW(padButtons[i], title.c_str());
            InvalidateRect(padButtons[i], nullptr, FALSE);
        }
        refreshSteps();
    }

    void refreshScenes() {
        SendMessageW(sceneBox, CB_RESETCONTENT, 0, 0);
        for (const auto& scene : draft.scenes) addChoice(sceneBox, wide(scene.name));
        selectedScene = std::clamp(selectedScene, 0, std::max(0, static_cast<int>(draft.scenes.size()) - 1));
        choose(sceneBox, currentScene() ? selectedScene : -1);
        refreshSceneDetails();
    }

    void refreshSceneDetails() {
        auto* scene = currentScene();
        if (!scene) {
            SetWindowTextW(nameBox, L"");
            choose(barsBox, -1);
        } else {
            SetWindowTextW(nameBox, wide(scene->name).c_str());
            const int barChoice = scene->bars == 1 ? 0 : scene->bars == 2 ? 1 : scene->bars == 4 ? 2 : 3;
            choose(barsBox, barChoice);
        }
        refreshSteps();
    }

    void refreshSteps() {
        auto* scene = currentScene();
        bar = scene ? std::clamp(bar, 0, scene->bars - 1) : 0;
        const auto text = scene ? L"小節 " + std::to_wstring(bar + 1) + L" / " + std::to_wstring(scene->bars) +
            L"   ·   Pad " + std::to_wstring(selectedPad + 1) : L"新增場景後，設定取樣的節拍";
        SetWindowTextW(barCaption, text.c_str());
        for (auto widget : stepButtons) {
            EnableWindow(widget, scene && draft.pads[selectedPad].has_value());
            InvalidateRect(widget, nullptr, FALSE);
        }
    }

    void refreshSong() {
        SendMessageW(songBox, LB_RESETCONTENT, 0, 0);
        for (const auto& entry : draft.song) {
            const auto* scene = draft.scene(entry.scene);
            const auto name = (scene ? wide(scene->name) : L"場景") + L"   × " + std::to_wstring(entry.repeats);
            SendMessageW(songBox, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(name.c_str()));
        }
        selectedEntry = std::clamp(selectedEntry, 0, std::max(0, static_cast<int>(draft.song.size()) - 1));
        SendMessageW(songBox, LB_SETCURSEL, draft.song.empty() ? -1 : selectedEntry, 0);
        refreshRepeats();
    }

    void refreshRepeats() {
        choose(repeatBox, draft.song.empty() ? -1 : draft.song[selectedEntry].repeats - 1);
        EnableWindow(repeatBox, !draft.song.empty());
    }

    void auditionEdit() {
        playPending = false;
        player.clear();
        soundKey.clear();
    }

    void readTempo() {
        const auto next = readText(tempoBox) == initialTempoText ? number(baseline, "bpm", 120) :
            readNumber(tempoBox, 40, 240, "編曲 BPM 請輸入 40 到 240。");
        if (next != draft.bpm || syncOption != draft.syncTempo) {
            auditionEdit();
            draft.bpm = next;
            draft.syncTempo = syncOption;
        }
    }

    void playPlan(ArrangementPlan plan, std::string key, bool repeat) {
        if (soundKey == key && player.duration() > 0) {
            repeatSound = repeat;
            player.stop();
            player.resume();
            status(L"播放中");
            return;
        }
        if (render.valid()) {
            if (playPending && pendingKey == key) repeatSound = repeat;
            else status(L"音訊準備中，請稍候再播放此取樣。");
            return;
        }
        player.clear();
        repeatSound = repeat;
        playPending = true;
        pendingKey = std::move(key);
        auto assets = session.assets;
        std::packaged_task<AudioBuffer()> task([assets = std::move(assets), plan = std::move(plan)]() mutable {
            Session snapshot;
            snapshot.assets = std::move(assets);
            return renderArrangement(snapshot, plan);
        });
        auto future = task.get_future();
        std::thread(std::move(task)).detach();
        render = std::move(future);
        status(L"正在準備播放…");
    }

    void playPad(int pad) {
        selectedPad = pad;
        refreshPads();
        const auto& sample = draft.pads[pad];
        if (!sample) {
            status(L"已選取空 Pad，可使用上方的「指派所選 Pad」。");
            return;
        }
        readTempo();
        if (!draft.playable(session, *sample)) throw std::runtime_error("這個 Pad 的原始音檔或取樣範圍已失效。");
        const double speed = draft.speedFor(session, *sample);
        playPlan({{{pad, *sample, 0, speed}}, (sample->end - sample->start) / speed},
                 "pad" + std::to_string(pad), false);
    }

    void tick() {
        if (render.valid() && render.wait_for(std::chrono::seconds(0)) == std::future_status::ready) {
            const bool play = playPending;
            playPending = false;
            try {
                auto audio = render.get();
                if (play) {
                    player.start(audio);
                    soundKey = std::move(pendingKey);
                    status(L"播放中");
                }
            } catch (const std::exception& error) {
                if (play) status(wide(error.what()));
            }
        }
        if (!player.playing() && player.duration() > 0 && player.position() >= player.duration()) {
            player.stop();
            if (repeatSound) player.resume();
            else status(L"播放完畢");
        }
    }

    std::optional<std::string> scope() {
        if (choice(modeBox) == 1) return std::nullopt;
        if (const auto* scene = currentScene()) return scene->id;
        throw std::runtime_error("請先新增要播放的場景。");
    }

    Json projectValue() const {
        auto current = draft.json();
        if (current == baseline) return original;
        return current;
    }

    void close(bool cancel, bool send = false) {
        if (!cancel) {
            readTempo();
            ArrangementResult output{projectValue(), Json::array(), insertion, std::nullopt};
            if (send) {
                const auto plan = draft.plan(session, scope());
                output.addedTracks = arrangementTracks(session, plan, insertion, newID);
                const bool hasTrailingRest = std::all_of(plan.hits.begin(), plan.hits.end(), [&](const auto& hit) {
                    return hit.position + (hit.sample.end - hit.sample.start) / hit.speed < plan.duration - .001;
                });
                if (hasTrailingRest) output.endMarker = insertion + plan.duration;
            }
            result = std::move(output);
        }
        done = true;
        ShowWindow(hwnd, SW_HIDE);
    }

    void changeStep(int step) {
        auto* scene = currentScene();
        if (!scene || !draft.pads[selectedPad]) return;
        auditionEdit();
        scene->hits[selectedPad].flip(bar * arrangementStepsPerBar + step);
        InvalidateRect(stepButtons[step], nullptr, FALSE);
    }

    void newScene() {
        if (draft.scenes.size() >= arrangementMaxScenes) throw std::runtime_error("最多可以建立 32 個場景。");
        std::string name;
        for (int number = 1; name.empty(); ++number) {
            const auto proposed = "場景 " + std::to_string(number);
            const bool used = std::any_of(draft.scenes.begin(), draft.scenes.end(), [&](const auto& scene) {
                return scene.name == proposed;
            });
            if (!used) name = proposed;
        }
        draft.scenes.push_back({newID(), std::move(name), 1, true, {}});
        selectedScene = static_cast<int>(draft.scenes.size()) - 1;
        bar = 0;
        auditionEdit();
        refreshScenes();
    }

    void renameScene() {
        auto* scene = currentScene();
        if (!scene) return;
        auto title = readText(nameBox);
        const auto start = title.find_first_not_of(L" \t\r\n");
        if (start == std::wstring::npos) throw std::runtime_error("請輸入場景名稱。");
        const auto end = title.find_last_not_of(L" \t\r\n");
        auto name = utf8(title.substr(start, end - start + 1));
        if (name.empty()) throw std::runtime_error("這個場景名稱無法儲存。");
        scene->name = std::move(name);
        scene->autoNamed = false;
        refreshScenes();
        refreshSong();
    }

    void removeScene() {
        auto* scene = currentScene();
        if (!scene) return;
        if (MessageBoxW(hwnd, L"要刪除這個場景和歌曲順序中的相關項目嗎？", L"刪除場景",
                        MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION) != IDYES) return;
        const auto id = scene->id;
        draft.song.erase(std::remove_if(draft.song.begin(), draft.song.end(), [&](const auto& entry) {
            return entry.scene == id;
        }), draft.song.end());
        draft.scenes.erase(draft.scenes.begin() + selectedScene);
        bar = 0;
        auditionEdit();
        refreshScenes();
        refreshSong();
    }

    void changeBars() {
        auto* scene = currentScene();
        const int index = choice(barsBox);
        if (!scene || index < 0 || index > 3) return;
        const int bars = 1 << index;
        if (bars < scene->bars) {
            const int steps = bars * arrangementStepsPerBar;
            const bool losesHits = std::any_of(scene->hits.begin(), scene->hits.end(), [&](const auto& hits) {
                return (hits >> steps).any();
            });
            if (losesHits && MessageBoxW(hwnd, L"縮短場景會清除移出範圍的節拍。要繼續嗎？", L"縮短場景",
                MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION) != IDYES) {
                refreshSceneDetails();
                return;
            }
            for (auto& hits : scene->hits)
                for (int step = steps; step < scene->steps(); ++step) hits.reset(step);
        }
        scene->bars = bars;
        auditionEdit();
        refreshSteps();
    }

    void moveEntry(int offset) {
        const int target = selectedEntry + offset;
        if (draft.song.empty() || target < 0 || target >= static_cast<int>(draft.song.size())) return;
        std::swap(draft.song[selectedEntry], draft.song[target]);
        selectedEntry = target;
        auditionEdit();
        refreshSong();
    }

    void command(int id, int note) {
        if (id != Song && note == CBN_SELCHANGE) {
            if (id == Source) loadSourceRange();
            if (id == Scene) {
                selectedScene = choice(sceneBox);
                bar = 0;
                refreshSceneDetails();
            }
            if (id == Bars) changeBars();
            if (id == Repeats && !draft.song.empty()) {
                draft.song[selectedEntry].repeats = choice(repeatBox) + 1;
                auditionEdit();
                refreshSong();
            }
            return;
        }
        if (id == Song && note == LBN_SELCHANGE) {
            const auto selected = static_cast<int>(SendMessageW(songBox, LB_GETCURSEL, 0, 0));
            if (selected >= 0 && selected < static_cast<int>(draft.song.size())) selectedEntry = selected;
            refreshRepeats();
            return;
        }
        if (note != BN_CLICKED) return;
        if (id >= PadFirst && id < PadFirst + arrangementPadCount) {
            playPad(id - PadFirst);
            return;
        }
        if (id >= StepFirst && id < StepFirst + arrangementStepsPerBar) {
            changeStep(id - StepFirst);
            return;
        }
        switch (id) {
            case Assign:
                draft.pads[selectedPad] = selectedRange();
                auditionEdit();
                refreshPads();
                status(L"已指派取樣。");
                break;
            case ClearPad:
                if (!draft.pads[selectedPad]) break;
                if (MessageBoxW(hwnd, L"要清除這個 Pad 與它的編排節拍嗎？", L"清除 Pad",
                               MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION) != IDYES) break;
                draft.clearPad(selectedPad);
                auditionEdit();
                refreshPads();
                status(L"已清除 Pad。");
                break;
            case Slice: {
                const auto count = draft.slicePads(session, selectedRange(), 1);
                if (count <= 0) throw std::runtime_error("沒有空的 Pad 或完整拍點。請先確認音檔 BPM、第一拍與取樣範圍。");
                auditionEdit();
                refreshPads();
                status(L"已切出 " + std::to_wstring(count) + L" 個單拍取樣。");
                break;
            }
            case AddScene: newScene(); break;
            case Rename: renameScene(); break;
            case RemoveScene: removeScene(); break;
            case PreviousBar: --bar; refreshSteps(); break;
            case NextBar: ++bar; refreshSteps(); break;
            case AddEntry:
                if (const auto* scene = currentScene()) {
                    if (draft.song.size() >= arrangementMaxSongEntries)
                        throw std::runtime_error("歌曲順序最多支援 64 個項目。");
                    draft.song.push_back({newID(), scene->id, 1});
                    selectedEntry = static_cast<int>(draft.song.size()) - 1;
                    auditionEdit();
                    refreshSong();
                }
                break;
            case RemoveEntry:
                if (!draft.song.empty()) {
                    draft.song.erase(draft.song.begin() + selectedEntry);
                    auditionEdit();
                    refreshSong();
                }
                break;
            case Up: moveEntry(-1); break;
            case Down: moveEntry(1); break;
            case Play: {
                readTempo();
                const auto target = scope();
                playPlan(draft.plan(session, target), target ? "scene:" + *target : "song", loopOption);
                break;
            }
            case Stop:
                playPending = repeatSound = false;
                player.stop();
                status(L"已停止。");
                break;
            case Loop:
                loopOption = !loopOption;
                repeatSound = loopOption && (playPending ? pendingKey : soundKey).rfind("pad", 0) != 0;
                InvalidateRect(loopBox, nullptr, FALSE);
                break;
            case TempoSync:
                syncOption = !syncOption;
                InvalidateRect(syncBox, nullptr, FALSE);
                readTempo();
                break;
            case Save: close(false); break;
            case Cancel: close(true); break;
            case SendToTimeline: close(false, true); break;
        }
    }

    void draw(const DRAWITEMSTRUCT& item) {
        const int id = static_cast<int>(item.CtlID);
        bool active = id == TempoSync ? syncOption : id == Loop && loopOption;
        bool assigned = false;
        if (id >= PadFirst && id < PadFirst + arrangementPadCount) {
            const int pad = id - PadFirst;
            active = pad == selectedPad;
            assigned = draft.pads[pad].has_value();
        }
        if (id >= StepFirst && id < StepFirst + arrangementStepsPerBar) {
            const int step = id - StepFirst;
            if (const auto* scene = currentScene())
                active = scene->hits[selectedPad].test(bar * arrangementStepsPerBar + step);
        }
        const bool disabled = (item.itemState & ODS_DISABLED) != 0;
        auto color = active ? accent : assigned ? RGB(50, 76, 66) : surface;
        if (item.itemState & ODS_SELECTED) color = active ? RGB(153, 209, 99) : field;
        if (disabled) color = RGB(29, 34, 40);
        fill(item.hDC, item.rcItem, color);
        auto rect = item.rcItem;
        SetBkMode(item.hDC, TRANSPARENT);
        SetTextColor(item.hDC, active ? RGB(26, 39, 25) : disabled ? secondary : ink);
        const auto oldFont = SelectObject(item.hDC, font);
        std::wstring title = readText(item.hwndItem);
        if (id == Loop || id == TempoSync) title = (active ? L"✓  " : L"□  ") + title;
        if (id == SendToTimeline) {
            InflateRect(&rect, -1, -1);
            const auto pen = GetStockObject(DC_PEN);
            const auto oldPen = SelectObject(item.hDC, pen);
            const auto oldBrush = SelectObject(item.hDC, GetStockObject(NULL_BRUSH));
            SetDCPenColor(item.hDC, accent);
            Rectangle(item.hDC, rect.left, rect.top, rect.right, rect.bottom);
            SelectObject(item.hDC, oldBrush);
            SelectObject(item.hDC, oldPen);
        }
        DrawTextW(item.hDC, title.c_str(), static_cast<int>(title.size()), &rect,
                  DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
        SelectObject(item.hDC, oldFont);
        if (item.itemState & ODS_FOCUS) {
            InflateRect(&rect, -3, -3);
            DrawFocusRect(item.hDC, &rect);
        }
    }

    void paint() const {
        PAINTSTRUCT ps{};
        const auto dc = BeginPaint(hwnd, &ps);
        RECT bounds{};
        GetClientRect(hwnd, &bounds);
        fill(dc, bounds, base);
        fill(dc, RECT{406, 13, 407, 378}, field);
        fill(dc, RECT{20, 376, 827, 377}, field);
        fill(dc, RECT{20, 431, 827, 432}, field);
        EndPaint(hwnd, &ps);
    }

    static LRESULT CALLBACK dispatch(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
        if (message == WM_NCCREATE) {
            auto* window = static_cast<Window*>(reinterpret_cast<CREATESTRUCTW*>(lparam)->lpCreateParams);
            window->hwnd = hwnd;
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(window));
        }
        auto* window = reinterpret_cast<Window*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        if (!window) return DefWindowProcW(hwnd, message, wparam, lparam);
        try {
            switch (message) {
                case WM_ERASEBKGND: return 1;
                case WM_PAINT: window->paint(); return 0;
                case WM_DRAWITEM: window->draw(*reinterpret_cast<const DRAWITEMSTRUCT*>(lparam)); return TRUE;
                case WM_CTLCOLORSTATIC: case WM_CTLCOLOREDIT: case WM_CTLCOLORLISTBOX: {
                    const bool plain = message == WM_CTLCOLORSTATIC;
                    auto dc = reinterpret_cast<HDC>(wparam);
                    SetTextColor(dc, plain ? secondary : ink);
                    SetBkColor(dc, plain ? base : surface);
                    return reinterpret_cast<LRESULT>(plain ? window->backgroundBrush : window->inputBrush);
                }
                case WM_TIMER: window->tick(); return 0;
                case WM_COMMAND: window->command(LOWORD(wparam), HIWORD(wparam)); return 0;
                case WM_CLOSE:
                    if (window->projectValue() != window->original || readText(window->tempoBox) != window->initialTempoText) {
                        const auto answer = MessageBoxW(hwnd, L"要保留編曲變更嗎？", L"關閉編曲",
                                                       MB_YESNOCANCEL | MB_DEFBUTTON1 | MB_ICONQUESTION);
                        if (answer == IDCANCEL) return 0;
                        window->close(answer == IDNO);
                    } else {
                        window->close(true);
                    }
                    return 0;
                case WM_NCDESTROY:
                    window->hwnd = nullptr;
                    window->done = true;
                    SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
                    break;
            }
        } catch (const std::exception& error) {
            window->status(wide(error.what()));
            return 0;
        }
        return DefWindowProcW(hwnd, message, wparam, lparam);
    }

    bool handleKey(const MSG& message) {
        if (message.message != WM_KEYDOWN || (message.hwnd != hwnd && !IsChild(hwnd, message.hwnd))) return false;
        wchar_t className[32]{};
        GetClassNameW(message.hwnd, className, 32);
        const bool editing = _wcsicmp(className, L"Edit") == 0;
        const bool selecting = _wcsicmp(className, L"ComboBox") == 0 &&
            SendMessageW(message.hwnd, CB_GETDROPPEDSTATE, 0, 0);
        if (message.wParam == VK_ESCAPE && !selecting) {
            SendMessageW(hwnd, WM_CLOSE, 0, 0);
            return true;
        }
        if (editing || selecting || GetKeyState(VK_CONTROL) < 0 || GetKeyState(VK_MENU) < 0) return false;
        const int pad = arrangementPadForKey(static_cast<wchar_t>(message.wParam));
        if (pad < 0) return false;
        if (!(message.lParam & (1LL << 30))) SendMessageW(hwnd, WM_COMMAND, PadFirst + pad, 0);
        return true;
    }
};

} // namespace arrangement_ui

inline std::optional<ArrangementResult> showArrangement(HWND owner, const Session& session, const Json* selectedClip,
    const std::string& sourceId, double insertion, const std::function<std::string()>& newID) {
    using arrangement_ui::Window;
    auto instance = GetModuleHandleW(nullptr);
    constexpr auto className = L"BeatBlocksWindowsArrangement";
    WNDCLASSW type{};
    type.hInstance = instance;
    type.lpfnWndProc = Window::dispatch;
    type.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    type.lpszClassName = className;
    if (!RegisterClassW(&type) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS)
        throw std::runtime_error("無法註冊編曲視窗。");

    constexpr DWORD styles = WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_CLIPCHILDREN;
    constexpr DWORD extendedStyles = WS_EX_DLGMODALFRAME | WS_EX_CONTROLPARENT;
    RECT rect{0, 0, 847, 530};
    AdjustWindowRectEx(&rect, styles, FALSE, extendedStyles);
    const int width = rect.right - rect.left;
    const int height = rect.bottom - rect.top;
    RECT parent{};
    GetWindowRect(owner, &parent);
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    GetMonitorInfoW(MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST), &monitor);
    const auto work = monitor.rcWork;
    const auto x = std::clamp((parent.left + parent.right - width) / 2, work.left, std::max(work.left, work.right - width));
    const auto y = std::clamp((parent.top + parent.bottom - height) / 2, work.top, std::max(work.top, work.bottom - height));

    Window window(session, newID, insertion);
    const auto hwnd = CreateWindowExW(extendedStyles, className, L"編曲 · BeatBlocks Studio PRO", styles,
                                     x, y, width, height, owner, nullptr, instance, &window);
    if (!hwnd) throw std::runtime_error("無法開啟編曲視窗。");
    window.setup(selectedClip, sourceId);
    EnableWindow(owner, FALSE);
    ShowWindow(hwnd, SW_SHOWNORMAL);
    SetFocus(window.padButtons.front());
    MSG message{};
    while (!window.done) {
        const auto poll = GetMessageW(&message, nullptr, 0, 0);
        if (poll <= 0) {
            if (poll == 0) PostQuitMessage(static_cast<int>(message.wParam));
            break;
        }
        if (!window.handleKey(message) && !IsDialogMessageW(hwnd, &message)) {
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    EnableWindow(owner, TRUE);
    SetActiveWindow(owner);
    return std::move(window.result);
}

} // namespace bb
