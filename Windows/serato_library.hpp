#pragma once

#include <windows.h>
#include <shlobj.h>

#include <algorithm>
#include <cwchar>
#include <cwctype>
#include <exception>
#include <memory>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

namespace bb::serato {
namespace fs = std::filesystem;

struct Song {
    std::wstring title;
    std::wstring artist;
    double bpm = 0;
    fs::path file;
};

struct Crate {
    std::wstring name;
    std::vector<Song> songs;
};

inline std::wstring utf16(std::string_view bytes, UINT page = CP_UTF8) {
    if (bytes.empty()) return {};
    const auto n = static_cast<int>(bytes.size());
    const auto count = MultiByteToWideChar(page, MB_ERR_INVALID_CHARS, bytes.data(), n, nullptr, 0);
    std::wstring result(count, L'\0');
    if (count) MultiByteToWideChar(page, MB_ERR_INVALID_CHARS, bytes.data(), n, result.data(), count);
    return result;
}

inline std::wstring metadata(std::string_view input) {
    if (input.size() % 2 != 0) return {};
    std::wstring result;
    for (size_t i = 0; i < input.size(); i += 2) {
        const auto character = static_cast<wchar_t>((static_cast<unsigned char>(input[i]) << 8) |
                                                    static_cast<unsigned char>(input[i + 1]));
        if (character == 0) return {};
        if (character != 0xFEFF || i) result.push_back(character);
    }
    return result;
}

inline void records(std::string_view bytes,
                    const std::function<void(std::string_view, std::string_view)>& visit) {
    while (!bytes.empty()) {
        if (bytes.size() < 8) throw std::runtime_error("Serato 檔案的記錄不完整。");
        size_t size = 0;
        for (size_t offset = 4; offset < 8; ++offset)
            size = (size << 8) | static_cast<unsigned char>(bytes[offset]);
        if (size > bytes.size() - 8) throw std::runtime_error("Serato 檔案的標籤長度無效。");
        visit(bytes.substr(0, 4), bytes.substr(8, size));
        bytes.remove_prefix(8 + size);
    }
}

inline std::string readRecords(const fs::path& file) {
    std::ifstream stream(file, std::ios::binary | std::ios::ate);
    const auto length = stream.tellg();
    if (length < 0 || length > 128ll * 1024 * 1024)
        throw std::runtime_error("無法讀取 Serato 檔案，或檔案已超過 128 MiB。");
    std::string result(static_cast<size_t>(length), '\0');
    stream.seekg(0);
    if (!stream.read(result.data(), length)) throw std::runtime_error("無法讀取完整的 Serato 檔案。");
    return result;
}

inline double bpmFrom(const std::wstring& text) {
    wchar_t* end = nullptr;
    const auto tempo = std::wcstod(text.c_str(), &end);
    while (end && std::iswspace(*end)) ++end;
    return end && *end == 0 && std::isfinite(tempo) && tempo > 0 && tempo <= 999 ? tempo : 0;
}

inline bool nameMatches(const fs::path& path, const wchar_t* expected) {
    return _wcsicmp(path.c_str(), expected) == 0;
}

inline std::wstring localFileURL(std::wstring text) {
    if (text.rfind(L"file://", 0) != 0) return text;
    text.erase(0, 7);
    if (text.rfind(L"localhost/", 0) == 0) text.erase(0, 9);
    if (!text.empty() && text.front() == L'/' && text.size() >= 3 && text[2] == L':') text.erase(0, 1);
    if (!text.empty() && text.front() != L'/' && (text.size() < 2 || text[1] != L':'))
        text.insert(0, L"//");
    const auto hex = [](wchar_t c) {
        if (c >= L'0' && c <= L'9') return static_cast<int>(c - L'0');
        if (c >= L'a' && c <= L'f') return static_cast<int>(c - L'a' + 10);
        if (c >= L'A' && c <= L'F') return static_cast<int>(c - L'A' + 10);
        return -1;
    };
    std::wstring result;
    for (size_t i = 0; i < text.size();) {
        if (text[i] != L'%') {
            result.push_back(text[i++]);
            continue;
        }
        std::string bytes;
        while (i < text.size() && text[i] == L'%') {
            if (i + 2 >= text.size()) return {};
            const int high = hex(text[i + 1]);
            const int low = hex(text[i + 2]);
            if (high < 0 || low < 0 || (high == 0 && low == 0)) return {};
            bytes.push_back(static_cast<char>(high * 16 + low));
            i += 3;
        }
        const auto decoded = utf16(bytes);
        if (decoded.empty()) return {};
        result += decoded;
    }
    return result;
}

inline fs::path mediaPath(std::wstring text, const fs::path& location) {
    text = localFileURL(std::move(text));
    if (text.find(L'\0') != std::wstring::npos || text.empty()) return {};
    fs::path file(text);
    for (const auto& part : file) if (part == L".." || part == L".") return {};
    if (file.is_absolute()) return file;
    if (file.has_root_directory()) file = file.relative_path();
    if (file.has_root_name()) return {};
    return location / file;
}

inline fs::path legacyMediaPath(std::wstring text, const fs::path& location) {
    const auto path = mediaPath(text, location.root_path());
    if (path.empty() || location == location.root_path()) return path;
    std::error_code error;
    if (fs::is_regular_file(path, error)) return path;
    return mediaPath(std::move(text), location);
}

inline std::wstring fileKey(fs::path file) {
    auto key = file.lexically_normal().make_preferred().wstring();
    if (!key.empty()) CharLowerBuffW(key.data(), static_cast<DWORD>(key.size()));
    return key;
}

inline std::vector<Crate> loadLegacy(const fs::path& selected) {
    const bool one = nameMatches(selected.extension(), L".crate");
    const auto cratesDir = one ? selected.parent_path() :
        nameMatches(selected.filename(), L"Subcrates") ? selected : selected / L"Subcrates";
    const auto root = cratesDir.parent_path();
    std::map<std::wstring, Song> library;
    const auto database = root / L"database V2";
    std::error_code error;
    if (fs::is_regular_file(database, error)) {
        const auto bytes = readRecords(database);
        records(bytes, [&](auto tag, auto track) {
            if (tag != "otrk") return;
            Song song;
            records(track, [&](auto field, auto data) {
                if (field == "pfil") song.file = legacyMediaPath(metadata(data), root.parent_path());
                if (field == "tsng") song.title = metadata(data);
                if (field == "tart") song.artist = metadata(data);
                if (field == "tbpm") song.bpm = bpmFrom(metadata(data));
            });
            if (!song.file.empty()) library.emplace(fileKey(song.file), std::move(song));
        });
    }
    std::vector<fs::path> files;
    if (one) files.push_back(selected);
    else {
        for (const auto& entry : fs::directory_iterator(cratesDir))
            if (entry.is_regular_file() && nameMatches(entry.path().extension(), L".crate")) files.push_back(entry.path());
        std::sort(files.begin(), files.end());
    }
    std::vector<Crate> crates;
    for (const auto& file : files) {
        Crate crate{file.stem().wstring(), {}};
        for (size_t split = 0; (split = crate.name.find(L"%%", split)) != std::wstring::npos; split += 3)
            crate.name.replace(split, 2, L" / ");
        const auto bytes = readRecords(file);
        records(bytes, [&](auto tag, auto track) {
            if (tag != "otrk") return;
            records(track, [&](auto field, auto data) {
                if (field != "ptrk") return;
                auto path = legacyMediaPath(metadata(data), root.parent_path());
                if (path.empty()) return;
                const auto info = library.find(fileKey(path));
                if (info != library.end()) crate.songs.push_back(info->second);
                else crate.songs.push_back({path.stem().wstring(), {}, 0, std::move(path)});
            });
        });
        crates.push_back(std::move(crate));
    }
    return crates;
}

class Database {
    HMODULE module_ = LoadLibraryExW(L"winsqlite3.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    void* db_ = nullptr;
    using Callback = int (*)(void*, int, char**, char**);
    int (*exec_)(void*, const char*, Callback, void*, char**) = nullptr;
    int (*close_)(void*) = nullptr;
public:
    explicit Database(const fs::path& file) {
        if (!module_) throw std::runtime_error("Windows 缺少 SQLite 元件。可以選用 .crate 歌單。");
        auto open = reinterpret_cast<int (*)(const char*, void**, int, const char*)>(GetProcAddress(module_, "sqlite3_open_v2"));
        exec_ = reinterpret_cast<decltype(exec_)>(GetProcAddress(module_, "sqlite3_exec"));
        close_ = reinterpret_cast<decltype(close_)>(GetProcAddress(module_, "sqlite3_close"));
        constexpr int readOnly = 1;
        if (!open || !exec_ || !close_ || open(file.u8string().c_str(), &db_, readOnly, nullptr) != 0) {
            if (db_ && close_) close_(db_);
            FreeLibrary(module_);
            throw std::runtime_error("無法以唯讀模式開啟 Serato 曲庫。");
        }
    }
    Database(const Database&) = delete;
    Database& operator=(const Database&) = delete;
    ~Database() { close_(db_); FreeLibrary(module_); }

    bool query(const std::string& sql, const std::function<void(char**)>& callback) const {
        struct Result {
            const std::function<void(char**)>& callback;
            std::exception_ptr error;
        } result{callback, {}};
        const auto status = exec_(db_, sql.c_str(), [](void* context, int, char** values, char**) {
            auto& record = *static_cast<Result*>(context);
            try { record.callback(values); }
            catch (...) { record.error = std::current_exception(); return 1; }
            return 0;
        }, &result, nullptr);
        if (result.error) std::rethrow_exception(result.error);
        return status == 0;
    }
};

inline std::vector<Crate> loadSQLite(const fs::path& file) {
    Database db(file);
    std::vector<Crate> crates;
    bool hasBPM = false;
    db.query("PRAGMA table_info(asset)", [&](char** row) {
        if (row[1] && _stricmp(row[1], "bpm") == 0) hasBPM = true;
    });
    const auto text = [](const char* value) { return value ? utf16(value) : std::wstring{}; };
    auto* crate = static_cast<Crate*>(nullptr);
    std::string previous;
    const std::string sql = R"SQL(
        WITH RECURSIVE tree(id, kind, space, name, ordering, depth) AS (
            SELECT c.id, c.type, c.space_id, '', '', 0
            FROM container c JOIN space s ON s.id = c.space_id
            WHERE s.name = 'Serato Library' AND c.parent_id = 0 AND c.type = 0
            UNION ALL
            SELECT c.id, c.type, c.space_id,
                   CASE WHEN length(t.name) = 0 THEN coalesce(c.name, '') ELSE t.name || ' / ' || coalesce(c.name, '') END,
                   t.ordering || printf('%020lld-%020lld/', c.list_order, c.id), t.depth + 1
            FROM container c JOIN tree t ON c.parent_id = t.id AND c.space_id = t.space
            WHERE t.depth < 64
        )
        SELECT lc.id, t.name, a.name, a.artist, a.portable_id, coalesce(a.third_party_type, 0),
               l.path, ca.id, )SQL" + std::string(hasBPM ? "a.bpm" : "NULL") + R"SQL(
        FROM tree t JOIN location_container lc ON lc.container_id = t.id
        LEFT JOIN container_asset ca ON ca.location_container_id = lc.id
        LEFT JOIN asset a ON a.id = ca.asset_id
        LEFT JOIN location l ON l.id = a.location_id
        WHERE t.kind = 1
        ORDER BY t.ordering, lc.id, ca.list_order, ca.id
        LIMIT 1000000
        )SQL";
    if (!db.query(sql, [&](char** row) {
        if (!row[0]) return;
        if (previous != row[0]) {
            previous = row[0];
            crates.push_back({text(row[1]), {}});
            crate = &crates.back();
        }
        if (!row[7]) return;
        const auto hint = mediaPath(text(row[6]), file.parent_path());
        const auto root = hint.empty() ? file.parent_path().root_path() : hint;
        auto path = row[5] && std::string_view(row[5]) == "0" ? mediaPath(text(row[4]), root) : fs::path{};
        auto title = text(row[2]);
        if (title.empty()) title = path.stem().wstring();
        crate->songs.push_back({std::move(title), text(row[3]), bpmFrom(text(row[8])), std::move(path)});
    })) throw std::runtime_error("這個 SQLite 檔案沒有可讀取的 Serato 歌單。");
    return crates;
}

inline fs::path knownFolder(REFKNOWNFOLDERID id) {
    PWSTR folder = nullptr;
    if (FAILED(SHGetKnownFolderPath(id, 0, nullptr, &folder))) return {};
    std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> owned(folder, CoTaskMemFree);
    return fs::path(owned.get());
}

inline fs::path defaultFolder() {
    std::error_code error;
    const auto applicationData = knownFolder(FOLDERID_LocalAppData);
    const auto modern = applicationData / L"Serato" / L"Library" / L"master.sqlite";
    if (!applicationData.empty() && fs::is_regular_file(modern, error)) return modern.parent_path();
    const auto music = knownFolder(FOLDERID_Music);
    return music.empty() ? fs::path{} : music / L"_Serato_";
}

inline std::vector<Crate> load(const fs::path& path) {
    if (nameMatches(path.extension(), L".sqlite")) return loadSQLite(path);
    if (nameMatches(path.extension(), L".crate")) return loadLegacy(path);
    const auto folder = nameMatches(path.filename(), L"database V2") ? path.parent_path() : path;
    std::error_code error;
    for (const auto& directory : {folder, folder / L"Library", folder / L"_Serato_" / L"Library"}) {
        const auto master = directory / L"master.sqlite";
        if (fs::is_regular_file(master, error)) return loadSQLite(master);
    }
    if (nameMatches(folder.filename(), L"Subcrates") && fs::is_directory(folder, error)) return loadLegacy(folder);
    if (fs::is_directory(folder / L"Subcrates", error)) return loadLegacy(folder);
    if (fs::is_directory(folder / L"_Serato_" / L"Subcrates", error)) return loadLegacy(folder / L"_Serato_");
    return {};
}
} // namespace bb::serato
