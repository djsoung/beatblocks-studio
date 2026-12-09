#pragma once

#include "vst3_audio.hpp"
#include "vst3_platform.hpp"
#include "json.hpp"

#include <objbase.h>

#include <algorithm>
#include <charconv>
#include <cmath>
#include <iomanip>
#include <iterator>
#include <limits>
#include <locale>
#include <map>
#include <optional>
#include <set>
#include <utility>
#include <vector>

namespace bb::vst3 {

namespace fs = std::filesystem;
using Json = nlohmann::json;

struct Effect {
    fs::path bundle;
    std::string name;
    std::string classID;
    std::map<std::uint32_t, double> parameterValues;
    bool bypassed = false;
};

struct Parameter {
    std::uint32_t id;
    std::string name;
    std::string units;
    double value;
};

namespace detail {

inline bool extensionIsVST3(const fs::path& path) {
    return _wcsicmp(path.extension().c_str(), L".vst3") == 0;
}

inline fs::path appDirectory() {
    std::wstring path(32768, L'\0');
    const auto length = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
    if (!length || length == path.size()) throw std::runtime_error("找不到 VST3 處理程式的位置。");
    path.resize(length);
    return fs::path(path).parent_path();
}

inline fs::path environmentDirectory(const wchar_t* key) {
    const auto needed = GetEnvironmentVariableW(key, nullptr, 0);
    if (!needed) return {};
    std::wstring value(needed, L'\0');
    const auto size = GetEnvironmentVariableW(key, value.data(), needed);
    if (!size || size >= needed) return {};
    value.resize(size);
    return fs::path(value);
}

inline fs::path installedDirectory(const wchar_t* key, const fs::path& relative) {
    const auto environment = environmentDirectory(key);
    return environment.empty() ? fs::path{} : environment / relative;
}

inline fs::path bundledDirectory() { return appDirectory() / L"PlugIns"; }

inline std::vector<fs::path> bundles() {
    std::vector<fs::path> paths;
    std::set<fs::path> visited;
    const std::vector<fs::path> roots{bundledDirectory(),
        installedDirectory(L"CommonProgramW6432", L"VST3"),
        installedDirectory(L"CommonProgramFiles", L"VST3"),
        installedDirectory(L"LOCALAPPDATA", L"Programs/Common/VST3")};
    for (const auto& root : roots) {
        if (root.empty()) continue;
        std::error_code error;
        const auto canonical = fs::weakly_canonical(root, error);
        if (error || !visited.insert(canonical).second) continue;
        fs::recursive_directory_iterator item(root, fs::directory_options::skip_permission_denied, error);
        for (std::size_t entries = 0; !error && item != fs::recursive_directory_iterator{} && entries < 10000;
             ++entries, item.increment(error)) {
            if (item.depth() >= 8 || extensionIsVST3(item->path())) item.disable_recursion_pending();
            if (extensionIsVST3(item->path())) paths.push_back(item->path());
        }
    }
    return paths;
}

inline fs::path helper(const fs::path& bundle) {
    if (!extensionIsVST3(bundle)) return {};
    const auto folder = appDirectory();
    std::error_code ignored;
    const auto native = vst3Platform::architecture;
    const auto nativeHelper = folder / L"BeatBlocksVST3Host.exe";
    if (fs::is_regular_file(nativeHelper, ignored) && !vst3Platform::binary(bundle, native).empty())
        return nativeHelper;
    const auto x64Helper = folder / L"BeatBlocksVST3Host-x64.exe";
    if (native == IMAGE_FILE_MACHINE_ARM64 && fs::is_regular_file(x64Helper, ignored) &&
        !vst3Platform::binary(bundle, IMAGE_FILE_MACHINE_AMD64).empty()) return x64Helper;
    return {};
}

class WorkDirectory {
    fs::path path_;
public:
    WorkDirectory() {
        GUID guid{};
        wchar_t name[40]{};
        if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, name, 40))
            throw std::runtime_error("無法建立 VST3 暫存工作。");
        path_ = fs::temp_directory_path() / (std::wstring(L"BeatBlocks-VST3-") + name);
        if (!fs::create_directory(path_)) throw std::runtime_error("無法建立 VST3 暫存資料夾。");
    }
    ~WorkDirectory() {
        std::error_code ignored;
        fs::remove_all(path_, ignored);
    }
    WorkDirectory(const WorkDirectory&) = delete;
    WorkDirectory& operator=(const WorkDirectory&) = delete;
    fs::path operator/(const wchar_t* name) const { return path_ / name; }
};

inline std::wstring quote(const std::wstring& argument) {
    std::wstring result = L"\"";
    std::size_t slashes = 0;
    for (const auto ch : argument) {
        if (ch == L'\\') {
            ++slashes;
            continue;
        }
        result.append(ch == L'\"' ? slashes * 2 + 1 : slashes, L'\\');
        result += ch;
        slashes = 0;
    }
    result.append(slashes * 2, L'\\');
    result += L'\"';
    return result;
}

inline std::string resultText(const fs::path& path) {
    std::error_code ignored;
    if (!fs::is_regular_file(path, ignored) || fs::file_size(path, ignored) > 4 * 1024 * 1024)
        return {};
    std::ifstream stream(path, std::ios::binary);
    return {std::istreambuf_iterator<char>(stream), std::istreambuf_iterator<char>()};
}

inline std::string effectName(const Effect& effect) {
    return effect.name.empty() ? effect.bundle.stem().u8string() : effect.name;
}

inline std::string run(const Effect& effect, const wchar_t* action, const fs::path& status,
                       const std::vector<fs::path>& arguments = {}, DWORD timeout = 15000) {
    const auto executable = helper(effect.bundle);
    const auto label = "VST3「" + effectName(effect) + "」";
    if (executable.empty())
        throw std::runtime_error(label + "沒有可用的 Windows 外掛或處理程式。可先旁通此外掛。");
    const std::wstring classID(effect.classID.begin(), effect.classID.end());
    auto command = quote(executable.native()) + L" " + quote(action) + L" " +
        quote(fs::absolute(effect.bundle).native()) + L" " + quote(classID.empty() ? L"-" : classID) +
        L" " + quote(status.native());
    for (const auto& argument : arguments) command += L" " + quote(argument.native());
    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION process{};
    if (!CreateProcessW(executable.c_str(), command.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW,
                        nullptr, executable.parent_path().c_str(), &startup, &process)) {
        throw std::runtime_error(label + "無法啟動處理程式。可先旁通此外掛。");
    }
    CloseHandle(process.hThread);
    const auto wait = WaitForSingleObject(process.hProcess, timeout);
    DWORD statusCode = 0;
    const bool completed = wait == WAIT_OBJECT_0 && GetExitCodeProcess(process.hProcess, &statusCode);
    if (wait != WAIT_OBJECT_0) {
        TerminateProcess(process.hProcess, 1);
        WaitForSingleObject(process.hProcess, 2000);
    }
    CloseHandle(process.hProcess);
    if (wait == WAIT_TIMEOUT)
        throw std::runtime_error(label + "處理逾時。可先旁通此外掛。");
    if (!completed || statusCode != 0) {
        const auto reason = resultText(status);
        throw std::runtime_error(label + "無法完成處理。可先旁通此外掛。" +
            (reason.empty() ? std::string{} : "\n" + reason.substr(0, 600)));
    }
    return resultText(status);
}

inline void writeOverrides(const fs::path& path, const Effect& effect) {
    std::ofstream stream(path, std::ios::binary);
    stream.imbue(std::locale::classic());
    stream << std::setprecision(17);
    if (effect.parameterValues.size() > 2048) throw std::runtime_error("VST3 參數數量超出上限。");
    for (const auto& [id, value] : effect.parameterValues) {
        if (std::isfinite(value)) stream << id << '=' << std::clamp(value, 0.0, 1.0) << '\n';
    }
    stream.close();
    if (!stream) throw std::runtime_error("無法寫入 VST3 參數。");
}

inline std::string stringValue(const Json& value, const char* key) {
    const auto found = value.find(key);
    return found != value.end() && found->is_string() ? found->get<std::string>() : std::string{};
}

} // namespace detail

inline std::vector<Effect> inspect(const fs::path& bundle) {
    detail::WorkDirectory work;
    const auto result = Json::parse(detail::run(Effect{bundle, {}, {}, {}, false}, L"scan", work / L"info.json"));
    if (!result.is_array()) throw std::runtime_error("無法讀取 VST3 效果列表。");
    std::vector<Effect> effects;
    for (const auto& item : result) {
        auto id = detail::stringValue(item, "id");
        auto name = detail::stringValue(item, "name");
        if (!id.empty() && !name.empty())
            effects.push_back({fs::absolute(bundle), std::move(name), std::move(id), {}, false});
    }
    return effects;
}

inline std::vector<Effect> discover() {
    std::vector<Effect> effects;
    for (const auto& bundle : detail::bundles()) {
        if (detail::helper(bundle).empty()) continue;
        try {
            auto entries = inspect(bundle);
            effects.insert(effects.end(), std::make_move_iterator(entries.begin()), std::make_move_iterator(entries.end()));
        } catch (const std::exception&) {
            // An explicit selection can show the full error without blocking discovery.
        }
    }
    std::stable_sort(effects.begin(), effects.end(), [](const Effect& a, const Effect& b) {
        return a.name < b.name;
    });
    return effects;
}

inline std::vector<Parameter> parameters(const Effect& effect) {
    detail::WorkDirectory work;
    const auto settings = work / L"parameters.txt";
    detail::writeOverrides(settings, effect);
    const auto result = Json::parse(detail::run(effect, L"parameters", work / L"info.json",
        {fs::path(L"@" + settings.native())}));
    if (!result.is_array()) throw std::runtime_error("無法讀取 VST3 參數。");
    std::vector<Parameter> values;
    for (const auto& parameter : result) {
        values.push_back({parameter.at("id").get<std::uint32_t>(), detail::stringValue(parameter, "name"),
            detail::stringValue(parameter, "units"), parameter.at("value").get<double>()});
    }
    return values;
}

inline AudioBuffer process(const AudioBuffer& input, const Effect& effect) {
    if (effect.bypassed || input.frames() == 0) return input;
    detail::WorkDirectory work;
    const auto source = work / L"input.bin";
    const auto destination = work / L"output.bin";
    const auto settings = work / L"parameters.txt";
    detail::writeOverrides(settings, effect);
    vst3Audio::writeInput(source, input);
    detail::run(effect, L"render", work / L"status.txt",
        {source, destination, fs::path(L"@" + settings.native())}, 300000);
    return vst3Audio::readOutput(destination, input);
}

inline std::optional<Effect> effectFromJson(const Json& effect) {
    const auto vst = effect.find("vst3");
    if (vst == effect.end() || !vst->is_object()) return {};
    const auto unit = vst->find("_0");
    if (unit == vst->end() || !unit->is_object()) return {};
    const auto saved = detail::stringValue(*unit, "bundlePath");
    if (saved.empty()) return {};
    constexpr auto prefix = "bundled:";
    const auto relative = saved.rfind(prefix, 0) == 0 ? saved.substr(8) : std::string{};
    if (!relative.empty() && fs::u8path(relative).filename() != fs::u8path(relative)) return {};
    auto bundle = relative.empty() ? fs::u8path(saved) : detail::bundledDirectory() / fs::u8path(relative);
    std::error_code ignored;
    if (relative.empty() && !fs::exists(bundle, ignored)) {
        for (const auto& found : detail::bundles()) {
            if (_wcsicmp(found.filename().c_str(), bundle.filename().c_str()) == 0) {
                bundle = found;
                break;
            }
        }
    }
    const auto bypassed = unit->find("bypassed");
    Effect result{std::move(bundle), detail::stringValue(*unit, "name"),
        detail::stringValue(*unit, "classID"), {},
        bypassed != unit->end() && bypassed->is_boolean() && bypassed->get<bool>()};
    const auto values = unit->find("parameterValues");
    if (values != unit->end() && values->is_array()) {
        // Swift encodes dictionaries keyed by UInt32 as alternating keys and values.
        for (std::size_t index = 0; index + 1 < values->size(); index += 2) {
            const auto& key = values->at(index);
            const auto& value = values->at(index + 1);
            if (key.is_number_unsigned() && key.get<std::uint64_t>() <= UINT32_MAX && value.is_number()) {
                const auto normalized = value.get<double>();
                if (std::isfinite(normalized))
                    result.parameterValues.emplace(key.get<std::uint32_t>(), std::clamp(normalized, 0.0, 1.0));
            }
        }
    } else if (values != unit->end() && values->is_object()) {
        for (auto value = values->begin(); value != values->end(); ++value) {
            std::uint32_t id;
            const auto* start = value.key().data();
            const auto* end = start + value.key().size();
            const auto parsed = std::from_chars(start, end, id);
            if (parsed.ec == std::errc{} && parsed.ptr == end && value->is_number()) {
                const auto normalized = value->get<double>();
                if (std::isfinite(normalized)) result.parameterValues.emplace(id, std::clamp(normalized, 0.0, 1.0));
            }
        }
    }
    return result;
}

inline Json effectToJson(const Effect& effect) {
    const auto path = effect.bundle.parent_path() == detail::bundledDirectory()
        ? "bundled:" + effect.bundle.filename().u8string() : effect.bundle.u8string();
    Json values = Json::array();
    for (const auto& [id, value] : effect.parameterValues) {
        values.push_back(id);
        values.push_back(value);
    }
    Json unit{{"bundlePath", path}, {"name", effect.name}, {"parameterValues", std::move(values)},
        {"bypassed", effect.bypassed}};
    if (!effect.classID.empty()) unit["classID"] = effect.classID;
    return {{"vst3", {{"_0", std::move(unit)}}}};
}

} // namespace bb::vst3
