#include "serato_window.hpp"

#include <iostream>

namespace {
using namespace bb;
namespace library = bb::serato;
namespace fs = std::filesystem;

void require(bool valid, const char* message) {
    if (!valid) throw std::runtime_error(message);
}

struct Scratch {
    fs::path path;

    Scratch() {
        wchar_t location[MAX_PATH]{}, file[MAX_PATH]{};
        require(GetTempPathW(MAX_PATH, location) > 0, "No temporary test folder.");
        require(GetTempFileNameW(location, L"BBS", 0, file) != 0, "Could not allocate a test fixture.");
        DeleteFileW(file);
        path = file;
        require(fs::create_directory(path), "Could not create a test fixture.");
    }

    ~Scratch() {
        std::error_code error;
        fs::remove_all(path, error);
    }
};

std::string record(std::string tag, const std::string& content) {
    const auto length = static_cast<std::uint32_t>(content.size());
    for (int shift = 24; shift >= 0; shift -= 8) tag.push_back(static_cast<char>(length >> shift));
    tag += content;
    return tag;
}

std::string utf16BE(const std::wstring& text) {
    std::string data;
    for (const auto code : text) {
        data.push_back(static_cast<char>(code >> 8));
        data.push_back(static_cast<char>(code));
    }
    return data;
}

void writeFile(const fs::path& path, const std::string& data) {
    std::ofstream stream(path, std::ios::binary);
    require(static_cast<bool>(stream.write(data.data(), data.size())), "Could not write a synthetic library.");
}

std::string quote(const std::string& text) {
    std::string result = "'";
    for (const auto c : text) {
        result += c;
        if (c == '\'') result += c;
    }
    return result + "'";
}

struct SQLiteModule {
    HMODULE module = LoadLibraryExW(L"winsqlite3.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    ~SQLiteModule() { if (module) FreeLibrary(module); }
};

void makeSQLite(const fs::path& database, const fs::path& songsFolder) {
    SQLiteModule sqlite;
    require(sqlite.module != nullptr, "Windows SQLite not available.");
    const auto open = reinterpret_cast<int (*)(const char*, void**)>(GetProcAddress(sqlite.module, "sqlite3_open"));
    const auto exec = reinterpret_cast<int (*)(void*, const char*, void*, void*, char**)>(
        GetProcAddress(sqlite.module, "sqlite3_exec"));
    const auto close = reinterpret_cast<int (*)(void*)>(GetProcAddress(sqlite.module, "sqlite3_close"));
    require(open && exec && close, "SQLite entry points unavailable.");
    void* handle = nullptr;
    const auto error = open(database.u8string().c_str(), &handle);
    std::unique_ptr<void, decltype(close)> fixture(handle, close);
    require(error == 0, "Could not open a synthetic SQLite fixture.");
    const std::string sql = R"SQL(
        CREATE TABLE space(id INTEGER PRIMARY KEY, name TEXT);
        CREATE TABLE container(id INTEGER PRIMARY KEY, type INTEGER, space_id INTEGER,
            parent_id INTEGER, name TEXT, list_order INTEGER);
        CREATE TABLE location_container(id INTEGER PRIMARY KEY, container_id INTEGER);
        CREATE TABLE location(id INTEGER PRIMARY KEY, path TEXT);
        CREATE TABLE container_asset(id INTEGER PRIMARY KEY, location_container_id INTEGER,
            asset_id INTEGER, list_order INTEGER);
        CREATE TABLE asset(id INTEGER PRIMARY KEY, name TEXT, artist TEXT, portable_id TEXT,
            third_party_type INTEGER, location_id INTEGER, bpm REAL);
        INSERT INTO space VALUES(1, 'Serato Library');
        INSERT INTO container VALUES(1, 0, 1, 0, '', 0);
        INSERT INTO container VALUES(2, 1, 1, 1, '排練', 1);
        INSERT INTO location_container VALUES(2, 2);
        INSERT INTO container_asset VALUES(1, 2, 1, 1), (2, 2, 2, 2);
        INSERT INTO asset VALUES(1, '夜間節拍', 'DJ Soung', 'Night Beats.wav', 0, 1, 123.5);
        INSERT INTO asset VALUES(2, '串流範例', 'Remote Artist', 'remote:123', 1, 1, 98);
        INSERT INTO location VALUES(1, )SQL" + quote(songsFolder.u8string()) + ");";
    require(exec(handle, sql.c_str(), nullptr, nullptr, nullptr) == 0, "Could not create the SQLite test tables.");
}

HWND owner{};
int ticks = 0;
int phase = 0;
std::string uiFailure;

BOOL CALLBACK findBrowser(HWND window, LPARAM target) {
    wchar_t name[64]{};
    GetClassNameW(window, name, 64);
    if (GetWindow(window, GW_OWNER) != owner || std::wcscmp(name, L"BeatBlocksWindowsSerato") != 0) return TRUE;
    *reinterpret_cast<HWND*>(target) = window;
    return FALSE;
}

LRESULT CALLBACK testOwner(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    if (message != WM_TIMER) return DefWindowProcW(window, message, wparam, lparam);
    using Panel = library::ui::Window;
    HWND browser{};
    EnumThreadWindows(GetCurrentThreadId(), findBrowser, reinterpret_cast<LPARAM>(&browser));
    if (!browser) return 0;
    auto* ui = reinterpret_cast<Panel*>(GetWindowLongPtrW(browser, GWLP_USERDATA));
    if (++ticks >= 100) {
        uiFailure = "Timed out searching, previewing or importing a Serato song.";
        SendMessageW(browser, WM_CLOSE, 0, 0);
        return 0;
    }
    if (phase == 0 && ui->shown.size() == 2) {
        ++phase;
        SetWindowTextW(ui->searchBox, L"DJ sou");
    } else if (phase == 1 && ui->shown.size() == 1) {
        wchar_t bpm[64]{};
        NMLVDISPINFOW display{};
        display.hdr.idFrom = Panel::TrackList;
        display.hdr.code = LVN_GETDISPINFOW;
        display.item.mask = LVIF_TEXT;
        display.item.iSubItem = 2;
        display.item.pszText = bpm;
        display.item.cchTextMax = 64;
        SendMessageW(browser, WM_NOTIFY, Panel::TrackList, reinterpret_cast<LPARAM>(&display));
        const auto* selected = ui->selected();
        if (!selected || selected->title != L"夜間節拍" || std::wcscmp(bpm, L"123.50") != 0) {
            uiFailure = "Search result or BPM column differed from Serato metadata.";
            SendMessageW(browser, WM_CLOSE, 0, 0);
            return 0;
        }
        ++phase;
        PostMessageW(ui->songList, WM_KEYDOWN, VK_SPACE, 0);
    } else if (phase == 2 && ui->player.playing() && ui->player.position() > .06) {
        ++phase;
        PostMessageW(ui->songList, WM_KEYDOWN, VK_RETURN, 0);
    }
    return 0;
}

void testBrowser(const fs::path& database, const fs::path& song) {
    WNDCLASSW type{};
    type.hInstance = GetModuleHandleW(nullptr);
    type.lpfnWndProc = testOwner;
    type.lpszClassName = L"BeatBlocksSeratoSmokeOwner";
    RegisterClassW(&type);
    owner = CreateWindowExW(0, type.lpszClassName, L"Serato automatic test", WS_OVERLAPPEDWINDOW,
                            100, 100, 850, 580, nullptr, nullptr, type.hInstance, nullptr);
    require(owner != nullptr, "Could not create the browser test owner.");
    SetTimer(owner, 1, 50, nullptr);
    const auto result = library::showSerato(owner, database);
    DestroyWindow(owner);
    require(uiFailure.empty(), uiFailure.c_str());
    require(phase == 3 && result && library::fileKey(result->file) == library::fileKey(song) && result->bpm == 123.5,
            "Browser did not return the previewed song to import.");
}

void testLibrary(bool testUI) {
    Scratch scratch;
    const auto root = scratch.path;
    const auto serato = root / L"_Serato_";
    const auto cratesDir = serato / L"Subcrates";
    fs::create_directories(cratesDir);
    const auto audioFile = root / L"Night Beats.wav";
    writeWav(audioFile, AudioBuffer{48'000, 2, std::vector<float>(2 * 48000, .025f)});
    require(decodeAudio(audioFile).duration() == 1 && decodeAudioLimited(audioFile, .15).duration() == .15,
            "Preview length limit changed the normal decoder or failed to crop.");
    const auto crateFile = cratesDir / L"暖身%%排練.CRATE";
    const auto legacyDatabase = serato / L"database V2";
    const auto path = utf16BE(audioFile.wstring());
    const auto crate = record("otrk", record("ptrk", path));
    const auto metadata = record("otrk", record("pfil", path) + record("tsng", utf16BE(L"夜間節拍")) +
                                 record("tart", utf16BE(L"DJ Soung")) + record("tbpm", utf16BE(L"123.50")));
    writeFile(crateFile, crate);
    writeFile(legacyDatabase, metadata);
    const auto legacy = library::load(root);
    require(legacy.size() == 1 && legacy[0].name == L"暖身 / 排練" && legacy[0].songs.size() == 1 &&
            legacy[0].songs[0].bpm == 123.5 && legacy[0].songs[0].artist == L"DJ Soung" &&
            library::fileKey(legacy[0].songs[0].file) == library::fileKey(audioFile),
            "Legacy crate was not matched to the database V2 song metadata.");
    require(library::load(crateFile).size() == 1 && library::load(cratesDir).size() == 1,
            "Selecting a direct crate or Subcrates folder should work.");
    require(library::fileKey(library::mediaPath(L"file:///C:/Music/Beat%20Track.wav", {})) ==
            library::fileKey(fs::path(L"C:/Music/Beat Track.wav")), "Could not decode an escaped local URI.");
    require(library::mediaPath(L"../not-a-track.wav", root).empty(), "Invalid relative Serato path was accepted.");

    const auto modern = root / L"master.sqlite";
    makeSQLite(modern, root);
    const auto before = library::readRecords(modern);
    const auto current = library::load(root);
    require(current.size() == 1 && current[0].name == L"排練" && current[0].songs.size() == 2,
            "SQLite crate tree was not loaded.");
    require(current[0].songs[0].title == L"夜間節拍" && current[0].songs[0].bpm == 123.5 &&
            library::fileKey(current[0].songs[0].file) == library::fileKey(audioFile),
            "SQLite BPM, media path or UTF-8 title was incorrect.");
    require(current[0].songs[1].file.empty(), "Streaming metadata was incorrectly treated as a local audio file.");
    if (testUI) testBrowser(modern, audioFile);
    require(library::readRecords(modern) == before && library::readRecords(crateFile) == crate &&
            library::readRecords(legacyDatabase) == metadata, "Serato source files were changed.");
}

} // namespace

int main(int argc, char** argv) {
    try {
        const bool testUI = argc > 1 && std::string_view(argv[1]) == "--ui";
        testLibrary(testUI);
        std::cout << (testUI ? "Serato native search, BPM column, WinMM preview and import PASS\n" :
                              "Serato SQLite and legacy read-only import model PASS\n");
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
