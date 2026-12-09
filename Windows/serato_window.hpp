#pragma once

#include <windows.h>
#include <commctrl.h>
#include <commdlg.h>
#include <shobjidl.h>

#include "serato_library.hpp"
#include "windows_audio.hpp"

#include <cwchar>
#include <future>
#include <memory>
#include <sstream>
#include <thread>
#include <unordered_set>

namespace bb::serato {
namespace ui {

inline constexpr COLORREF backgroundColor = RGB(22, 26, 31);
inline constexpr COLORREF panelColor = RGB(32, 40, 49);
inline constexpr COLORREF buttonColor = RGB(44, 52, 63);
inline constexpr COLORREF inkColor = RGB(232, 240, 245);
inline constexpr COLORREF mutedColor = RGB(166, 185, 198);
inline constexpr COLORREF accentColor = RGB(183, 237, 127);

inline void fill(HDC dc, const RECT& bounds, COLORREF color) {
    SetDCBrushColor(dc, color);
    FillRect(dc, &bounds, static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
}

template<class Work>
auto background(Work work) {
    std::packaged_task<std::invoke_result_t<Work>()> task(std::move(work));
    auto future = task.get_future();
    std::thread(std::move(task)).detach();
    return future;
}

inline fs::path openPlaylistFile(HWND owner, const fs::path& initial) {
    std::vector<wchar_t> file(32768);
    const auto directory = initial.wstring();
    OPENFILENAMEW dialog{};
    dialog.lStructSize = sizeof(dialog);
    dialog.hwndOwner = owner;
    dialog.lpstrFilter = L"Serato 歌單與曲庫\0*.crate;*.sqlite\0所有檔案\0*.*\0";
    dialog.lpstrInitialDir = directory.empty() ? nullptr : directory.c_str();
    dialog.lpstrFile = file.data();
    dialog.nMaxFile = static_cast<DWORD>(file.size());
    dialog.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
    return GetOpenFileNameW(&dialog) ? fs::path(file.data()) : fs::path{};
}

inline fs::path openPlaylistFolder(HWND owner) {
    struct Apartment {
        HRESULT result = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        ~Apartment() { if (SUCCEEDED(result)) CoUninitialize(); }
    } apartment;
    if (FAILED(apartment.result) && apartment.result != RPC_E_CHANGED_MODE)
        throw std::runtime_error("無法初始化 Windows 資料夾選擇器。");
    windowsAudio::ComObject<IFileOpenDialog> dialog;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_IFileOpenDialog,
                                reinterpret_cast<void**>(dialog.put()))))
        throw std::runtime_error("無法開啟 Windows 的資料夾選擇器。");
    FILEOPENDIALOGOPTIONS options{};
    dialog->GetOptions(&options);
    dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR);
    dialog->SetTitle(L"選擇 _Serato_、Library 或外接磁碟資料夾");
    if (FAILED(dialog->Show(owner))) return {};
    windowsAudio::ComObject<IShellItem> item;
    if (FAILED(dialog->GetResult(item.put()))) return {};
    PWSTR file = nullptr;
    if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &file))) return {};
    std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> path(file, CoTaskMemFree);
    return fs::path(path.get());
}

inline std::wstring bpmText(double bpm) {
    if (bpm <= 0) return L"—";
    wchar_t text[32]{};
    std::swprintf(text, 32, L"%.2f", bpm);
    return text;
}

struct Window {
    enum Control { OpenFile = 600, OpenFolder, Reload, CrateList, Search, TrackList, Preview, Stop, Import, Cancel };

    HWND hwnd{}, songList{}, crateList{}, searchBox{}, statusBar{}, previewButton{}, importButton{};
    HFONT font{};
    HBRUSH backgroundBrush{}, inputBrush{};
    std::future<std::vector<Crate>> loading;
    std::vector<Crate> crates;
    std::vector<std::pair<size_t, size_t>> shown;
    fs::path activeLibrary, inFlightLibrary;
    bool done = false;
    std::optional<Song> result;
    DWORD filterAt = 0;
    bool updatingRows = false;
    SoundPlayer player;
    std::future<std::pair<AudioBuffer, double>> decoding;
    fs::path requestedAudio, decodingAudio;

    ~Window() {
        if (hwnd) DestroyWindow(hwnd);
        if (font) DeleteObject(font);
        if (backgroundBrush) DeleteObject(backgroundBrush);
        if (inputBrush) DeleteObject(inputBrush);
    }

    HWND make(const wchar_t* kind, const wchar_t* text, DWORD style, int id,
              int x, int y, int width, int height) const {
        auto control = CreateWindowExW(0, kind, text, WS_CHILD | WS_VISIBLE | style, x, y, width, height, hwnd,
            reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), GetModuleHandleW(nullptr), nullptr);
        if (!control) throw std::runtime_error("無法建立 Serato 歌單控制項。");
        SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(font), FALSE);
        return control;
    }

    HWND button(const wchar_t* label, int id, int x, int y, int width) const {
        return make(L"BUTTON", label, WS_TABSTOP | BS_OWNERDRAW, id, x, y, width, 30);
    }

    void label(const wchar_t* text, int x, int y, int width) const {
        make(L"STATIC", text, SS_LEFT | SS_NOPREFIX, 0, x, y, width, 25);
    }

    void setup(const fs::path& initial) {
        font = CreateFontW(-16, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                           0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
        backgroundBrush = CreateSolidBrush(backgroundColor);
        inputBrush = CreateSolidBrush(panelColor);
        button(L"開啟歌單檔", OpenFile, 16, 14, 114);
        button(L"選擇資料夾", OpenFolder, 140, 14, 115);
        button(L"重新讀取", Reload, 265, 14, 90);
        label(L"搜尋", 390, 21, 50);
        searchBox = make(L"EDIT", L"", WS_TABSTOP | WS_BORDER | ES_AUTOHSCROLL, Search, 447, 16, 378, 25);
        SendMessageW(searchBox, EM_SETLIMITTEXT, 255, 0);
        SendMessageW(searchBox, EM_SETCUEBANNER, FALSE, reinterpret_cast<LPARAM>(L"歌曲、演出者或 BPM"));
        label(L"Serato 歌單", 16, 62, 200);
        crateList = make(L"LISTBOX", L"", WS_TABSTOP | WS_BORDER | WS_VSCROLL | LBS_NOTIFY | LBS_NOINTEGRALHEIGHT,
                         CrateList, 16, 88, 217, 350);
        songList = make(WC_LISTVIEWW, L"", WS_TABSTOP | WS_BORDER | LVS_REPORT | LVS_SINGLESEL | LVS_OWNERDATA |
                        LVS_SHOWSELALWAYS | LVS_NOSORTHEADER, TrackList, 245, 60, 580, 378);
        ListView_SetExtendedListViewStyle(songList, LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER);
        ListView_SetUnicodeFormat(songList, TRUE);
        ListView_SetBkColor(songList, panelColor);
        ListView_SetTextBkColor(songList, CLR_NONE);
        ListView_SetTextColor(songList, inkColor);
        SetWindowSubclass(songList, listProcedure, 1, reinterpret_cast<DWORD_PTR>(this));
        for (int i = 0; i < 3; ++i) {
            LVCOLUMNW column{};
            column.mask = LVCF_TEXT | LVCF_WIDTH | LVCF_FMT;
            wchar_t titles[3][12] = {L"歌曲", L"演出者", L"BPM"};
            const int widths[] = {286, 197, 73};
            column.pszText = titles[i];
            column.cx = widths[i];
            column.fmt = i == 2 ? LVCFMT_RIGHT : LVCFMT_LEFT;
            ListView_InsertColumn(songList, i, &column);
        }
        statusBar = make(L"STATIC", L"", SS_LEFT | SS_NOPREFIX | SS_ENDELLIPSIS, 0, 16, 453, 809, 22);
        button(L"關閉", Cancel, 16, 485, 74);
        previewButton = button(L"試播 30 秒", Preview, 443, 485, 110);
        button(L"停止", Stop, 562, 485, 72);
        importButton = button(L"匯入所選歌曲", Import, 646, 485, 179);
        refreshActions();
        SetTimer(hwnd, 1, 45, nullptr);
        const auto path = initial.empty() ? defaultFolder() : initial;
        if (path.empty()) status(L"可開啟 .crate、SQLite 曲庫，或選擇 Serato 資料夾。");
        else requestLibrary(path);
    }

    void status(const std::wstring& text) const {
        if (statusBar) SetWindowTextW(statusBar, text.c_str());
    }

    Song* selected() {
        const int index = ListView_GetNextItem(songList, -1, LVNI_SELECTED);
        if (index < 0 || static_cast<size_t>(index) >= shown.size()) return nullptr;
        const auto [crate, track] = shown[index];
        return &crates[crate].songs[track];
    }

    void refreshActions() {
        const auto* song = selected();
        EnableWindow(previewButton, song && !song->file.empty());
        EnableWindow(importButton, song && !song->file.empty());
    }

    void requestLibrary(const fs::path& path) {
        if (path.empty()) return;
        if (loading.valid()) {
            status(L"正在讀取歌單，請稍候。");
            return;
        }
        stopPreview();
        inFlightLibrary = path;
        loading = background([path] { return load(path); });
        status(L"正在讀取 Serato 歌單…");
    }

    void showCrates() {
        SendMessageW(crateList, LB_RESETCONTENT, 0, 0);
        SendMessageW(crateList, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(L"所有歌單"));
        for (const auto& crate : crates) {
            const auto title = crate.name + L"  ·  " + std::to_wstring(crate.songs.size());
            SendMessageW(crateList, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(title.c_str()));
        }
        SendMessageW(crateList, LB_SETCURSEL, 0, 0);
        filterSongs();
    }

    std::vector<std::wstring> searchTokens() const {
        wchar_t text[256]{};
        GetWindowTextW(searchBox, text, 256);
        CharLowerBuffW(text, static_cast<DWORD>(std::wcslen(text)));
        std::wistringstream parts(text);
        std::vector<std::wstring> result;
        std::wstring token;
        while (result.size() < 8 && parts >> token) result.push_back(token);
        return result;
    }

    void filterSongs() {
        filterAt = 0;
        const auto tokens = searchTokens();
        const auto selectedCrate = static_cast<int>(SendMessageW(crateList, LB_GETCURSEL, 0, 0));
        updatingRows = true;
        ListView_SetItemState(songList, -1, 0, LVIS_SELECTED | LVIS_FOCUSED);
        shown.clear();
        std::unordered_set<std::wstring> filesSeen;
        for (size_t crate = 0; crate < crates.size(); ++crate) {
            if (selectedCrate > 0 && static_cast<size_t>(selectedCrate - 1) != crate) continue;
            const auto& songs = crates[crate].songs;
            for (size_t track = 0; track < songs.size(); ++track) {
                const auto& song = songs[track];
                if (!tokens.empty()) {
                    auto searchable = song.title + L" " + song.artist + L" " + song.file.filename().wstring() + L" " +
                        (song.bpm > 0 ? bpmText(song.bpm) : L"");
                    if (!searchable.empty()) CharLowerBuffW(searchable.data(), static_cast<DWORD>(searchable.size()));
                    if (!std::all_of(tokens.begin(), tokens.end(), [&](const auto& token) {
                        return searchable.find(token) != std::wstring::npos;
                    })) continue;
                }
                if (selectedCrate <= 0 && !song.file.empty() && !filesSeen.insert(fileKey(song.file)).second) continue;
                shown.emplace_back(crate, track);
            }
        }
        ListView_SetItemCount(songList, static_cast<int>(shown.size()));
        if (!shown.empty()) ListView_SetItemState(songList, 0, LVIS_SELECTED | LVIS_FOCUSED, LVIS_SELECTED | LVIS_FOCUSED);
        InvalidateRect(songList, nullptr, FALSE);
        updatingRows = false;
        refreshActions();
        if (crates.empty()) status(L"找不到歌單。可選其他 _Serato_、Library 或歌單檔。");
        else status(std::to_wstring(shown.size()) + L" 首歌曲 · 選取後可試播或匯入");
    }

    void stopPreview() {
        requestedAudio.clear();
        player.clear();
    }

    fs::path requireLocalSong(const Song* song) const {
        std::error_code error;
        if (!song || song->file.empty() || !fs::is_regular_file(song->file, error))
            throw std::runtime_error("找不到可開啟的音檔。請確認來源磁碟已連接。串流歌曲需要本機音檔才能匯入。");
        return song->file;
    }

    void startDecoding(double storedBPM) {
        const auto path = requestedAudio;
        decodingAudio = path;
        decoding = background([path, storedBPM] {
            auto audio = decodeAudioLimited(path, 30);
            auto estimate = storedBPM > 0 ? std::optional<TempoEstimate>{} : estimateTempo(audio);
            return std::make_pair(std::move(audio), estimate ? estimate->bpm : 0.);
        });
        status(L"正在準備試播…");
    }

    void preview() {
        const auto* song = selected();
        const auto path = requireLocalSong(song);
        stopPreview();
        requestedAudio = path;
        if (!decoding.valid()) startDecoding(song->bpm);
    }

    void checkPreview() {
        if (!decoding.valid() || decoding.wait_for(std::chrono::seconds(0)) != std::future_status::ready) return;
        const bool current = !requestedAudio.empty() && requestedAudio == decodingAudio;
        try {
            auto [audio, bpm] = decoding.get();
            if (current) {
                player.start(audio);
                if (bpm > 0) {
                    auto* row = selected();
                    if (row && row->file == requestedAudio && row->bpm <= 0) {
                        row->bpm = bpm;
                        InvalidateRect(songList, nullptr, FALSE);
                    }
                }
                status(bpm > 0 ? L"試播中 · 估計 " + bpmText(bpm) + L" BPM" : L"試播中");
            }
        } catch (const std::exception& error) {
            if (current) {
                status(utf16(error.what()));
                requestedAudio.clear();
            }
        }
        if (!current && !requestedAudio.empty()) {
            const auto* song = selected();
            startDecoding(song && song->file == requestedAudio ? song->bpm : 0);
        }
    }

    void tick() {
        if (loading.valid() && loading.wait_for(std::chrono::seconds(0)) == std::future_status::ready) {
            try {
                crates = loading.get();
                activeLibrary = inFlightLibrary;
                showCrates();
            } catch (const std::exception& error) {
                status(utf16(error.what()));
            }
        }
        if (filterAt && static_cast<LONG>(GetTickCount() - filterAt) >= 0) filterSongs();
        checkPreview();
        if (!player.playing() && player.duration() > 0 && player.position() >= player.duration()) {
            stopPreview();
            status(L"試播完畢");
        }
    }

    void close(bool import) {
        if (import) {
            const auto* song = selected();
            requireLocalSong(song);
            result = *song;
        }
        done = true;
        ShowWindow(hwnd, SW_HIDE);
    }

    void command(int id, int note) {
        if (id == Search && note == EN_CHANGE) {
            filterAt = GetTickCount() + 180;
            return;
        }
        if (id == CrateList && note == LBN_SELCHANGE) {
            filterSongs();
            return;
        }
        if (note != BN_CLICKED) return;
        switch (id) {
            case OpenFile: {
                const auto initial = fs::is_directory(activeLibrary) ? activeLibrary : activeLibrary.parent_path();
                requestLibrary(openPlaylistFile(hwnd, initial));
                break;
            }
            case OpenFolder: requestLibrary(openPlaylistFolder(hwnd)); break;
            case Reload: requestLibrary(activeLibrary.empty() ? defaultFolder() : activeLibrary); break;
            case Preview: preview(); break;
            case Stop: stopPreview(); status(L"已停止試播"); break;
            case Import: close(true); break;
            case Cancel: close(false); break;
        }
    }

    LRESULT notification(NMHDR& notification) {
        if (notification.code == NM_CUSTOMDRAW && notification.hwndFrom == ListView_GetHeader(songList)) {
            auto& draw = reinterpret_cast<NMCUSTOMDRAW&>(notification);
            if (draw.dwDrawStage == CDDS_PREPAINT) return CDRF_NOTIFYITEMDRAW;
            if (draw.dwDrawStage == CDDS_ITEMPREPAINT) {
                wchar_t label[32]{};
                HDITEMW item{};
                item.mask = HDI_TEXT;
                item.pszText = label;
                item.cchTextMax = 32;
                Header_GetItem(notification.hwndFrom, static_cast<int>(draw.dwItemSpec), &item);
                auto area = draw.rc;
                fill(draw.hdc, area, buttonColor);
                fill(draw.hdc, {area.right - 1, area.top, area.right, area.bottom}, panelColor);
                area.left += 8;
                area.right -= 8;
                SetBkMode(draw.hdc, TRANSPARENT);
                SetTextColor(draw.hdc, inkColor);
                const auto previous = SelectObject(draw.hdc, font);
                DrawTextW(draw.hdc, label, -1, &area, DT_SINGLELINE | DT_VCENTER |
                          (draw.dwItemSpec == 2 ? DT_RIGHT : DT_LEFT));
                SelectObject(draw.hdc, previous);
                return CDRF_SKIPDEFAULT;
            }
            return CDRF_DODEFAULT;
        }
        if (notification.idFrom != TrackList) return 0;
        if (notification.code == NM_CUSTOMDRAW) {
            auto& draw = reinterpret_cast<NMLVCUSTOMDRAW&>(notification);
            if (draw.nmcd.dwDrawStage == CDDS_PREPAINT) return CDRF_NOTIFYITEMDRAW;
            if (draw.nmcd.dwDrawStage == CDDS_ITEMPREPAINT) return drawSong(draw.nmcd);
            return CDRF_DODEFAULT;
        }
        if (notification.code == LVN_GETDISPINFOW) {
            auto& display = reinterpret_cast<NMLVDISPINFOW&>(notification);
            const auto index = display.item.iItem;
            if (!(display.item.mask & LVIF_TEXT) || !display.item.pszText || display.item.cchTextMax <= 0 ||
                index < 0 || static_cast<size_t>(index) >= shown.size()) return 0;
            const auto [crate, track] = shown[index];
            const auto& song = crates[crate].songs[track];
            const auto text = display.item.iSubItem == 0 ? song.title :
                display.item.iSubItem == 1 ? song.artist : bpmText(song.bpm);
            lstrcpynW(display.item.pszText, text.c_str(), display.item.cchTextMax);
        } else if (notification.code == LVN_ITEMCHANGED && !updatingRows) {
            refreshActions();
        } else if (notification.code == NM_DBLCLK) {
            const auto& hit = reinterpret_cast<const NMITEMACTIVATE&>(notification);
            if (hit.iItem >= 0) close(true);
        }
        return 0;
    }

    LRESULT drawSong(const NMCUSTOMDRAW& draw) const {
        const auto index = static_cast<size_t>(draw.dwItemSpec);
        if (index >= shown.size()) return CDRF_DODEFAULT;
        RECT bounds{};
        if (!ListView_GetItemRect(songList, static_cast<int>(index), &bounds, LVIR_BOUNDS)) return CDRF_DODEFAULT;
        const auto [crate, track] = shown[index];
        const auto& song = crates[crate].songs[track];
        const bool selected = ListView_GetItemState(songList, static_cast<int>(index), LVIS_SELECTED) != 0;
        const auto color = selected ? RGB(40, 70, 85) : index % 2 ? RGB(35, 45, 54) : panelColor;
        fill(draw.hdc, bounds, color);
        SetBkMode(draw.hdc, TRANSPARENT);
        SetTextColor(draw.hdc, inkColor);
        const auto oldFont = SelectObject(draw.hdc, font);
        int x = bounds.left;
        const std::wstring columns[]{song.title, song.artist, bpmText(song.bpm)};
        for (int column = 0; column < 3; ++column) {
            const int width = ListView_GetColumnWidth(songList, column);
            RECT cell{x + 8, bounds.top, x + width - 8, bounds.bottom};
            DrawTextW(draw.hdc, columns[column].c_str(), -1, &cell,
                      DT_NOPREFIX | DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS |
                      (column == 2 ? DT_RIGHT : DT_LEFT));
            x += width;
        }
        SelectObject(draw.hdc, oldFont);
        return CDRF_SKIPDEFAULT;
    }

    static LRESULT CALLBACK listProcedure(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam,
                                          UINT_PTR subclass, DWORD_PTR context) {
        if (message == WM_NCDESTROY) RemoveWindowSubclass(hwnd, listProcedure, subclass);
        if (message == WM_NOTIFY) {
            auto& notification = *reinterpret_cast<NMHDR*>(lparam);
            if (notification.code == NM_CUSTOMDRAW && notification.hwndFrom == ListView_GetHeader(hwnd)) {
                auto* owner = reinterpret_cast<Window*>(context);
                return owner->notification(notification);
            }
        }
        return DefSubclassProc(hwnd, message, wparam, lparam);
    }

    void drawButton(const DRAWITEMSTRUCT& item) const {
        const bool disabled = (item.itemState & ODS_DISABLED) != 0;
        const bool primary = item.CtlID == Import && !disabled;
        auto paint = disabled ? panelColor : primary ? accentColor : buttonColor;
        if (!disabled && (item.itemState & ODS_SELECTED)) paint = primary ? RGB(153, 206, 101) : RGB(62, 74, 87);
        fill(item.hDC, item.rcItem, paint);
        auto area = item.rcItem;
        wchar_t text[64]{};
        GetWindowTextW(item.hwndItem, text, 64);
        SetBkMode(item.hDC, TRANSPARENT);
        SetTextColor(item.hDC, primary ? RGB(23, 31, 20) : disabled ? mutedColor : inkColor);
        const auto oldFont = SelectObject(item.hDC, font);
        DrawTextW(item.hDC, text, -1, &area, DT_CENTER | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
        SelectObject(item.hDC, oldFont);
        if (item.itemState & ODS_FOCUS) {
            InflateRect(&area, -3, -3);
            DrawFocusRect(item.hDC, &area);
        }
    }

    static LRESULT CALLBACK dispatch(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
        if (message == WM_NCCREATE) {
            auto* panel = static_cast<Window*>(reinterpret_cast<CREATESTRUCTW*>(lparam)->lpCreateParams);
            panel->hwnd = hwnd;
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(panel));
        }
        auto* panel = reinterpret_cast<Window*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        if (!panel) return DefWindowProcW(hwnd, message, wparam, lparam);
        try {
            switch (message) {
                case WM_ERASEBKGND: {
                    RECT area{};
                    GetClientRect(hwnd, &area);
                    fill(reinterpret_cast<HDC>(wparam), area, backgroundColor);
                    return TRUE;
                }
                case WM_CTLCOLOREDIT: case WM_CTLCOLORLISTBOX: case WM_CTLCOLORSTATIC: {
                    const bool label = message == WM_CTLCOLORSTATIC;
                    const auto dc = reinterpret_cast<HDC>(wparam);
                    SetTextColor(dc, label ? mutedColor : inkColor);
                    SetBkColor(dc, label ? backgroundColor : panelColor);
                    return reinterpret_cast<LRESULT>(label ? panel->backgroundBrush : panel->inputBrush);
                }
                case WM_DRAWITEM:
                    panel->drawButton(*reinterpret_cast<const DRAWITEMSTRUCT*>(lparam));
                    return TRUE;
                case WM_TIMER: panel->tick(); return 0;
                case WM_COMMAND: panel->command(LOWORD(wparam), HIWORD(wparam)); return 0;
                case WM_NOTIFY: return panel->notification(*reinterpret_cast<NMHDR*>(lparam));
                case WM_CLOSE: panel->close(false); return 0;
                case WM_NCDESTROY:
                    panel->hwnd = nullptr;
                    panel->done = true;
                    SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
                    break;
            }
        } catch (const std::exception& error) {
            panel->status(utf16(error.what()));
            return 0;
        }
        return DefWindowProcW(hwnd, message, wparam, lparam);
    }

    bool handleKey(const MSG& message) {
        if (message.message != WM_KEYDOWN || (message.hwnd != hwnd && !IsChild(hwnd, message.hwnd))) return false;
        if (message.wParam == VK_ESCAPE) {
            SendMessageW(hwnd, WM_CLOSE, 0, 0);
            return true;
        }
        if (message.hwnd == songList && (message.wParam == VK_SPACE || message.wParam == VK_RETURN)) {
            const auto action = message.wParam == VK_SPACE ? Preview : Import;
            if (!(message.lParam & (1LL << 30))) SendMessageW(hwnd, WM_COMMAND, action, 0);
            return true;
        }
        return false;
    }
};

} // namespace ui

inline std::optional<Song> showSerato(HWND owner, const fs::path& initial = {}) {
    INITCOMMONCONTROLSEX controls{sizeof(INITCOMMONCONTROLSEX), ICC_LISTVIEW_CLASSES};
    if (!InitCommonControlsEx(&controls)) throw std::runtime_error("無法初始化 Serato 歌曲清單。");
    auto instance = GetModuleHandleW(nullptr);
    constexpr auto name = L"BeatBlocksWindowsSerato";
    WNDCLASSW type{};
    type.hInstance = instance;
    type.lpfnWndProc = ui::Window::dispatch;
    type.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    type.lpszClassName = name;
    if (!RegisterClassW(&type) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS)
        throw std::runtime_error("無法註冊 Serato 歌單視窗。");

    constexpr DWORD styles = WS_POPUP | WS_CAPTION | WS_SYSMENU | WS_CLIPCHILDREN;
    constexpr DWORD extendedStyles = WS_EX_DLGMODALFRAME | WS_EX_CONTROLPARENT;
    RECT rect{0, 0, 841, 531};
    AdjustWindowRectEx(&rect, styles, FALSE, extendedStyles);
    const int width = rect.right - rect.left;
    const int height = rect.bottom - rect.top;
    RECT placement{};
    GetWindowRect(owner, &placement);
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    GetMonitorInfoW(MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST), &monitor);
    const auto work = monitor.rcWork;
    const auto x = std::clamp((placement.left + placement.right - width) / 2, work.left, std::max(work.left, work.right - width));
    const auto y = std::clamp((placement.top + placement.bottom - height) / 2, work.top, std::max(work.top, work.bottom - height));

    ui::Window panel;
    const auto hwnd = CreateWindowExW(extendedStyles, name, L"Serato 歌單 · BeatBlocks Studio PRO", styles,
        x, y, width, height, owner, nullptr, instance, &panel);
    if (!hwnd) throw std::runtime_error("無法開啟 Serato 歌單。");
    panel.setup(initial);
    EnableWindow(owner, FALSE);
    ShowWindow(hwnd, SW_SHOWNORMAL);
    SetFocus(panel.searchBox);
    MSG message{};
    while (!panel.done) {
        const auto poll = GetMessageW(&message, nullptr, 0, 0);
        if (poll <= 0) {
            if (!poll) PostQuitMessage(static_cast<int>(message.wParam));
            break;
        }
        if (!panel.handleKey(message) && !IsDialogMessageW(hwnd, &message)) {
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    EnableWindow(owner, TRUE);
    SetActiveWindow(owner);
    return std::move(panel.result);
}

} // namespace bb::serato
