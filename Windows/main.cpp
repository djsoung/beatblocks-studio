#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <commdlg.h>
#include <commctrl.h>
#include <shellapi.h>
#include <objbase.h>
#include <windowsx.h>

#include "session.hpp"
#include "timeline.hpp"
#include "windows_audio.hpp"
#ifdef BEATBLOCKS_WINDOWS_PRO
#include "vst3_window.hpp"
#include "arrangement_window.hpp"
#include "serato_window.hpp"
#endif

#include <array>
#include <atomic>
#include <chrono>
#include <cwchar>
#include <future>
#include <iomanip>
#include <sstream>

namespace {
using namespace bb;
namespace ui = bb::ui;
constexpr COLORREF background = RGB(22, 26, 31);
constexpr COLORREF panel = RGB(28, 34, 41);
constexpr COLORREF textColor = RGB(227, 237, 242);
constexpr COLORREF mutedColor = RGB(155, 172, 185);
constexpr COLORREF lime = RGB(185, 239, 124);
constexpr int toolbarHeight = 55, footerHeight = 39, sidebarWidth = 200, inspectorWidth = 205;
constexpr auto productName = isWindowsPro ? L"BeatBlocks Studio PRO" : L"BeatBlocks Studio Lite";
constexpr auto appVersion = isWindowsPro ? L"Windows 預覽版 0.1.2" : L"Windows 0.1.4";

enum Command { New = 100, Open, Import, Save, SaveAs, Export, Quit, Undo, Redo, Remove, Copy, Paste,
               Pointer, Razor, Magnet, BeatGrid, Play, Stop, ZoomIn, ZoomOut, Fit, AddTrack, Apply,
               SourceMode, MultiMode, Loop, About, Mute, Solo, MainOut, MainOutBypass, StemPanel, ClipFXPanel, VSTPanel, Arrangement, Serato, RestoreStem, SetBeatOrigin };
enum class Drag { None, Move, TrimIn, TrimOut, FadeIn, FadeOut };

std::wstring wide(const std::string& text) {
    if (text.empty()) return {};
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()), nullptr, 0);
    if (!length) return L"無法顯示文字";
    std::wstring result(static_cast<size_t>(length), L'\0');
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()), result.data(), length);
    return result;
}

std::string uniqueID() {
    GUID guid{};
    if (FAILED(CoCreateGuid(&guid))) throw std::runtime_error("Could not generate a project identifier.");
    wchar_t text[40]{};
    StringFromGUID2(guid, text, 40);
    std::wstring uuid(text + 1, 36);
    return {uuid.begin(), uuid.end()};
}

std::wstring formatted(double value, int precision = 2) {
    std::wostringstream out;
    out << std::fixed << std::setprecision(precision) << value;
    return out.str();
}

std::wstring timeLabel(double seconds) {
    const auto ms = static_cast<long long>(std::max(0., seconds) * 1000);
    wchar_t result[48]{};
    std::swprintf(result, 48, L"%lld:%02lld.%03lld", ms / 60000, (ms / 1000) % 60, ms % 1000);
    return result;
}

fs::path dialog(HWND owner, const wchar_t* filter, bool save = false, const wchar_t* extension = nullptr) {
    std::vector<wchar_t> path(32768);
    OPENFILENAMEW files{};
    files.lStructSize = sizeof(files);
    files.hwndOwner = owner;
    files.lpstrFile = path.data();
    files.nMaxFile = static_cast<DWORD>(path.size());
    files.lpstrFilter = filter;
    files.lpstrDefExt = extension;
    files.Flags = OFN_EXPLORER | OFN_NOCHANGEDIR | OFN_PATHMUSTEXIST |
        (save ? OFN_OVERWRITEPROMPT : OFN_FILEMUSTEXIST);
    if (!(save ? GetSaveFileNameW(&files) : GetOpenFileNameW(&files))) return {};
    return fs::path(path.data());
}

void writeSession(Session& session, const fs::path& document) {
    Json contents = session.data;
    const auto folder = document.parent_path();
    fs::create_directories(folder / "Backup");
    fs::create_directories(folder / "Conformed Files");
    fs::create_directories(folder / "Imported Files");
    fs::create_directories(folder / "Merged Files");
    std::vector<std::pair<Asset*, fs::path>> savedAssets;
    for (auto& song : contents["sources"]) {
        const auto item = session.assets.find(value(song, "id"));
        auto* asset = item == session.assets.end() ? nullptr : item->second.get();
        if (!asset || !fs::is_regular_file(asset->file))
            throw std::runtime_error("找不到原始音檔，無法建立可搬移的 Session。");
        const auto id = value(song, "id");
        if (id.empty() || id.find_first_not_of("0123456789abcdefABCDEF-") != std::string::npos)
            throw std::runtime_error("Invalid media identifier.");
        const auto relative = fs::path("Conformed Files") / id / asset->file.filename();
        auto target = folder / relative;
        fs::create_directories(target.parent_path());
        if (fs::exists(target) && !fs::equivalent(target, asset->file)) {
            auto name = fs::u8path(uniqueID() + "-");
            name += target.filename();
            target = target.parent_path() / name;
        }
        if (!fs::exists(target)) fs::copy_file(asset->file, target);
        song["path"] = target.lexically_relative(folder).generic_u8string();
        savedAssets.emplace_back(asset, target);
        if (const auto* bank = isWindowsPro ? session.stemBank(id) : nullptr;
            bank && (session.pendingStemFiles.count(id) || !has(song, "stemPaths") ||
                session.origin.empty() || !song["stemPaths"].is_object())) {
            auto stems = Json::object();
            for (size_t part = 0; part < bank->size(); ++part) {
                auto destination = target.parent_path() / fs::u8path("Stem-" + std::string(projectStemNames[part]) + ".wav");
                if (fs::exists(destination))
                    destination = target.parent_path() / fs::u8path(uniqueID() + ".wav");
                writeWav(destination, (*bank)[part]);
                stems[projectStemNames[part]] = destination.lexically_relative(folder).generic_u8string();
            }
            song["stemPaths"] = std::move(stems);
        } else if (!session.origin.empty() && has(song, "stemPaths") && song["stemPaths"].is_object()) {
            for (auto& stem : song["stemPaths"]) {
                if (!stem.is_string()) continue;
                const auto original = resolveMedia(session.origin, stem.get<std::string>());
                if (original.empty() || !fs::is_regular_file(original)) continue;
                auto destination = target.parent_path() / original.filename();
                if (fs::exists(destination) && !fs::equivalent(destination, original)) {
                    auto name = fs::u8path(uniqueID() + "-");
                    name += original.filename();
                    destination = target.parent_path() / name;
                }
                if (!fs::exists(destination)) fs::copy_file(original, destination);
                stem = destination.lexically_relative(folder).generic_u8string();
            }
        }
    }
    contents["mediaStorage"] = "copyInProject";
    const auto temp = folder / fs::u8path(uniqueID() + ".tmp");
    try {
        const auto marker = folder / ".beatblocks-project";
        if (!fs::exists(marker)) {
            std::ofstream layout(marker, std::ios::binary);
            layout << "BeatBlocks project layout 1\n";
            layout.close();
            if (!layout) throw std::runtime_error("無法建立專案資料夾。");
        }
        std::ofstream output(temp, std::ios::binary);
        output << contents.dump(2);
        output.close();
        if (!output) throw std::runtime_error("無法寫入 Session。");
        if (fs::is_regular_file(document)) fs::copy_file(document, folder / "Backup" /
            (document.stem().wstring() + L"-previous.beatblocks"), fs::copy_options::overwrite_existing);
        if (!MoveFileExW(temp.c_str(), document.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
            throw std::runtime_error("無法更新 Session。請檢查儲存位置。");
        for (auto& saved : savedAssets) saved.first->file = std::move(saved.second);
        session.data = std::move(contents);
        session.origin = document;
        session.pendingStemFiles.clear();
    } catch (...) {
        std::error_code error;
        fs::remove(temp, error);
        throw;
    }
}

struct App {
    HWND window{};
    HFONT regular{};
    HFONT heading{};
    HBRUSH editBackground{};
    std::vector<std::pair<int, HWND>> buttons;
    std::vector<HWND> controls;
    Session session;
    fs::path document;
    std::vector<Json> undo, redo;
    Json clipboard;
    std::string selection, songId;
    size_t lane = 0;
    bool dirty = false, razor = false, magnet = true, grid = false, sourceMode = false, loop = false;
    bool masteringPanel = false;
    int audioPanel = 0;
    std::array<HWND, 8> routeFields{};
    std::array<HWND, 4> effectMenus{};
    HWND effectEnabled{};
    struct StemWork {
        std::atomic<bool> cancelled{false};
        std::atomic<int> percentage{0};
    };
    std::shared_ptr<StemWork> stemWork;
    std::future<StemBank> pendingStems;
    std::function<void()> afterStems;
    std::string separating;
    std::shared_ptr<Asset> separatingAsset;
    int lastStemPercentage = -1;
    std::future<void> writingAudio;
    fs::path writingPath;
    double scale = 80, scroll = 0, playhead = 0;
    int topTrack = 0;
    std::wstring status = L"拖入音檔，或按 Ctrl+I 匯入";
    Drag drag = Drag::None;
    Json originalClip;
    POINT dragOrigin{};
    bool wasDragged = false;
    std::optional<SnapPoint> guide;
    SoundPlayer player;
    std::optional<AudioBuffer> mix;
    std::future<AudioBuffer> pending;
    bool playWhenReady = false;
    unsigned renderRevision = 0, pendingRevision = 0;

    ~App() {
        if (stemWork) stemWork->cancelled = true;
        if (regular) DeleteObject(regular);
        if (heading) DeleteObject(heading);
        if (editBackground) DeleteObject(editBackground);
    }

    void paintRect(HDC dc, RECT bounds, COLORREF color) const {
        HBRUSH brush = CreateSolidBrush(color);
        FillRect(dc, &bounds, brush);
        DeleteObject(brush);
    }

    void label(HDC dc, RECT rect, const std::wstring& string, COLORREF color = textColor,
               bool title = false, UINT align = DT_LEFT) const {
        HGDIOBJ original = SelectObject(dc, title ? heading : regular);
        SetBkMode(dc, TRANSPARENT);
        SetTextColor(dc, color);
        DrawTextW(dc, string.c_str(), static_cast<int>(string.size()), &rect,
                  DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX | align);
        SelectObject(dc, original);
    }

    void invalidate() { InvalidateRect(window, nullptr, FALSE); }

    void create() {
        regular = CreateFontW(-15, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                              0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
        heading = CreateFontW(-16, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                              0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
        editBackground = CreateSolidBrush(RGB(41, 48, 55));
        std::vector<std::pair<int, const wchar_t*>> options{
                {Import,L"匯入"}, {Open,L"開啟"}, {Save,L"儲存"}, {SourceMode,L"單曲"},
                {MultiMode,L"多軌"}, {Pointer,L"指標 V"}, {Razor,L"切刀 R"}, {Magnet,L"磁鐵 S"},
                {BeatGrid,L"拍格"}, {SetBeatOrigin,L"設定拍格起點"}, {AddTrack,L"＋音軌"}, {Play,L"播放"}, {Stop,L"停止"},
                {Loop,L"循環 L"}, {Export,L"輸出 WAV"}, {ZoomOut,L"−"}, {ZoomIn,L"＋"}, {Fit,L"全覽"},
                {Apply,L"套用"}, {Mute,L"靜音"}, {Solo,L"Solo"}};
        if constexpr (isWindowsPro) {
            options.emplace_back(StemPanel, L"Stem");
            options.emplace_back(VSTPanel, L"VST3");
            options.emplace_back(RestoreStem, L"還原原音");
            options.emplace_back(MainOut, L"Main Out 調音");
            options.emplace_back(MainOutBypass, L"啟用調音");
        }
        options.emplace_back(ClipFXPanel, isWindowsPro ? L"片段效果" : L"持續效果");
        for (const auto& pair : options) {
            auto control = CreateWindowExW(0, L"BUTTON", pair.second, WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
                0, 0, 0, 0, window, reinterpret_cast<HMENU>(static_cast<INT_PTR>(pair.first)), GetModuleHandleW(nullptr), nullptr);
            buttons.emplace_back(pair.first, control);
        }
        auto tooltip = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_NOPREFIX,
            CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, window, nullptr, GetModuleHandleW(nullptr), nullptr);
        SendMessageW(tooltip, TTM_SETMAXTIPWIDTH, 0, 350);
        for (const auto& [id, control] : buttons) {
            const wchar_t* hint = id == SetBeatOrigin ? L"以目前播放指針的位置，設定所選方塊的拍格第一拍。" :
                id == BeatGrid ? L"剪同一首歌、把前後兩段接起來時，若怕切點落在兩拍之間，可以開啟「拍格」，讓剪切點和接段位置對齊拍點。接好後建議從接點前一小段開始試聽，確認節奏接得順。" : nullptr;
            if (hint) {
                TOOLINFOW item{sizeof(TOOLINFOW), TTF_IDISHWND | TTF_SUBCLASS, window,
                    reinterpret_cast<UINT_PTR>(control), {}, nullptr, const_cast<LPWSTR>(hint), 0, nullptr};
                SendMessageW(tooltip, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&item));
            }
        }
        for (int index = 0; index < 8; ++index) {
            auto field = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | WS_VISIBLE | WS_TABSTOP | WS_BORDER | ES_AUTOHSCROLL,
                0, 0, 0, 0, window, nullptr, GetModuleHandleW(nullptr), nullptr);
            SendMessageW(field, WM_SETFONT, reinterpret_cast<WPARAM>(regular), FALSE);
            SendMessageW(field, EM_SETLIMITTEXT, 30, 0);
            controls.push_back(field);
        }
        const auto widget = [&](const wchar_t* kind, const wchar_t* title, DWORD style) {
            auto field = CreateWindowExW(0, kind, title, WS_CHILD | WS_TABSTOP | style, 0, 0, 0, 0,
                                        window, nullptr, GetModuleHandleW(nullptr), nullptr);
            SendMessageW(field, WM_SETFONT, reinterpret_cast<WPARAM>(regular), FALSE);
            return field;
        };
        if constexpr (isWindowsPro) {
            const wchar_t* parts[] = {L"鼓聲", L"Bass", L"旋律", L"人聲"};
            for (size_t i = 0; i < routeFields.size(); ++i)
                routeFields[i] = widget(L"BUTTON", parts[i % 4], BS_AUTOCHECKBOX);
            effectMenus[1] = widget(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL);
            effectMenus[3] = widget(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL);
            for (const auto name : {L"關閉片尾效果", L"Echo Out", L"Reverb Out", L"Vinyl Brake"})
                SendMessageW(effectMenus[1], CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(name));
        }
        effectEnabled = widget(L"BUTTON", L"啟用持續效果", BS_AUTOCHECKBOX);
        effectMenus[0] = widget(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL);
        effectMenus[2] = widget(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL);
        const wchar_t* effectNames[] = {L"Echo", L"Ping-Pong", L"Tape Echo", L"Reverb", L"Room", L"Plate",
            L"低通", L"高通", L"帶通", L"Chorus", L"Flanger", L"Phaser", L"Tremolo", L"Gate", L"Bit Crusher", L"Overdrive"};
        for (const auto name : effectNames)
            SendMessageW(effectMenus[0], CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(name));
        for (const auto name : {L"1 拍", L"1/2 拍", L"1/4 拍", L"1/8 拍"}) {
            SendMessageW(effectMenus[2], CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(name));
            if constexpr (isWindowsPro) SendMessageW(effectMenus[3], CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(name));
        }
        DragAcceptFiles(window, TRUE);
        SetTimer(window, 1, 16, nullptr);
        fresh();
    }

    void layout() const {
        RECT area{};
        GetClientRect(window, &area);
        int x = 12;
        for (const auto& button : buttons) {
            const int id = button.first;
            int width = id == Export ? 91 : id == SetBeatOrigin ? 117 : 59;
            const bool inspector = id == Apply || id == Mute || id == Solo || id == MainOut ||
                id == MainOutBypass || id == StemPanel || id == VSTPanel || id == ClipFXPanel || id == RestoreStem;
            const bool footer = id == ZoomIn || id == ZoomOut || id == Fit ||
                (id == Export && area.right < 1120);
            if (inspector) {
                if (id == StemPanel || id == VSTPanel || id == ClipFXPanel) {
                    const int offset = id == StemPanel || !isWindowsPro ? 0 : id == VSTPanel ? 52 : 104;
                    const int panelWidth = isWindowsPro ? (id == ClipFXPanel ? 77 : 48) : 181;
                    MoveWindow(button.second, area.right - inspectorWidth + 12 + offset,
                               toolbarHeight + 421, panelWidth, 28, TRUE);
                } else {
                    const int effectApply = isWindowsPro ? 355 : 181;
                    const int offset = id == MainOut ? 386 : id == Apply ? (audioPanel == ClipFXPanel ? effectApply : 320) : 353;
                    MoveWindow(button.second, area.right - inspectorWidth + 12 + (id == Solo ? 89 : 0),
                        toolbarHeight + offset, id == Mute || id == Solo ? 80 : 181, 28, TRUE);
                }
            } else if (footer) {
                const auto offset = id == Export ? -99 : id == ZoomOut ? 0 : id == ZoomIn ? 43 : 86;
                MoveWindow(button.second, area.right - 157 + offset,
                    area.bottom - 32, id == Export ? 91 : id == Fit ? 57 : 38, 25, TRUE);
            } else {
                MoveWindow(button.second, x, 10, width, 34, TRUE);
                x += width + 5 + (id == Save || id == MultiMode || id == BeatGrid ? 13 : 0);
            }
        }
        for (size_t i = 0; i < controls.size(); ++i) {
            const int offset = audioPanel == ClipFXPanel && i < 3 ? (i == 2 ? 256 : 96 + static_cast<int>(i) * 28) :
                59 + static_cast<int>(i) * 31;
            MoveWindow(controls[i], area.right - 97, toolbarHeight + offset, 85, 25, TRUE);
        }
        const int right = area.right - inspectorWidth + 12;
        MoveWindow(effectEnabled, right, toolbarHeight + 45, 175, 23, TRUE);
        MoveWindow(effectMenus[0], right, toolbarHeight + 69, 98, 193, TRUE);
        MoveWindow(effectMenus[2], right + 102, toolbarHeight + 69, 80, 120, TRUE);
        if constexpr (isWindowsPro) {
            for (size_t i = 0; i < routeFields.size(); ++i) {
                const int groupY = audioPanel == StemPanel ? 68 : i >= 4 ? 305 : 174;
                MoveWindow(routeFields[i], right + static_cast<int>(i % 2) * 87,
                           toolbarHeight + groupY + static_cast<int>((i % 4) / 2) * 23, 84, 23, TRUE);
            }
            MoveWindow(effectMenus[1], right, toolbarHeight + 224, 110, 120, TRUE);
            MoveWindow(effectMenus[3], right + 114, toolbarHeight + 224, 68, 120, TRUE);
        }
    }

    std::wstring caption() const { return document.empty() ? L"未命名 Session" : document.stem().wstring(); }

    void refresh() {
        const auto title = std::wstring(productName) + L"  •  " + appVersion + L"  •  " + caption() + (dirty ? L" *" : L"");
        SetWindowTextW(window, title.c_str());
        for (auto field : controls) ShowWindow(field, audioPanel ? SW_HIDE : SW_SHOWNA);
        if constexpr (isWindowsPro) {
            for (size_t i = 0; i < routeFields.size(); ++i)
                ShowWindow(routeFields[i], audioPanel == ClipFXPanel || (audioPanel == StemPanel && i < 4) ? SW_SHOWNA : SW_HIDE);
        }
        const auto showEffects = audioPanel == ClipFXPanel ? SW_SHOWNA : SW_HIDE;
        ShowWindow(effectEnabled, showEffects);
        for (auto menu : effectMenus) if (menu) ShowWindow(menu, showEffects);
        if (audioPanel) {
            showAudioOptions();
            updateInspectorButtons();
            return;
        }
        if constexpr (isWindowsPro) {
            if (masteringPanel) {
                const auto mastering = session.proMastering();
                const std::array<double, 7> fields{mastering.width * 100, mastering.thresholdDB, mastering.ratio,
                    mastering.ceilingDB, mastering.lowDB, mastering.highDB, number(session.data, "masterVolume", 1) * 100};
                for (size_t i = 0; i < fields.size(); ++i) {
                    SetWindowTextW(controls[i], formatted(fields[i], 1).c_str());
                    EnableWindow(controls[i], TRUE);
                }
                ShowWindow(controls.back(), SW_HIDE);
                updateInspectorButtons();
                return;
            }
        }
        const auto* clip = selected();
        const Json* song = session.source(songId);
        const auto& track = session.tracks()[std::min(lane, session.tracks().size() - 1)];
        std::vector<std::wstring> fields = {
            song && has(*song, "bpm") ? formatted(number(*song, "bpm"), 3) : L"",
            song ? formatted(number(*song, "firstBeat"), 3) : L"",
            clip ? formatted(number(*clip, "fadeIn"), 3) : L"",
            clip ? formatted(number(*clip, "fadeOut"), 3) : L"",
            clip ? formatted(number(*clip, "gainDB"), 1) : L"",
            clip ? formatted(rate(*clip) * 100, 1) : L"",
            formatted(number(track, "volume", 1) * 100, 1),
            formatted(number(session.data, "masterVolume", 1) * 100, 1)
        };
        if (clip && !sourceMode) {
            if (const auto* clipSong = session.source(value(*clip, "source"))) {
                fields[0] = has(*clipSong, "bpm") ? formatted(number(*clipSong, "bpm"), 3) : L"";
                fields[1] = formatted(number(*clipSong, "firstBeat"), 3);
            }
        }
        for (size_t i = 0; i < controls.size(); ++i) {
            SetWindowTextW(controls[i], fields[i].c_str());
            EnableWindow(controls[i], i < 2 ? song != nullptr : (i >= 6 || (clip && !sourceMode)));
        }
        ShowWindow(controls.back(), SW_SHOWNA);
        updateInspectorButtons();
    }

    void updateInspectorButtons() {
        const bool canSetOrigin = !sourceMode && selected() != nullptr;
        for (const auto& [id, button] : buttons) {
            if (id == SetBeatOrigin) {
                EnableWindow(button, canSetOrigin);
                ShowWindow(button, sourceMode ? SW_HIDE : SW_SHOWNA);
            }
            if (id == RestoreStem) ShowWindow(button, audioPanel == StemPanel ? SW_SHOWNA : SW_HIDE);
            if (id == Apply) SetWindowTextW(button, audioPanel && stemWork ? L"取消分離" :
                audioPanel == StemPanel ? L"套用所選聲部" : L"套用");
            if (id == StemPanel || id == ClipFXPanel) EnableWindow(button, session.source(songId) != nullptr);
            if (id == Mute || id == Solo) ShowWindow(button, masteringPanel || audioPanel ? SW_HIDE : SW_SHOWNA);
            if constexpr (isWindowsPro) {
                if (id == MainOut) SetWindowTextW(button, masteringPanel ? L"回到片段調整" : L"Main Out 調音");
                if (id == MainOutBypass) {
                    SetWindowTextW(button, session.proMastering().enabled ? L"調音已啟用 · 點此旁通" : L"調音已旁通 · 點此啟用");
                    ShowWindow(button, masteringPanel ? SW_SHOWNA : SW_HIDE);
                }
            }
            InvalidateRect(button, nullptr, FALSE);
        }
        invalidate();
    }

    void fresh() {
        session = Session{};
        session.tracks().push_back(newTrack(uniqueID(), "編舞音軌"));
        session.tracks().push_back(newTrack(uniqueID(), "音軌 2"));
        document.clear(); undo.clear(); redo.clear();
        selection.clear(); songId.clear();
        lane = 0; topTrack = 0; dirty = false;
        masteringPanel = false;
        audioPanel = 0;
        if (stemWork) stemWork->cancelled = true;
        scroll = playhead = 0; scale = 80;
        resetAudio();
        layout();
        refresh();
    }

    Json* selected() {
        if (selection.empty()) return nullptr;
        for (auto& track : session.tracks())
            for (auto& clip : track["clips"])
                if (value(clip, "id") == selection) return &clip;
        return nullptr;
    }

    void resetAudio() {
        playWhenReady = false;
        ++renderRevision;
        player.clear();
        mix.reset();
    }

    void edit(bool affectsAudio = true) {
        undo.push_back(session.data);
        if (undo.size() > 40) undo.erase(undo.begin());
        redo.clear();
        dirty = true;
        if (affectsAudio) resetAudio();
    }

    void history(bool forward) {
        auto& from = forward ? redo : undo;
        auto& to = forward ? undo : redo;
        if (from.empty()) return;
        to.push_back(session.data);
        session.data = std::move(from.back());
        from.pop_back();
        lane = std::min(lane, session.tracks().size() - 1);
        if (!session.source(songId))
            songId = session.data["sources"].empty() ? std::string{} : value(session.data["sources"].front(), "id");
        resetAudio();
        dirty = true;
        refresh();
    }

    ui::TimelineView view() {
        RECT area{};
        GetClientRect(window, &area);
        ui::TimelineView result;
        result.bounds = {sidebarWidth, toolbarHeight, std::max<long>(sidebarWidth + 1, area.right - inspectorWidth),
                         std::max<long>(toolbarHeight + 1, area.bottom - footerHeight)};
        result.start = scroll; result.scale = scale; result.playhead = playhead;
        result.firstTrack = sourceMode ? 0 : topTrack;
        if (guide) { result.guide = guide->time; result.guideSnapped = guide->snapped; }
        const auto* ref = selected();
        const auto* song = session.source(ref && !sourceMode ? value(*ref, "source") : songId);
        if (song) {
            result.bpm = number(*song, "bpm");
            result.firstBeat = number(*song, "firstBeat");
            if (ref && !sourceMode) {
                const auto firstBeat = number(*ref, "beatGridOriginSourceTime", result.firstBeat);
                result.firstBeat = number(*ref, "position") + (firstBeat - number(*ref, "start")) / rate(*ref);
                result.bpm *= rate(*ref);
            }
        } else result.bpm = 0;
        result.beatGrid = grid && result.bpm > 0;

        auto append = [&](size_t track, size_t index, const Json& clip) {
            const auto* asset = session.asset(value(clip, "source"));
            result.clips.push_back({track, index, number(clip, "position"), length(clip), number(clip, "fadeIn"),
                number(clip, "fadeOut"), wide(value(clip, "title")), asset ? &asset->waveform : nullptr,
                number(clip, "start"), number(clip, "end"), asset ? asset->audio.duration() : 0,
                value(clip, "id") == selection && !sourceMode});
        };
        if (sourceMode && song) {
            result.lanes.push_back({L"原音", false, false, 1});
            append(0, 0, {{"source", songId}, {"title", fs::u8path(value(*song, "path")).stem().u8string()},
                          {"end", number(*song, "duration")}});
        } else if (!sourceMode) {
            for (size_t track = 0; track < session.tracks().size(); ++track) {
                const auto& item = session.tracks()[track];
                result.lanes.push_back({wide(value(item, "name")), flag(item, "muted"), flag(item, "solo"),
                                        number(item, "volume", 1)});
                size_t index = 0;
                for (const auto& clip : item.at("clips")) append(track, index++, clip);
            }
        }
        return result;
    }

    void paint() {
        PAINTSTRUCT ps{};
        HDC dc = BeginPaint(window, &ps);
        if (!dc) return;
        RECT area{};
        GetClientRect(window, &area);
        HDC buffer = CreateCompatibleDC(dc);
        HBITMAP bitmap = CreateCompatibleBitmap(dc, area.right, area.bottom);
        HGDIOBJ previous = SelectObject(buffer, bitmap);
        paintRect(buffer, area, background);
        paintRect(buffer, {0, 0, area.right, toolbarHeight}, panel);
        paintRect(buffer, {0, toolbarHeight, sidebarWidth, area.bottom - footerHeight}, panel);
        paintRect(buffer, {area.right - inspectorWidth, toolbarHeight, area.right, area.bottom - footerHeight}, panel);
        paintRect(buffer, {0, area.bottom - footerHeight, area.right, area.bottom}, panel);
        label(buffer, {13, toolbarHeight + 8, sidebarWidth - 8, toolbarHeight + 35}, L"音檔", lime, true);
        int y = toolbarHeight + 41;
        for (const auto& song : session.data.at("sources")) {
            if (y + 33 > area.bottom - footerHeight) break;
            const bool active = value(song, "id") == songId;
            if (active) paintRect(buffer, {7, y, sidebarWidth - 7, y + 30}, RGB(39, 63, 62));
            const auto name = fs::u8path(value(song, "path")).stem().wstring();
            label(buffer, {13, y, 132, y + 30}, name, active ? lime : textColor);
            const double bpm = number(song, "bpm");
            if (bpm > 0) label(buffer, {134, y, sidebarWidth - 13, y + 30}, formatted(bpm, 1), mutedColor, false, DT_RIGHT);
            y += 33;
        }
        if (session.data.at("sources").empty())
            label(buffer, {13, y, sidebarWidth - 9, y + 30}, L"拖入或匯入音檔", mutedColor);
        ui::drawTimeline(buffer, view());
        const int right = area.right - inspectorWidth;
        label(buffer, {right + 12, toolbarHeight + 8, area.right - 12, toolbarHeight + 40},
              audioPanel == StemPanel ? (sourceMode || selection.empty() ? L"Stem · 整首歌曲" : L"Stem · 所選片段") :
              audioPanel == ClipFXPanel ? (isWindowsPro ? L"持續效果與片尾效果" : L"持續效果") :
              masteringPanel ? L"Main Out 調音" : sourceMode ? L"單曲拍格" : L"片段與混音", lime, true);
        if (audioPanel == ClipFXPanel) {
            label(buffer, {right + 12, toolbarHeight + 96, right + 108, toolbarHeight + 121}, L"強度 %", mutedColor);
            label(buffer, {right + 12, toolbarHeight + 124, right + 108, toolbarHeight + 149}, L"D/W %", mutedColor);
            if constexpr (isWindowsPro) {
                label(buffer, {right + 12, toolbarHeight + 151, area.right - 8, toolbarHeight + 173}, L"持續效果路由", mutedColor);
                label(buffer, {right + 12, toolbarHeight + 256, right + 108, toolbarHeight + 281}, L"片尾 D/W %", mutedColor);
                label(buffer, {right + 12, toolbarHeight + 283, area.right - 8, toolbarHeight + 305}, L"片尾效果路由", mutedColor);
            } else {
                const wchar_t* scope = sourceMode ? L"套用至整首歌曲" : L"套用至所選片段";
                if (!sourceMode && !selected()) scope = L"請先選取片段";
                label(buffer, {right + 12, toolbarHeight + 151, area.right - 8, toolbarHeight + 173}, scope, mutedColor);
            }
        } else if (masteringPanel) {
            label(buffer, {right + 12, toolbarHeight + 40, area.right - 12, toolbarHeight + 59},
                  L"作用於多軌播放與 WAV", mutedColor);
        }
        const wchar_t* clipFields[] = {L"來源 BPM", L"第一拍 秒", L"淡入（秒）", L"淡出（秒）",
                                    L"音量（dB）", L"速度（%）", L"音軌（%）", L"總輸出（%）"};
        const wchar_t* masteringFields[] = {L"立體聲寬度 %", L"壓縮閾值 dB", L"壓縮比 : 1", L"峰值上限 dB",
                                           L"低頻 EQ dB", L"高頻 EQ dB", L"總輸出 %"};
        const auto fields = masteringPanel ? masteringFields : clipFields;
        for (int i = 0; !audioPanel && i < (masteringPanel ? 7 : 8); ++i) {
            int fieldY = toolbarHeight + 59 + 31 * i;
            label(buffer, {right + 12, fieldY, right + 107, fieldY + 25}, fields[i], mutedColor);
        }
        label(buffer, {12, area.bottom - footerHeight, 136, area.bottom}, timeLabel(playhead), lime, true);
        label(buffer, {142, area.bottom - footerHeight, area.right - (area.right < 1120 ? 264 : 165), area.bottom},
              status, mutedColor);
        BitBlt(dc, 0, 0, area.right, area.bottom, buffer, 0, 0, SRCCOPY);
        SelectObject(buffer, previous);
        DeleteObject(bitmap);
        DeleteDC(buffer);
        EndPaint(window, &ps);
    }

    void drawButton(const DRAWITEMSTRUCT& item) const {
        int id = static_cast<int>(item.CtlID);
        const bool active = (id == Razor && razor) || (id == Pointer && !razor) || (id == Magnet && magnet) ||
            (id == BeatGrid && grid) || (id == SourceMode && sourceMode) || (id == MultiMode && !sourceMode) ||
            (id == Loop && loop) || (audioPanel && id == audioPanel) || (isWindowsPro && id == MainOutBypass && session.proMastering().enabled);
        const bool pressed = (item.itemState & ODS_SELECTED) != 0;
        paintRect(item.hDC, item.rcItem, active ? lime : pressed ? RGB(60, 70, 82) : RGB(44, 52, 61));
        wchar_t title[80]{};
        GetWindowTextW(item.hwndItem, title, 80);
        label(item.hDC, item.rcItem, id == Play && player.playing() ? L"暫停" : title,
              active ? RGB(24, 33, 31) : item.itemState & ODS_DISABLED ? mutedColor : textColor, false, DT_CENTER);
        if (item.itemState & ODS_FOCUS) {
            auto focus = item.rcItem;
            InflateRect(&focus, -3, -3);
            DrawFocusRect(item.hDC, &focus);
        }
    }

    bool confirmClose() {
        if (!dirty) return true;
        const int answer = MessageBoxW(window, L"要儲存目前 Session 的變更嗎？", L"BeatBlocks Studio",
                                       MB_YESNOCANCEL | MB_ICONQUESTION);
        if (answer == IDCANCEL) return false;
        return answer == IDNO || save(false);
    }

    bool save(bool asNew) {
        auto path = document;
        if (asNew || path.empty() || !fs::is_regular_file(path.parent_path() / ".beatblocks-project")) {
            const auto chosen = dialog(window, L"BeatBlocks Session\0*.beatblocks\0", true, L"beatblocks");
            if (chosen.empty()) return false;
            const auto title = chosen.stem().wstring();
            auto folder = chosen.parent_path() / title;
            for (int copy = 2; fs::exists(folder); ++copy)
                folder = chosen.parent_path() / (title + L" " + std::to_wstring(copy));
            path = folder / (folder.filename().wstring() + L".beatblocks");
        }
        writeSession(session, path);
        document = path;
        dirty = false;
        status = L"已儲存 Session 與 Conformed Files";
        refresh();
        return true;
    }

    void importFile(const fs::path& file, size_t targetLane, double at, double libraryBPM = 0) {
        if (session.tracks().size() <= targetLane) return;
        const auto audio = makeAsset(file, decodeAudio(file));
        const auto tempo = estimateTempo(audio->audio);
        if (at < 0 || at + audio->audio.duration() > 3600) throw std::runtime_error("匯入位置超出時間軸範圍。");
        edit();
        songId = uniqueID();
        const double bpm = libraryBPM >= 20 && libraryBPM <= 400 ? libraryBPM : tempo ? tempo->bpm : 0;
        session.addSource(songId, audio, bpm > 0 ? std::optional<double>{bpm} : std::nullopt,
                          tempo ? tempo->firstBeat : 0);
        selection = uniqueID();
        session.addClip(targetLane, songId, selection, at);
        lane = targetLane;
        status = bpm > 0 ? L"已加入音檔  •  " + formatted(bpm, 2) + L" BPM" : L"已加入音檔  •  可以手動輸入 BPM";
        refresh();
    }

    void open() {
        const auto file = dialog(window, L"BeatBlocks Session\0*.beatblocks\0");
        if (file.empty() || !confirmClose()) return;
        auto loaded = Session::open(file, decodeAudio);
        resetAudio();
        session = std::move(loaded);
        document = file;
        undo.clear(); redo.clear(); selection.clear(); clipReset();
        songId = session.data["sources"].empty() ? std::string{} : value(session.data["sources"].front(), "id");
        dirty = false;
        status = session.hasUnsupportedMix() ? L"已開啟。此專案有 Windows 預覽版尚未套用的音效" : L"已開啟 Session";
        refresh();
    }

    void clipReset() {
        lane = 0; topTrack = 0; sourceMode = false;
        masteringPanel = false;
        audioPanel = 0;
        if (stemWork) stemWork->cancelled = true;
        playhead = scroll = 0; scale = 80; guide.reset();
        layout();
    }

    void output() {
        const bool oneSong = sourceMode;
        if (writingAudio.valid() || (oneSong ? !session.asset(songId) : session.duration() <= 0)) return;
        if (!oneSong && session.hasUnsupportedMix() && MessageBoxW(window,
            L"此 Session 有目前版本尚未套用的外掛、效果、調音、Stem 或鎖音高。要輸出可處理的混音嗎？",
            L"輸出總混音", MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2) != IDYES) return;
        auto file = dialog(window, L"WAV 音檔\0*.wav\0", true, L"wav");
        if (file.empty()) return;
        writingPath = file;
        writingAudio = std::async(std::launch::async, [file, project = session, oneSong, id = songId] {
            const auto temp = file.parent_path() / fs::u8path(uniqueID() + ".tmp");
            try {
                writeWav(temp, oneSong ? project.renderSource(id) : project.mix());
                if (!MoveFileExW(temp.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
                    throw std::runtime_error("無法完成 WAV 匯出，請檢查儲存位置。");
            } catch (...) {
                std::error_code error;
                fs::remove(temp, error);
                throw;
            }
        });
        status = L"正在輸出 WAV…";
        invalidate();
    }

    void transport() {
        if (player.playing()) {
            player.pause();
            playhead = player.position();
        } else if (player.paused()) {
            player.resume();
        } else if (sourceMode) {
            if (auto* media = session.asset(songId)) {
                if (playhead >= media->audio.duration() - .001) playhead = 0;
                const auto* song = session.source(songId);
                const bool stemmed = isWindowsPro && song && has(*song, "wholeSongStemParts") &&
                    stemMask(song->at("wholeSongStemParts")) != allStemParts;
                const bool sourceFX = song && (session.hasSourceClipEffects(*song) ||
                    (isWindowsPro && has(*song, "windowsSourceVST")));
                if (stemmed || sourceFX) {
                    if (mix) player.start(*mix, playhead);
                    else if (!pending.valid()) {
                        playWhenReady = true; pendingRevision = renderRevision;
                        pending = std::async(std::launch::async, [project = session, id = songId] {
                            return project.renderSource(id);
                        });
                    } else playWhenReady = !playWhenReady;
                } else player.start(media->audio, playhead);
            }
        } else if (mix) {
            if (playhead >= mix->duration() - .001) playhead = 0;
            player.start(*mix, playhead);
        } else if (pending.valid()) {
            playWhenReady = !playWhenReady;
        } else if (session.duration() > 0) {
            playWhenReady = true;
            pendingRevision = renderRevision;
            pending = std::async(std::launch::async, [project = session] { return project.mix(); });
        }
        status = player.playing() ? L"播放中" : playWhenReady && pending.valid() ? L"正在準備多軌播放…" : L"已暫停";
        for (const auto& button : buttons)
            if (button.first == Play) InvalidateRect(button.second, nullptr, FALSE);
        invalidate();
    }

    void tick() {
        if (writingAudio.valid() && writingAudio.wait_for(std::chrono::seconds(0)) == std::future_status::ready) {
            writingAudio.get();
            status = L"已輸出 WAV  •  " + writingPath.filename().wstring();
            invalidate();
        }
#ifdef BEATBLOCKS_WINDOWS_PRO
        pollStems();
#endif
        if (pending.valid() && pending.wait_for(std::chrono::seconds(0)) == std::future_status::ready) {
            const bool current = pendingRevision == renderRevision;
            try {
                auto rendered = pending.get();
                if (playWhenReady && current) mix = std::move(rendered);
            } catch (...) {
                if (playWhenReady && current) {
                    playWhenReady = false;
                    throw;
                }
            }
            if (playWhenReady) {
                playWhenReady = false;
                transport();
            }
        }
        const double before = playhead;
        if (player.playing()) playhead = player.position();
        else if (player.duration() > 0 && !player.paused() && before > 0) {
            const auto end = player.duration();
            player.clear();
            playhead = end;
            if (loop) {
                playhead = 0;
                transport();
            } else {
                for (const auto& button : buttons)
                    if (button.first == Play) InvalidateRect(button.second, nullptr, FALSE);
            }
        }
        if (before != playhead) invalidate();
    }

    void setPosition(double time) {
        const double end = sourceMode && session.asset(songId) ? session.asset(songId)->audio.duration() : session.duration();
        playhead = std::clamp(time, 0., std::max(0., end));
        if (player.playing() || player.paused()) player.seek(playhead);
        invalidate();
    }

    void zoom(double factor, double focus, int pointerX) {
        const auto geometry = view();
        const double x = pointerX - geometry.bounds.left - ui::laneHeader;
        scale = std::clamp(scale * factor, 2., 24000.);
        scroll = std::clamp(focus - x / scale, 0., 3600.);
        guide.reset();
        invalidate();
    }

    void fit() {
        const auto geometry = view();
        double end = sourceMode && session.asset(songId) ? session.asset(songId)->audio.duration() : session.duration();
        scale = std::clamp((geometry.bounds.right - geometry.bounds.left - ui::laneHeader - 18) /
                           std::max(1., end), 2., 24000.);
        scroll = 0;
        invalidate();
    }

    bool option() const { return GetKeyState(VK_MENU) < 0; }

    SnapPoint target(const ui::TimelineView& timeline, const Json& clip, double time, double low, double high) const {
        if (!magnet || option()) return {time, false};
        double bpm = timeline.bpm;
        double origin = timeline.firstBeat;
        if (const auto* song = session.source(value(clip, "source"))) {
            bpm = number(*song, "bpm") * rate(clip);
            origin = number(clip, "position") + (number(*song, "firstBeat") - number(clip, "start")) / rate(clip);
        }
        return bb::snap(session, time, 8 / timeline.scale, low, high, value(clip, "id"), bpm, origin, grid);
    }

    std::optional<ui::ClipView> hit(const ui::TimelineView& timeline, POINT point) const {
        if (point.x < timeline.bounds.left + ui::laneHeader || !PtInRect(&timeline.bounds, point)) return {};
        for (auto it = timeline.clips.rbegin(); it != timeline.clips.rend(); ++it) {
            auto rect = ui::clipRect(timeline, *it);
            if (PtInRect(&rect, point)) return *it;
        }
        return {};
    }

    std::optional<SnapPoint> razorCut(const ui::TimelineView& timeline, const Json& clip, double time) const {
        const double start = number(clip, "position") + .020 / rate(clip);
        const double end = finish(clip) - .020 / rate(clip);
        if (start > end) return {};
        auto cut = target(timeline, clip, time, start, end);
        if (cut.time < start || cut.time > end) return {};
        return cut;
    }

    void split(size_t track, size_t index, double time) {
        const auto& clip = session.tracks()[track]["clips"][index];
        const auto sourceTime = number(clip, "start") + (time - number(clip, "position")) * rate(clip);
        if (sourceTime < number(clip, "start") + .020 - 1e-9 || sourceTime > number(clip, "end") - .020 + 1e-9) return;
        Json right = clip;
        right["start"] = sourceTime; right["position"] = time; right["fadeIn"] = 0;
        right["transition"] = 0; right.erase("crossfadeFrom"); right.erase("crossfadeWidth");
        right.erase("analyzedRange");
        selection = uniqueID();
        right["id"] = selection;
        edit();
        auto& clips = session.tracks()[track]["clips"];
        clips[index]["end"] = sourceTime; clips[index]["fadeOut"] = 0;
        for (const char* key : {"outPreset", "outEffectEnabled", "outEffectRoute", "outEffectStrength",
                                "fadeOutBend", "analyzedRange"})
            clips[index].erase(key);
        clips.insert(clips.begin() + static_cast<ptrdiff_t>(index + 1), std::move(right));
        lane = track;
        songId = value(clips[index], "source");
        status = L"已分割片段";
        guide.reset();
        refresh();
    }

    void mouseDown(POINT point, bool twice) {
        SetFocus(window);
        const int row = (point.y - toolbarHeight - 41) / 33;
        if (point.x < sidebarWidth && point.y >= toolbarHeight + 41 && row >= 0 &&
            static_cast<size_t>(row) < session.data["sources"].size()) {
            const auto next = value(session.data["sources"][row], "id");
            if (sourceMode && next != songId) { resetAudio(); playhead = scroll = 0; }
            songId = next;
            if (twice) { resetAudio(); sourceMode = true; playhead = scroll = 0; transport(); }
            refresh();
            return;
        }
        const auto timeline = view();
        if (!PtInRect(&timeline.bounds, point)) return;
        if (point.y < timeline.bounds.top + ui::rulerHeight && point.x >= timeline.bounds.left + ui::laneHeader) {
            setPosition(ui::timeAt(timeline, point.x));
            return;
        }
        if (!sourceMode && point.y >= timeline.bounds.top + ui::rulerHeight) {
            const int localY = point.y - timeline.bounds.top - ui::rulerHeight;
            const auto candidate = static_cast<size_t>(topTrack + localY / ui::laneHeight);
            if (candidate < session.tracks().size()) {
                lane = candidate;
                const int x = point.x - timeline.bounds.left;
                if (x < ui::laneHeader) {
                    if (localY % ui::laneHeight >= 43 && localY % ui::laneHeight <= 65) {
                        if (x >= 14 && x <= 43) command(Mute);
                        if (x >= 49 && x <= 78) command(Solo);
                    }
                    refresh();
                    return;
                }
            }
        }
        const auto found = hit(timeline, point);
        if (!found || sourceMode) {
            if (!sourceMode && !razor) selection.clear();
            if (!razor || sourceMode) setPosition(ui::timeAt(timeline, point.x));
            refresh();
            return;
        }
        auto& clip = session.tracks()[found->track]["clips"][found->index];
        if (razor) {
            if (auto cut = razorCut(timeline, clip, ui::timeAt(timeline, point.x)))
                split(found->track, found->index, cut->time);
            return;
        }
        selection = value(clip, "id"); songId = value(clip, "source");
        lane = found->track;
        originalClip = clip;
        dragOrigin = point;
        wasDragged = false;
        drag = Drag::Move;
        const auto rect = ui::clipRect(timeline, *found);
        if (rect.right - rect.left > 18) {
            if (point.x - rect.left <= 8) drag = point.y - rect.top < 18 ? Drag::FadeIn : Drag::TrimIn;
            if (rect.right - point.x <= 8) drag = point.y - rect.top < 18 ? Drag::FadeOut : Drag::TrimOut;
        }
        SetCapture(window);
        refresh();
    }

    void mouseMove(POINT point) {
        if (drag == Drag::None) {
            std::optional<SnapPoint> next;
            if (razor && !sourceMode) {
                const auto timeline = view();
                if (auto found = hit(timeline, point)) next = razorCut(
                    timeline, session.tracks()[found->track]["clips"][found->index], ui::timeAt(timeline, point.x));
            }
            if (next.has_value() != guide.has_value() ||
                (next && guide && (next->time != guide->time || next->snapped != guide->snapped))) {
                guide = next;
                invalidate();
            }
            TRACKMOUSEEVENT watch{sizeof(watch), TME_LEAVE, window, 0};
            TrackMouseEvent(&watch);
            SetCursor(LoadCursorW(nullptr, razor && !sourceMode && next ? IDC_CROSS : IDC_ARROW));
            return;
        }
        auto* clip = selected();
        if (!clip || (!wasDragged && std::abs(point.x - dragOrigin.x) < 3 &&
                       std::abs(point.y - dragOrigin.y) < 3)) return;
        if (!wasDragged) { edit(); wasDragged = true; }
        const auto timeline = view();
        const double delta = (point.x - dragOrigin.x) / scale;
        const double start = number(originalClip, "position");
        const double end = finish(originalClip), speed = rate(originalClip);
        const double mediaStart = number(originalClip, "start");
        const auto* asset = session.asset(value(originalClip, "source"));
        guide.reset();
        if (!asset) return;
        if (drag == Drag::Move) {
            const double maximum = std::max(0., 3600 - length(originalClip));
            auto cut = target(timeline, originalClip, std::clamp(start + delta, 0., maximum), 0., maximum);
            (*clip)["position"] = cut.time;
            if (cut.snapped) guide = cut;
        } else if (drag == Drag::TrimIn) {
            const double lower = std::max(0., start - mediaStart / speed);
            const double upper = std::max(lower, end - .020 / speed);
            auto cut = target(timeline, originalClip, std::clamp(start + delta, lower, upper), lower, upper);
            (*clip)["position"] = cut.time;
            (*clip)["start"] = std::max(0., mediaStart + (cut.time - start) * speed);
            if (cut.snapped) guide = cut;
        } else if (drag == Drag::TrimOut) {
            const double high = std::min(3600., start + (asset->audio.duration() - mediaStart) / speed);
            const double low = std::min(high, start + .020 / speed);
            auto cut = target(timeline, originalClip, std::clamp(end + delta, low, high), low, high);
            (*clip)["end"] = std::min(asset->audio.duration(), mediaStart + (cut.time - start) * speed);
            if (cut.snapped) guide = cut;
        } else {
            const bool leading = drag == Drag::FadeIn;
            const auto field = leading ? "fadeIn" : "fadeOut";
            (*clip)[field] = std::clamp(number(originalClip, field) + (leading ? delta : -delta), 0., length(*clip));
        }
        for (const auto* field : {"fadeIn", "fadeOut"}) (*clip)[field] = std::clamp(number(*clip, field), 0., length(*clip));
        invalidate();
    }

    void mouseUp(POINT point) {
        if (drag == Drag::None) return;
        if (wasDragged && drag == Drag::Move) {
            const auto timeline = view();
            const int y = point.y - timeline.bounds.top - ui::rulerHeight;
            const auto dest = static_cast<size_t>(topTrack + std::max(0, y) / ui::laneHeight);
            if (y >= 0 && point.y < timeline.bounds.bottom && dest < session.tracks().size() && dest != lane) {
                auto& clips = session.tracks()[lane]["clips"];
                auto item = std::find_if(clips.begin(), clips.end(), [&](const Json& clip) {
                    return value(clip, "id") == selection;
                });
                if (item != clips.end()) {
                    auto moving = std::move(*item);
                    clips.erase(item);
                    session.tracks()[dest]["clips"].push_back(std::move(moving));
                    lane = dest;
                }
            }
        }
        drag = Drag::None;
        guide.reset();
        if (GetCapture() == window) ReleaseCapture();
        refresh();
    }

    std::optional<double> input(size_t index) const {
        if (!IsWindowEnabled(controls[index])) return {};
        wchar_t contents[40]{};
        GetWindowTextW(controls[index], contents, 40);
        if (!contents[0]) return {};
        wchar_t* end{};
        const double value = std::wcstod(contents, &end);
        if (!end || end == contents || *end || !std::isfinite(value)) throw std::runtime_error("請輸入有效數字。");
        return value;
    }

    void applyMainOut(std::optional<bool> enabled = {}) {
        const auto before = session.proMastering();
        auto settings = before;
        settings.enabled = enabled.value_or(before.enabled);
        settings.width = std::clamp(input(0).value_or(before.width * 100) / 100, 0., 2.);
        settings.thresholdDB = std::clamp(input(1).value_or(before.thresholdDB), -60., 0.);
        settings.ratio = std::clamp(input(2).value_or(before.ratio), 1., 20.);
        settings.ceilingDB = std::clamp(input(3).value_or(before.ceilingDB), -24., 0.);
        settings.lowDB = std::clamp(input(4).value_or(before.lowDB), -12., 12.);
        settings.highDB = std::clamp(input(5).value_or(before.highDB), -12., 12.);
        const double previousVolume = number(session.data, "masterVolume", 1);
        const double volume = std::clamp(input(6).value_or(previousVolume * 100) / 100, 0., 1.5);
        if (settings.enabled != before.enabled || settings.width != before.width || settings.thresholdDB != before.thresholdDB ||
            settings.ratio != before.ratio || settings.ceilingDB != before.ceilingDB || settings.lowDB != before.lowDB ||
            settings.highDB != before.highDB || volume != previousVolume) {
            const bool resume = !sourceMode && (player.playing() || playWhenReady);
            if (resume && player.playing()) playhead = player.position();
            edit();
            session.setProMastering(settings);
            session.data["masterVolume"] = volume;
            if (resume) transport();
        }
        status = settings.enabled ? L"已套用 Main Out 調音" : L"已套用 Main Out 參數 · 調音旁通";
        refresh();
    }

    void apply() {
        if constexpr (isWindowsPro) {
            if (masteringPanel) {
                applyMainOut();
                return;
            }
        }
        std::vector<std::optional<double>> changes;
        for (size_t i = 0; i < controls.size(); ++i) changes.push_back(input(i));
        auto* clip = selected();
        edit();
        const auto sourceId = !sourceMode && clip ? value(*clip, "source") : songId;
        for (auto& song : session.data["sources"]) {
            if (value(song, "id") != sourceId) continue;
            if (changes[0]) song["bpm"] = std::clamp(*changes[0], 20., 400.);
            if (changes[1]) song["firstBeat"] = std::clamp(*changes[1], 0., number(song, "duration"));
        }
        if (clip && !sourceMode) {
            if (changes[4]) (*clip)["gainDB"] = std::clamp(*changes[4], -60., 18.);
            if (changes[5] && std::abs(*changes[5] / 100. - rate(*clip)) > 1e-8) {
                const double minimum = std::min(2., (number(*clip, "end") - number(*clip, "start")) /
                    std::max(1., 3600. - number(*clip, "position")));
                (*clip)["rate"] = std::clamp(*changes[5] / 100., std::max(.5, minimum), 2.);
                (*clip)["preservePitch"] = false;
            }
            if (changes[2]) (*clip)["fadeIn"] = std::clamp(*changes[2], 0., length(*clip));
            if (changes[3]) (*clip)["fadeOut"] = std::clamp(*changes[3], 0., length(*clip));
        }
        if (changes[6]) session.tracks()[lane]["volume"] = std::clamp(*changes[6] / 100, 0., 1.5);
        if (changes[7]) session.data["masterVolume"] = std::clamp(*changes[7] / 100, 0., 1.5);
        status = L"已套用";
        refresh();
    }

    Json* audioTarget(const std::string& sourceID, const std::string& clipID) {
        if (clipID.empty()) return session.mutableSource(sourceID);
        for (auto& track : session.tracks())
            for (auto& clip : track["clips"])
                if (value(clip, "id") == clipID && value(clip, "source") == sourceID) return &clip;
        return nullptr;
    }

    void checkRoutes(size_t first, unsigned mask) {
        for (size_t i = 0; i < 4; ++i)
            SendMessageW(routeFields[first + i], BM_SETCHECK, mask & (1u << i) ? BST_CHECKED : BST_UNCHECKED, 0);
    }

    unsigned readRoute(size_t first) const {
        unsigned mask = 0;
        for (size_t i = 0; i < 4; ++i)
            if (SendMessageW(routeFields[first + i], BM_GETCHECK, 0, 0) == BST_CHECKED) mask |= 1u << i;
        return mask;
    }

    void showAudioOptions() {
        const auto* clip = sourceMode ? nullptr : selected();
        const auto* song = session.source(clip ? value(*clip, "source") : songId);
        const Json empty = Json::object();
        const auto& editor = clip ? *clip : song && has(*song, "windowsSourceFX")
            ? song->at("windowsSourceFX") : empty;
        if (audioPanel == StemPanel) {
            const bool overridden = clip && has(*clip, "stemSelection");
            const auto mask = overridden ? stemMask(clip->at("stemSelection")) :
                song && has(*song, "wholeSongStemParts") ? stemMask(song->at("wholeSongStemParts")) : allStemParts;
            checkRoutes(0, mask);
            return;
        }
        const auto& fx = has(editor, "continuousFX") ? editor.at("continuousFX") : empty;
        const auto find = [](const auto& values, const std::string& name, int fallback) {
            const auto item = std::find_if(values.begin(), values.end(), [&](const auto candidate) { return name == candidate; });
            return item == values.end() ? fallback : static_cast<int>(std::distance(values.begin(), item));
        };
        const bool allowed = song && (isWindowsPro || sourceMode || clip);
        SendMessageW(effectMenus[0], CB_SETCURSEL, find(clipfx::presets, value(fx, "preset"), 0), 0);
        SendMessageW(effectMenus[2], CB_SETCURSEL, find(clipfx::divisions, value(fx, "division"), 1), 0);
        SendMessageW(effectEnabled, BM_SETCHECK, flag(fx, "enabled") ? BST_CHECKED : BST_UNCHECKED, 0);
        for (auto field : {effectEnabled, effectMenus[0], effectMenus[2]}) EnableWindow(field, allowed);
        const std::array amounts{number(fx, "strength", .55), number(fx, "wet", .35), number(editor, "outEffectStrength", 1)};
        for (size_t i = 0; i < (isWindowsPro ? 3u : 2u); ++i) {
            SetWindowTextW(controls[i], formatted(100 * amounts[i], 0).c_str());
            EnableWindow(controls[i], allowed);
            ShowWindow(controls[i], SW_SHOWNA);
        }
        if constexpr (isWindowsPro) {
            SendMessageW(effectMenus[1], CB_SETCURSEL, flag(editor, "outEffectEnabled", true) ?
                1 + find(clipfx::outPresets, value(editor, "outPreset"), -1) : 0, 0);
            SendMessageW(effectMenus[3], CB_SETCURSEL, find(clipfx::divisions, value(editor, "outBeatDivision"), 0), 0);
            checkRoutes(0, continuousEffectRoute(fx));
            checkRoutes(4, has(editor, "outEffectRoute") ? stemMask(editor.at("outEffectRoute")) : allStemParts);
        }
    }

#ifdef BEATBLOCKS_WINDOWS_PRO
    void separateStems(const std::string& sourceID, std::function<void()> commit) {
        if (session.stemBank(sourceID)) { commit(); return; }
        if (pendingStems.valid()) return;
        StemEngine engine;
        if (!engine.available()) throw std::runtime_error("找不到離線 Stem 引擎或模型，請解壓完整安裝包後再試。");
        const auto media = session.assets.at(sourceID);
        auto progress = std::make_shared<StemWork>();
        stemWork = progress;
        separating = sourceID;
        separatingAsset = media;
        afterStems = std::move(commit);
        lastStemPercentage = -1;
        pendingStems = std::async(std::launch::async, [engine, media, progress] {
            return engine.separate(media->audio, [progress](const StemProgress& event) {
                const int percentage = event.stage == StemStage::starting ? 0 : event.stage == StemStage::receiving
                    ? 92 + static_cast<int>(event.fraction * 7) : 1 + static_cast<int>(event.fraction * 90);
                progress->percentage = percentage;
                return !progress->cancelled;
            });
        });
        status = L"正在啟動離線 Stem 引擎…";
        updateInspectorButtons();
    }

    void pollStems() {
        if (!pendingStems.valid()) return;
        if (pendingStems.wait_for(std::chrono::seconds(0)) != std::future_status::ready) {
            const auto percentage = stemWork->percentage.load();
            if (percentage != lastStemPercentage && !stemWork->cancelled) {
                lastStemPercentage = percentage;
                status = L"正在分離 Stem  " + std::to_wstring(percentage) + L"%";
                invalidate();
            }
            return;
        }
        const bool cancelled = stemWork->cancelled;
        auto commit = std::move(afterStems);
        auto id = std::move(separating);
        auto asset = std::move(separatingAsset);
        stemWork.reset();
        try {
            auto bank = pendingStems.get();
            const auto current = session.assets.find(id);
            if (!cancelled && current != session.assets.end() && current->second == asset && session.source(id)) {
                session.stems[id] = std::make_shared<StemBank>(std::move(bank));
                session.pendingStemFiles.insert(id);
                commit();
                return;
            }
        } catch (...) {
            if (!cancelled) {
                status = L"Stem 分離失敗";
                updateInspectorButtons();
                throw;
            }
        }
        status = L"已取消 Stem 分離";
        updateInspectorButtons();
    }

    void changeStem(bool restore) {
        const auto* selectedClip = sourceMode ? nullptr : selected();
        const auto id = selectedClip ? value(*selectedClip, "source") : songId;
        const auto clipID = selectedClip ? value(*selectedClip, "id") : std::string{};
        if (!session.source(id)) return;
        const auto mask = restore ? allStemParts : readRoute(0);
        auto commit = [this, id, clipID, mask] {
            auto* target = audioTarget(id, clipID);
            if (!target) return;
            edit();
            if (clipID.empty()) {
                if (mask == allStemParts) target->erase("wholeSongStemParts");
                else (*target)["wholeSongStemParts"] = stemNames(mask);
            } else if (mask == allStemParts && !has(*session.source(id), "wholeSongStemParts")) {
                target->erase("stemSelection");
            } else (*target)["stemSelection"] = stemNames(mask);
            status = mask == allStemParts ? L"已還原原音" : L"已套用 Stem 聲部";
            refresh();
        };
        if (mask == allStemParts || mask == 0) commit();
        else separateStems(id, std::move(commit));
    }
#endif

    void changeClipEffects() {
        const auto* current = sourceMode ? nullptr : selected();
        if (!current && !sourceMode) {
            status = L"請先選取要套用效果的片段";
            invalidate();
            return;
        }
        const auto id = current ? value(*current, "source") : songId;
        const auto clipID = current ? value(*current, "id") : std::string{};
        if (!session.source(id)) return;
        const auto option = [&](size_t menu) { return std::max<LRESULT>(0, SendMessageW(effectMenus[menu], CB_GETCURSEL, 0, 0)); };
        const auto readAmount = [&](size_t index) {
            wchar_t text[32]{};
            GetWindowTextW(controls[index], text, 32);
            wchar_t* end = nullptr;
            const auto amount = std::wcstod(text, &end);
            if (end == text || *end || !std::isfinite(amount) || amount < 0 || amount > 100)
                throw std::runtime_error("效果強度與 D/W 請輸入 0 至 100。");
            return amount / 100;
        };
        const bool enabled = SendMessageW(effectEnabled, BM_GETCHECK, 0, 0) == BST_CHECKED;
        Json settings{
            {"continuousFX", {{"enabled", enabled}, {"preset", clipfx::presets.at(option(0))},
                {"division", clipfx::divisions.at(option(2))}, {"strength", readAmount(0)}, {"wet", readAmount(1)}}}
        };
        auto commit = [this, id, clipID](const Json& changed) {
            auto* target = audioTarget(id, clipID);
            if (!target) return;
            edit();
            Json& editor = clipID.empty() ? (*target)["windowsSourceFX"] : *target;
            if constexpr (isWindowsPro) {
                if (clipID.empty()) editor = changed;
                else {
                    for (const auto key : {"outPreset", "outBeatDivision", "outEffectRoute", "outEffectEnabled", "outEffectStrength"})
                        editor.erase(key);
                    editor.update(changed);
                }
            } else {
                if (!editor.is_object()) editor = Json::object();
                auto& effect = editor["continuousFX"];
                if (!effect.is_object()) effect = Json::object();
                effect.update(changed.at("continuousFX"));
            }
            status = isWindowsPro ? L"已套用效果" : L"已套用持續效果設定";
            refresh();
        };
#ifdef BEATBLOCKS_WINDOWS_PRO
        const auto continuousRoute = readRoute(0);
        const auto outRoute = readRoute(4);
        const auto out = option(1);
        if (continuousRoute != allStemParts) settings["continuousFX"]["route"] = stemNames(continuousRoute);
        if (out) {
            settings["outPreset"] = clipfx::outPresets.at(out - 1);
            settings["outBeatDivision"] = clipfx::divisions.at(option(3));
            if (outRoute != allStemParts) settings["outEffectRoute"] = stemNames(outRoute);
            settings["outEffectStrength"] = readAmount(2);
        }
        if ((enabled && continuousRoute != 0 && continuousRoute != allStemParts) ||
            (out && outRoute != 0 && outRoute != allStemParts)) {
            separateStems(id, [commit = std::move(commit), settings = std::move(settings)] { commit(settings); });
            return;
        }
#endif
        commit(settings);
    }

#ifdef BEATBLOCKS_WINDOWS_PRO
    void changeVST() {
        auto* target = sourceMode ? session.mutableSource(songId) : &session.tracks()[lane];
        if (!target) return;
        const auto key = sourceMode ? "windowsSourceVST" : "effect";
        resetAudio();
        const auto current = has(*target, key) ? vst3::effectFromJson(target->at(key)) : std::nullopt;
        auto result = vst3::chooseEffect(window, current, sourceMode ? L"單曲 FX / VST" : wide(value(*target, "name")));
        if (!result) return;
        edit();
        if (result->effect) (*target)[key] = vst3::effectToJson(*result->effect);
        else target->erase(key);
        status = result->effect ? L"已套用 VST3 設定" : L"已移除 VST3";
        refresh();
    }

#endif

    void arrange() {
#ifdef BEATBLOCKS_WINDOWS_PRO
        resetAudio();
        auto result = showArrangement(window, session, sourceMode ? nullptr : selected(), songId, playhead, uniqueID);
        if (!result) return;
        const auto existing = session.data.find("arrangement");
        const auto count = result->addedTracks.size();
        if (!count && existing != session.data.end() && *existing == result->project) return;
        if (session.tracks().size() + count > 128) throw std::runtime_error("送出後會超過 128 條音軌。");
        edit();
        session.data["arrangement"] = std::move(result->project);
        if (count) {
            lane = session.tracks().size();
            const auto& first = result->addedTracks.front().at("clips").front();
            selection = value(first, "id");
            songId = value(first, "source");
            for (auto& track : result->addedTracks) session.tracks().push_back(std::move(track));
            if (result->endMarker) {
                auto& markers = session.data["markers"];
                if (!markers.is_array()) markers = Json::array();
                const auto exists = std::any_of(markers.begin(), markers.end(), [&](const auto& marker) {
                    return std::abs(number(marker, "time") - *result->endMarker) < .001;
                });
                if (!exists) {
                    markers.push_back({{"id", uniqueID()}, {"time", *result->endMarker}, {"title", "編排結尾"}});
                    std::stable_sort(markers.begin(), markers.end(), [](const auto& left, const auto& right) {
                        return number(left, "time") < number(right, "time");
                    });
                }
            }
            sourceMode = false;
            audioPanel = 0;
            layout();
            playhead = result->insertion;
            topTrack = static_cast<int>(lane);
            status = L"已將編曲送到多軌";
        } else status = L"已儲存編曲到 Session";
        refresh();
#endif
    }

    void command(int id) {
        switch (id) {
        case New: if (confirmClose()) fresh(); break;
        case Open: open(); break;
        case Import: {
            const auto path = dialog(window, L"可播放音檔\0*.wav;*.mp3;*.m4a;*.aac;*.flac;*.aif;*.aiff;*.wma\0所有檔案\0*.*\0");
            if (!path.empty()) importFile(path, lane, session.duration());
            break;
        }
#ifdef BEATBLOCKS_WINDOWS_PRO
        case StemPanel:
#endif
        case ClipFXPanel:
            audioPanel = audioPanel == id ? 0 : id;
            masteringPanel = false;
            layout();
            break;
#ifdef BEATBLOCKS_WINDOWS_PRO
        case RestoreStem: if (!stemWork) changeStem(true); break;
        case VSTPanel: changeVST(); break;
#endif
        case Arrangement: arrange(); break;
        case Serato:
#ifdef BEATBLOCKS_WINDOWS_PRO
            resetAudio();
            if (const auto song = serato::showSerato(window))
                importFile(song->file, lane, sourceMode ? session.duration() : playhead, song->bpm);
#endif
            break;
        case Save: save(false); break;
        case SaveAs: save(true); break;
        case Export: output(); break;
        case Quit: PostMessageW(window, WM_CLOSE, 0, 0); break;
        case Undo: history(false); break;
        case Redo: history(true); break;
        case Copy: if (auto* clip = selected()) clipboard = *clip; break;
        case Paste:
            if (clipboard.is_object() && session.source(value(clipboard, "source")) && playhead + length(clipboard) <= 3600) {
                edit();
                auto copy = clipboard;
                selection = uniqueID(); copy["id"] = selection; copy["position"] = playhead;
                copy.erase("crossfadeFrom");
                session.tracks()[lane]["clips"].push_back(std::move(copy));
                songId = value(clipboard, "source");
            }
            break;
        case Remove:
            if (selected() && !sourceMode) {
                edit();
                for (auto& track : session.tracks()) {
                    auto& clips = track["clips"];
                    const auto found = std::find_if(clips.begin(), clips.end(), [&](const Json& clip) {
                        return value(clip, "id") == selection;
                    });
                    if (found != clips.end()) { clips.erase(found); break; }
                }
                selection.clear(); guide.reset();
            }
            break;
        case Pointer: razor = false; guide.reset(); break;
        case Razor: razor = true; guide.reset(); break;
        case Magnet: magnet = !magnet; guide.reset(); break;
        case BeatGrid: grid = !grid; guide.reset(); break;
        case SetBeatOrigin:
            if (!sourceMode) {
                if (auto* clip = selected()) {
                    const double now = player.playing() ? player.position() : playhead;
                    const double anchor = number(*clip, "start") + (now - number(*clip, "position")) * rate(*clip);
                    if (std::isfinite(anchor)) {
                        edit(false);
                        (*clip)["beatGridOriginSourceTime"] = anchor;
                        guide.reset();
                        status = L"已設定所選方塊的拍格起點";
                    }
                }
            }
            break;
        case Play: transport(); return;
        case Stop: resetAudio(); playhead = 0; status = L"已停止"; break;
        case Loop: loop = !loop; break;
        case ZoomIn: case ZoomOut: {
            const auto timeline = view();
            const int x = ui::xFor(timeline, playhead);
            const int anchor = x >= timeline.bounds.left + ui::laneHeader && x < timeline.bounds.right ?
                x : (timeline.bounds.left + ui::laneHeader + timeline.bounds.right) / 2;
            zoom(id == ZoomIn ? 1.35 : 1 / 1.35, ui::timeAt(timeline, anchor), anchor);
            return;
        }
        case Fit: fit(); return;
        case AddTrack:
            if (session.tracks().size() < 128) {
                edit();
                lane = session.tracks().size();
                session.tracks().push_back(newTrack(uniqueID(), "音軌 " + std::to_string(lane + 1)));
                const auto geometry = view();
                const int visible = std::max(1L, (geometry.bounds.bottom - geometry.bounds.top - ui::rulerHeight) / ui::laneHeight);
                topTrack = std::max(0, static_cast<int>(lane) - visible + 1);
            }
            break;
        case SourceMode: case MultiMode:
            if (sourceMode != (id == SourceMode)) {
                resetAudio(); sourceMode = id == SourceMode;
                playhead = scroll = 0; guide.reset(); fit();
            }
            break;
        case Apply:
#ifdef BEATBLOCKS_WINDOWS_PRO
            if (stemWork && audioPanel) {
                stemWork->cancelled = true;
                status = L"正在取消 Stem 分離…";
                invalidate();
            } else if (audioPanel == StemPanel) changeStem(false);
            else
#endif
            if (audioPanel == ClipFXPanel) changeClipEffects();
            else apply();
            break;
        case MainOut:
            if constexpr (isWindowsPro) {
                masteringPanel = !masteringPanel;
                audioPanel = 0;
                layout();
            }
            break;
        case MainOutBypass:
            if constexpr (isWindowsPro) {
                if (masteringPanel) applyMainOut(!session.proMastering().enabled);
            }
            return;
        case Mute: case Solo:
            if (lane < session.tracks().size()) {
                edit();
                auto& track = session.tracks()[lane];
                const char* field = id == Mute ? "muted" : "solo";
                track[field] = !flag(track, field);
            }
            break;
        case About: {
            const auto about = std::wstring(productName) + L"\n" + appVersion +
                L"\n製作人 DJ Soung\n\nR 切刀   V 指標   S 磁鐵\n空白鍵 播放／暫停   L 循環\nAlt 暫停吸附   滾輪縮放\nShift+滾輪 捲動音軌   Ctrl+滾輪 左右平移";
            MessageBoxW(window, about.c_str(), L"關於 BeatBlocks Studio", MB_OK | MB_ICONINFORMATION);
            break;
        }
        }
        refresh();
    }

    void wheel(WPARAM keys, POINT point) {
        ScreenToClient(window, &point);
        const auto timeline = view();
        if (!PtInRect(&timeline.bounds, point)) return;
        const double steps = GET_WHEEL_DELTA_WPARAM(keys) / 120.;
        if (!sourceMode && (GET_KEYSTATE_WPARAM(keys) & MK_SHIFT)) {
            topTrack = std::clamp(topTrack - static_cast<int>(steps), 0, static_cast<int>(session.tracks().size()) - 1);
        } else if (GET_KEYSTATE_WPARAM(keys) & MK_CONTROL) {
            scroll = std::clamp(scroll - steps * 100 / scale, 0., 3600.);
        } else {
            const int anchor = std::max<int>(timeline.bounds.left + ui::laneHeader, point.x);
            zoom(std::pow(1.25, steps), ui::timeAt(timeline, anchor), anchor);
        }
        guide.reset();
        invalidate();
    }
};

HMENU mainMenu() {
    HMENU menu = CreateMenu();
    auto submenu = [&](const wchar_t* label, const std::vector<std::pair<int, const wchar_t*>>& commands) {
        HMENU items = CreatePopupMenu();
        for (const auto& item : commands) AppendMenuW(items, MF_STRING, item.first, item.second);
        AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(items), label);
    };
    submenu(L"檔案", {{New,L"新增 Session\tCtrl+N"}, {Open,L"開啟 Session…\tCtrl+O"},
        {Import,L"匯入音檔…\tCtrl+I"}, {Save,L"儲存\tCtrl+S"}, {SaveAs,L"另存…\tCtrl+Shift+S"},
        {Export,L"輸出 WAV…"}, {Quit,L"關閉"}});
    submenu(L"編輯", {{Undo,L"復原\tCtrl+Z"}, {Redo,L"重做\tCtrl+Y"}, {Copy,L"複製片段\tCtrl+C"},
        {Paste,L"貼到播放頭\tCtrl+V"}, {Remove,L"刪除片段\tDelete"}});
    if constexpr (isWindowsPro) {
        submenu(L"製作", {{Arrangement, L"編曲與取樣 Pad"}, {Serato, L"Serato 歌單"},
            {ClipFXPanel, L"持續效果與片尾效果"}, {MainOut, L"Main Out 調音"}});
        submenu(L"音訊", {{StemPanel, L"Stem 分離"}, {VSTPanel, L"FX / VST3"}});
    } else submenu(L"音訊", {{ClipFXPanel, L"持續效果"}});
    submenu(L"說明", {{About,L"關於與快捷鍵"}});
    return menu;
}

int keyboard(WPARAM key) {
    if (GetKeyState(VK_CONTROL) < 0) {
        switch (key) {
        case 'N': return New; case 'O': return Open; case 'I': return Import;
        case 'S': return GetKeyState(VK_SHIFT) < 0 ? SaveAs : Save;
        case 'Z': return GetKeyState(VK_SHIFT) < 0 ? Redo : Undo; case 'Y': return Redo;
        case 'C': return Copy; case 'V': return Paste;
        }
        return 0;
    }
    switch (key) {
    case 'R': return Razor; case 'V': return Pointer; case 'S': return Magnet; case 'L': return Loop;
    case VK_SPACE: return Play; case VK_DELETE: return Remove;
    case VK_OEM_PLUS: case VK_ADD: return ZoomIn; case VK_OEM_MINUS: case VK_SUBTRACT: return ZoomOut;
    }
    return 0;
}

LRESULT CALLBACK dispatch(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
    if (message == WM_NCCREATE) {
        auto* app = static_cast<App*>(reinterpret_cast<CREATESTRUCTW*>(lparam)->lpCreateParams);
        app->window = hwnd;
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(app));
    }
    auto* app = reinterpret_cast<App*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (!app) return DefWindowProcW(hwnd, message, wparam, lparam);
    POINT point{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
    try {
        switch (message) {
        case WM_CREATE: app->create(); return 0;
        case WM_SIZE: if (wparam != SIZE_MINIMIZED) app->layout(); return 0;
        case WM_GETMINMAXINFO: {
            auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
            RECT client{0, 0, 1024, toolbarHeight + 421 + 28 + footerHeight + 4};
            AdjustWindowRectEx(&client, WS_OVERLAPPEDWINDOW, TRUE, 0);
            limits->ptMinTrackSize = {client.right - client.left, client.bottom - client.top};
            return 0;
        }
        case WM_CTLCOLOREDIT: case WM_CTLCOLORSTATIC: {
            auto dc = reinterpret_cast<HDC>(wparam);
            SetTextColor(dc, textColor); SetBkColor(dc, RGB(41, 48, 55));
            return reinterpret_cast<LRESULT>(app->editBackground);
        }
        case WM_DRAWITEM: app->drawButton(*reinterpret_cast<const DRAWITEMSTRUCT*>(lparam)); return TRUE;
        case WM_ERASEBKGND: return 1;
        case WM_PAINT: app->paint(); return 0;
        case WM_TIMER: app->tick(); return 0;
        case WM_COMMAND:
            if (LOWORD(wparam) >= New && LOWORD(wparam) <= SetBeatOrigin) {
                app->command(LOWORD(wparam));
                if (HIWORD(wparam) == BN_CLICKED && reinterpret_cast<HWND>(lparam) == GetFocus()) SetFocus(hwnd);
            }
            return 0;
        case WM_LBUTTONDOWN: case WM_LBUTTONDBLCLK: app->mouseDown(point, message == WM_LBUTTONDBLCLK); return 0;
        case WM_LBUTTONUP: app->mouseUp(point); return 0;
        case WM_MOUSEMOVE: app->mouseMove(point); return 0;
        case WM_MOUSELEAVE: if (app->drag == Drag::None) { app->guide.reset(); app->invalidate(); } return 0;
        case WM_CAPTURECHANGED: app->drag = Drag::None; app->guide.reset(); app->invalidate(); return 0;
        case WM_MOUSEWHEEL: app->wheel(wparam, point); return 0;
        case WM_SYSKEYDOWN: case WM_SYSKEYUP:
            if (wparam == VK_MENU && (app->razor || app->drag != Drag::None)) {
                POINT cursor{};
                GetCursorPos(&cursor); ScreenToClient(hwnd, &cursor);
                app->mouseMove(cursor);
                return 0;
            }
            break;
        case WM_DROPFILES: {
            auto handle = reinterpret_cast<HDROP>(wparam);
            POINT placement{};
            DragQueryPoint(handle, &placement);
            std::vector<fs::path> dropped;
            const auto count = DragQueryFileW(handle, 0xFFFFFFFF, nullptr, 0);
            for (UINT i = 0; i < count; ++i) {
                const auto size = DragQueryFileW(handle, i, nullptr, 0);
                std::vector<wchar_t> path(size + 1);
                if (DragQueryFileW(handle, i, path.data(), size + 1)) dropped.emplace_back(path.data());
            }
            DragFinish(handle);
            auto timeline = app->view();
            double time = app->session.duration();
            size_t track = app->lane;
            if (!app->sourceMode && placement.y >= timeline.bounds.top + ui::rulerHeight &&
                placement.x >= timeline.bounds.left + ui::laneHeader && PtInRect(&timeline.bounds, placement)) {
                track = std::min(app->session.tracks().size() - 1, static_cast<size_t>(app->topTrack +
                    (placement.y - timeline.bounds.top - ui::rulerHeight) / ui::laneHeight));
                time = std::max(0., ui::timeAt(timeline, placement.x));
            }
            for (const auto& path : dropped) {
                app->importFile(path, track, time);
                if (const auto* clip = app->selected()) time = finish(*clip);
            }
            return 0;
        }
        case WM_CLOSE: if (app->confirmClose()) DestroyWindow(hwnd); return 0;
        case WM_DESTROY: KillTimer(hwnd, 1); app->player.clear(); PostQuitMessage(0); return 0;
        }
    } catch (const std::exception& error) {
        MessageBoxW(hwnd, wide(error.what()).c_str(), L"BeatBlocks Studio", MB_ICONERROR | MB_OK);
        return message == WM_CREATE ? -1 : 0;
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

bool smoke(App& app, const fs::path& wav, const fs::path& report) {
    std::ofstream log(report);
    try {
        auto check = [](bool condition, const char* message) {
            if (!condition) throw std::runtime_error(message);
        };
        app.importFile(wav, 0, 0);
        app.importFile(wav, 1, 1.25);
        const auto originalDuration = app.session.duration();
        app.command(Fit);
        const auto geometry = app.view();
        check(geometry.clips.size() == 2 && !geometry.clips[0].waveform->empty(), "Waveform missing");
        const int x = ui::xFor(geometry, 1.25) + 3;
        const LONG y = geometry.bounds.top + ui::rulerHeight + 44;
        app.playhead = .75;
        app.command(Razor);
        app.mouseMove({x,y});
        check(app.guide && app.guide->snapped && std::abs(app.guide->time - 1.25) < 1e-7, "Cross-track cut guide did not snap");
        app.mouseDown({x,y}, false);
        check(app.session.tracks()[0]["clips"].size() == 2 && app.playhead == .75 &&
              std::abs(finish(app.session.tracks()[0]["clips"][0]) - 1.25) < 1e-7, "Cut moved the playhead or missed the guide");
        app.command(Undo);
        check(app.session.tracks()[0]["clips"].size() == 1, "Undo failed");
        app.command(Redo);
        check(app.session.tracks()[0]["clips"].size() == 2, "Redo failed");
        app.command(Pointer);
        app.command(ZoomIn);
        check(app.scale > geometry.scale, "Zoom command failed");
        app.command(Fit);
        const auto fit = app.view();
        const auto clip = fit.clips.front();
        const auto rect = ui::clipRect(fit, clip);
        app.mouseDown({(rect.left + rect.right) / 2, (rect.top + rect.bottom) / 2}, false);
        app.mouseMove({(rect.left + rect.right) / 2 + 20, (rect.top + rect.bottom) / 2});
        app.mouseUp({(rect.left + rect.right) / 2 + 20, (rect.top + rect.bottom) / 2});
        check(number(app.session.tracks()[0]["clips"][0], "position") > 0, "Drag did not move clip");
        app.command(Undo);

        const auto oldGrid = app.view();
        const auto secondID = value(app.session.tracks()[1]["clips"].front(), "id");
        const auto sourceSnapshot = app.session.data.at("sources");
        auto* targetClip = app.selected();
        check(targetClip != nullptr, "No clip selected for beat-grid origin");
        const auto clipSnapshot = *targetClip;
        const auto targetID = value(*targetClip, "id");
        app.playhead = 1.73125;
        app.command(SetBeatOrigin);
        auto modified = *app.selected();
        check(std::abs(app.view().firstBeat - app.playhead) < 1e-7 && app.view().bpm == oldGrid.bpm,
            "Beat origin missed the playhead or changed BPM");
        modified.erase("beatGridOriginSourceTime");
        check(modified == clipSnapshot && app.session.data.at("sources") == sourceSnapshot,
            "Beat origin changed clip audio coordinates or source calibration");
        app.selection = secondID;
        app.refresh();
        app.selection = targetID;
        app.refresh();
        check(std::abs(app.view().firstBeat - 1.73125) < 1e-7, "Beat origin was lost on clip switch");
        app.command(Undo);
        check(!has(*app.selected(), "beatGridOriginSourceTime"), "Beat origin could not be undone");
        app.command(Redo);
        log << "PASS: Independent clip beat-grid origin, exact playhead, selection, undo and redo.\n";

        const auto originalMix = app.session.mix();
        const bool hasMainOutButton = std::any_of(app.buttons.begin(), app.buttons.end(),
            [](const auto& button) { return button.first == MainOut; });
        check(hasMainOutButton == isWindowsPro, "PRO controls do not match the Windows edition");
        check(std::any_of(app.buttons.begin(), app.buttons.end(), [](const auto& button) {
            return button.first == ClipFXPanel;
        }), "The continuous effect control is missing");
        for (const auto command : {StemPanel, VSTPanel}) {
            const bool hasButton = std::any_of(app.buttons.begin(), app.buttons.end(), [command](const auto& item) {
                return item.first == command;
            });
            const bool hasMenuItem = GetMenuState(GetMenu(app.window), command, MF_BYCOMMAND) != UINT(-1);
            check(hasButton == isWindowsPro && hasMenuItem == isWindowsPro,
                "Stem and plug-in controls do not match the Windows edition");
        }
        if constexpr (isWindowsPro) {
            app.command(MainOut);
            check(app.masteringPanel, "Main Out inspector did not open");
            SetWindowTextW(app.controls[0], L"0");
            SetWindowTextW(app.controls[1], L"-18");
            SetWindowTextW(app.controls[2], L"4");
            SetWindowTextW(app.controls[3], L"-10");
            SetWindowTextW(app.controls[4], L"3");
            SetWindowTextW(app.controls[5], L"-2");
            app.command(MainOutBypass);
            const auto settings = app.session.proMastering();
            check(settings.enabled && settings.width == 0 && settings.thresholdDB == -18 && settings.ratio == 4 &&
                settings.ceilingDB == -10 && settings.lowDB == 3 && settings.highDB == -2,
                "Main Out inspector did not apply the typed values");
            check(!app.session.hasUnsupportedMix(), "PRO Main Out was incorrectly marked unsupported");
            app.command(MainOutBypass);
            check(!app.session.proMastering().enabled && app.session.mix().samples == originalMix.samples,
                "PRO Main Out bypass changed the mix");
            app.command(Undo);
            check(app.session.proMastering().enabled, "Undo did not restore PRO Main Out");
        } else {
            app.command(MainOut);
            check(!app.masteringPanel, "Lite opened the PRO Main Out inspector");
            app.session.setProMastering({true, 0, -18, 4, -10, 3, -2});
            check(app.session.hasUnsupportedMix(), "Lite did not flag unsupported PRO Main Out");
            check(app.session.mix().samples == originalMix.samples, "Lite applied unsupported PRO Main Out");
        }

        const auto document = report.parent_path() / "Smoke.beatblocks";
        const auto mixOut = report.parent_path() / "Smoke mix.wav";
        writeSession(app.session, document);
        auto opened = Session::open(document, decodeAudio);
        check(std::abs(opened.duration() - originalDuration) < 1e-7, "Round trip changed timeline length");
        check(opened.tracks()[0]["clips"].front().contains("beatGridOriginSourceTime") ||
              opened.tracks()[0]["clips"].back().contains("beatGridOriginSourceTime"),
              "Round trip lost the clip's beat-grid origin");
        check(opened.data.at("windowsMainOut") == app.session.data.at("windowsMainOut"),
            "Round trip lost Windows PRO Main Out settings");
        auto rendered = opened.mix();
        if constexpr (isWindowsPro) {
            float peak = 0;
            for (float sample : rendered.samples) peak = std::max(peak, std::abs(sample));
            check(peak <= std::pow(10., -10. / 20.) + 1e-7 && rendered.samples != originalMix.samples,
                "PRO Main Out did not process the mix or keep the output ceiling");
            log << "PASS: PRO Main Out controls, safe ceiling, exact bypass, undo and Session round trip.\n";
        } else {
            check(rendered.samples == originalMix.samples && opened.hasUnsupportedMix(),
                "Lite did not preserve and bypass the saved PRO chain");
            log << "PASS: Lite preserves and bypasses PRO Main Out settings and omits PRO controls.\n";
        }
        writeWav(mixOut, rendered);
        const auto readback = decodeAudio(mixOut);
        check(readback.channels == 2 && std::abs(readback.duration() - rendered.duration()) < .002,
              "WAV export readback did not match the mix");
        auto workflow = opened;
        workflow.setProMastering({});
        auto& finalTrack = workflow.tracks()[1];
        auto& finalClip = finalTrack.at("clips").front();
        const auto sourceID = value(finalClip, "source");
        const auto* original = workflow.asset(sourceID);
        const auto dryMix = workflow.mix();
#ifdef BEATBLOCKS_WINDOWS_PRO
        auto bank = std::make_shared<StemBank>();
        for (size_t part = 0; part < bank->size(); ++part) {
            (*bank)[part] = original->audio;
            for (auto& sample : (*bank)[part].samples) sample *= static_cast<float>(part + 1) * .1f;
        }
        workflow.stems[sourceID] = bank;
        workflow.pendingStemFiles.insert(sourceID);
        workflow.mutableSource(sourceID)->operator[]("wholeSongStemParts") = stemNames(8);
        check(workflow.renderSource(sourceID).samples == (*bank)[3].samples, "Stem source selection is not audible");
        check(workflow.mix().samples != dryMix.samples, "Whole-song Stem was not inherited by multitrack");
        finalClip["stemSelection"] = stemNames(allStemParts);
        check(workflow.mix().samples == dryMix.samples, "Restore original did not override song Stem");
        finalClip["continuousFX"] = {{"enabled", true}, {"preset", "echo"}, {"division", "half"},
            {"strength", .72}, {"wet", .48}, {"route", stemNames(8)}};
        finalClip["outPreset"] = "echoOut";
        finalClip["outEffectStrength"] = .8;
        const auto withFX = workflow.mix();
        if constexpr (isWindowsPro) {
            check(withFX.duration() > dryMix.duration() && withFX.samples != dryMix.samples,
                "PRO routed continuous effect and independent tail did not render");
            const auto last = static_cast<size_t>(dryMix.frames() * 2);
            check(std::any_of(withFX.samples.begin() + static_cast<ptrdiff_t>(last), withFX.samples.end(),
                [](float x) { return std::abs(x) > .0001f; }), "The outro effect generated silence");
            log << "PASS: PRO continuous FX, Stem routing and appended outro audio.\n";
        } else {
            check(withFX.samples == dryMix.samples, "Lite processed disabled PRO clip effects");
            log << "PASS: Lite bypasses saved PRO clip FX and retains original audio.\n";
        }
        const auto stemDocument = report.parent_path() / "Stem project" / "Stem portable.beatblocks";
        writeSession(workflow, stemDocument);
        const auto reopened = Session::open(stemDocument, decodeAudio);
        check(reopened.stemBank(sourceID) && reopened.source(sourceID)->at("stemPaths").size() == 4,
            "Project did not carry the four Stem media files");
        check(reopened.renderSource(sourceID).frames() == original->audio.frames(), "Saved Stem preview lost alignment");
        log << "PASS: Stem selection, restore original, inherited routing, and portable media.\n";

        const auto plugIns = vst3::detail::bundledDirectory();
        if (fs::is_directory(plugIns)) {
            const auto effects = vst3::discover();
            const auto effect = std::find_if(effects.begin(), effects.end(), [](const auto& item) {
                return item.name.find("Overdrive") != std::string::npos;
            });
            check(effect != effects.end(), "Bundled VST3 could not be discovered");
            auto insert = *effect;
            for (const auto& parameter : vst3::parameters(insert))
                if (parameter.name == "Drive") insert.parameterValues[parameter.id] = .9;
            auto inserts = opened;
            inserts.setProMastering({});
            inserts.tracks()[1]["effect"] = vst3::effectToJson(insert);
            check(inserts.mix().samples != dryMix.samples, "VST3 track did not process the exported mix");
            insert.bypassed = true;
            inserts.tracks()[1]["effect"] = vst3::effectToJson(insert);
            check(inserts.mix().samples == dryMix.samples, "VST3 track bypass was not exact");
            log << "PASS: Packaged VST3 changed the track mix and exact bypass restored it.\n";
        }

#else
        auto& song = *workflow.mutableSource(sourceID);
        const Json insert = {{"format", "vst3"}, {"path", "missing.vst3"}, {"bypassed", false}};
        song["wholeSongStemParts"] = stemNames(8);
        check(workflow.hasUnsupportedMix() && workflow.renderSource(sourceID).samples == original->audio.samples &&
            workflow.mix().samples == dryMix.samples, "Lite did not fall back to the original song with a saved Stem");
        song.erase("wholeSongStemParts");
        finalClip["stemSelection"] = stemNames(0);
        check(workflow.hasUnsupportedMix() && workflow.mix().samples == dryMix.samples,
            "Lite rendered a saved mute-by-Stem clip selection");
        finalClip.erase("stemSelection");
        finalTrack["effect"] = insert;
        check(workflow.hasUnsupportedMix() && workflow.mix().samples == dryMix.samples,
            "Lite did not bypass an unavailable track plug-in");
        finalTrack.erase("effect");
        song["windowsSourceVST"] = insert;
        check(workflow.hasUnsupportedMix() && workflow.renderSource(sourceID).samples == original->audio.samples,
            "Lite did not bypass an unavailable song plug-in");
        finalTrack["effect"] = insert;
        finalClip["stemSelection"] = stemNames(1);
        song["wholeSongStemParts"] = stemNames(8);
        const auto stemPath = fs::path("Conformed Files") / sourceID / "Saved Stem.wav";
        writeWav(workflow.origin.parent_path() / stemPath, original->audio);
        song["stemPaths"] = {{"vocals", stemPath.generic_u8string()}};
        const auto newDocument = report.parent_path() / "Lite round trip" / "Copy.beatblocks";
        writeSession(workflow, newDocument);
        const auto copied = Session::open(newDocument, [&](const fs::path& path) {
            check(path.filename() != "Saved Stem.wav", "Lite decoded inactive Stem audio");
            return decodeAudio(path);
        });
        const auto& copiedSong = *copied.source(sourceID);
        const auto& copiedTrack = copied.tracks()[1];
        check(copiedSong.at("wholeSongStemParts") == stemNames(8) && copiedSong.at("windowsSourceVST") == insert &&
              copiedTrack.at("effect") == insert && copiedTrack.at("clips").front().at("stemSelection") == stemNames(1) &&
              fs::is_regular_file(resolveMedia(newDocument, value(copiedSong.at("stemPaths"), "vocals"))) &&
              copied.mix().samples == dryMix.samples && copied.hasUnsupportedMix(),
              "Lite did not preserve inactive PRO settings and existing Stem media on Save As");

        app.session = opened;
        app.session.setProMastering({});
        app.songId = sourceID;
        app.lane = 1;
        app.selection = value(copiedTrack.at("clips").front(), "id");
        app.command(ClipFXPanel);
        check(app.audioPanel == ClipFXPanel && GetMenuState(GetMenu(app.window), ClipFXPanel, MF_BYCOMMAND) != UINT(-1) &&
            SendMessageW(app.effectMenus[0], CB_GETCOUNT, 0, 0) == static_cast<LRESULT>(clipfx::presets.size()) &&
            !app.effectMenus[1] && !app.effectMenus[3] && !app.routeFields[0],
            "Lite continuous controls are missing or expose an unsupported routing or tail option");
        const auto applyContinuous = [&] {
            SendMessageW(app.effectEnabled, BM_SETCHECK, BST_CHECKED, 0);
            SendMessageW(app.effectMenus[0], CB_SETCURSEL, 15, 0);
            SendMessageW(app.effectMenus[2], CB_SETCURSEL, 2, 0);
            SetWindowTextW(app.controls[0], L"85");
            SetWindowTextW(app.controls[1], L"80");
            app.command(Apply);
        };
        applyContinuous();
        const auto wetMix = app.session.mix();
        check(value(app.selected()->at("continuousFX"), "preset") == "overdrive", "Lite did not save the selected preset");
        check(wetMix.samples != dryMix.samples, "Lite clip effect did not alter the sound");
        check(wetMix.frames() == dryMix.frames(), "Lite clip effect changed the timeline duration");
        check(!app.session.hasUnsupportedMix(), "Lite reported its continuous effect as unsupported");
        app.transport();
        check(app.pending.valid() && app.pending.get().samples == wetMix.samples, "Lite timeline playback omitted its continuous effect");
        app.resetAudio();
        app.command(SourceMode);
        check(app.session.renderSource(sourceID).samples == original->audio.samples,
            "Lite clip processing leaked into the whole-song editor");
        applyContinuous();
        const auto wetSource = app.session.renderSource(sourceID);
        check(wetSource.frames() == original->audio.frames() && wetSource.samples != original->audio.samples &&
            app.session.mix().samples == wetMix.samples && !app.session.hasUnsupportedMix(),
            "Lite whole-song processing did not render independently from the timeline");
        app.transport();
        check(app.pending.valid() && app.pending.get().samples == wetSource.samples, "Lite single-song playback omitted its continuous effect");
        app.resetAudio();
        const auto fxDocument = report.parent_path() / "Lite Continuous FX" / "FX.beatblocks";
        writeSession(app.session, fxDocument);
        const auto savedFX = Session::open(fxDocument, decodeAudio);
        check(savedFX.mix().samples == wetMix.samples && savedFX.renderSource(sourceID).samples == wetSource.samples,
            "Lite lost effect settings across save and reopen");
        for (const auto& [name, processed] : {std::pair{"Single FX.wav", &wetSource}, std::pair{"Mix FX.wav", &wetMix}}) {
            const auto path = report.parent_path() / name;
            writeWav(path, *processed);
            const auto exported = decodeAudio(path);
            check(exported.frames() == processed->frames() && exported.channels == processed->channels &&
                std::equal(exported.samples.begin(), exported.samples.end(), processed->samples.begin(),
                    [](float a, float b) { return std::abs(a - std::clamp(b, -1.f, 1.f)) < .0001f; }),
                "Lite WAV export did not match the wet playback waveform");
        }
        log << "PASS: Lite 16-preset whole-song and clip FX, playback, WAV export, and save/reopen.\n";

        auto& fxClip = *app.selected();
        auto& fxSong = *app.session.mutableSource(sourceID);
        fxClip["outPreset"] = "echoOut";
        fxClip["outEffectRoute"] = stemNames(8);
        fxClip["continuousFX"]["route"] = stemNames(8);
        fxSong["windowsSourceFX"]["continuousFX"]["route"] = stemNames(1);
        app.refresh();
        check(IsWindowEnabled(app.effectEnabled) && app.session.renderSource(sourceID).samples == wetSource.samples,
            "Lite did not apply continuous processing to the original song with a saved PRO route");
        SetWindowTextW(app.controls[0], L"70");
        app.command(Apply);
        const auto& songEffect = fxSong.at("windowsSourceFX").at("continuousFX");
        check(songEffect.at("route") == stemNames(1) && std::abs(number(songEffect, "strength") - .70) < 1e-7,
            "Lite lost the source route when editing other effect parameters");
        app.command(MultiMode);
        check(IsWindowEnabled(app.effectEnabled) && app.session.mix().samples == wetMix.samples,
            "Lite did not apply continuous processing to the original clip or altered the audio with its PRO tail");
        applyContinuous();
        check(app.selected()->at("outPreset") == "echoOut" && app.selected()->at("outEffectRoute") == stemNames(8) &&
            app.selected()->at("continuousFX").at("route") == stemNames(8) && app.session.hasUnsupportedMix() &&
            app.session.mix().samples == wetMix.samples, "Lite edits lost PRO tail data or rendered it");
        log << "PASS: Lite processes original audio even with saved PRO routing, preserves routing, and bypasses tails.\n";
        app.command(ClipFXPanel);
        app.command(StemPanel);
        app.command(VSTPanel);
        check(!app.audioPanel && !app.stemWork, "Lite opened a disabled audio panel");
        log << "PASS: Lite ignores inactive Stem and plug-in processing, preserves old settings and media, and omits both controls.\n";
#endif

        log << "PASS: Windows app initialized, decoded source, generated waveform, snapped razor, preserved playhead, "
               "undo/redo, zoom, drag, portable Session and WAV export readback.\n";
        return true;
    } catch (const std::exception& error) {
        log << "FAIL: " << error.what() << '\n';
        return false;
    }
}
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int show) {
    SetProcessDPIAware();
    INITCOMMONCONTROLSEX controls{sizeof(INITCOMMONCONTROLSEX), ICC_WIN95_CLASSES};
    InitCommonControlsEx(&controls);
    WNDCLASSW type{};
    type.style = CS_DBLCLKS;
    type.lpfnWndProc = dispatch;
    type.hInstance = instance;
    type.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    type.hIcon = LoadIconW(instance, MAKEINTRESOURCEW(1));
    type.lpszClassName = L"BeatBlocksWindowsEditor";
    if (!RegisterClassW(&type)) return 1;

    int count = 0;
    LPWSTR* args = CommandLineToArgvW(GetCommandLineW(), &count);
    const bool testing = args && count == 4 && std::wstring(args[1]) == L"--self-test";
    App app;
    auto window = CreateWindowExW(0, type.lpszClassName, productName,
        WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT,
        1360, 790, nullptr, mainMenu(), instance, &app);
    if (!window) { if (args) LocalFree(args); return 1; }
    if (testing) {
        const bool passed = smoke(app, args[2], args[3]);
        LocalFree(args);
        DestroyWindow(window);
        return passed ? 0 : 2;
    }
    if (args) LocalFree(args);
    ShowWindow(window, show);
    UpdateWindow(window);
    MSG event{};
    while (GetMessageW(&event, nullptr, 0, 0) > 0) {
        if (event.message == WM_KEYDOWN && event.hwnd == window) {
            if (auto command = keyboard(event.wParam)) {
                SendMessageW(window, WM_COMMAND, static_cast<WPARAM>(command), 0);
                continue;
            }
        }
        TranslateMessage(&event);
        DispatchMessageW(&event);
    }
    return static_cast<int>(event.wParam);
}
