#pragma once

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <filesystem>
#include <fstream>

namespace bb::vst3Platform {

inline constexpr WORD architecture =
#if defined(_M_ARM64) || defined(__aarch64__)
    IMAGE_FILE_MACHINE_ARM64;
#else
    IMAGE_FILE_MACHINE_AMD64;
#endif

inline bool hasArchitecture(const std::filesystem::path& file, WORD machine) {
    std::ifstream stream(file, std::ios::binary);
    IMAGE_DOS_HEADER dos{};
    if (!stream.read(reinterpret_cast<char*>(&dos), sizeof(dos)) || dos.e_magic != IMAGE_DOS_SIGNATURE ||
        dos.e_lfanew < static_cast<LONG>(sizeof(dos))) return false;
    stream.seekg(dos.e_lfanew);
    DWORD signature = 0;
    IMAGE_FILE_HEADER header{};
    return stream.read(reinterpret_cast<char*>(&signature), sizeof(signature)) &&
        signature == IMAGE_NT_SIGNATURE &&
        stream.read(reinterpret_cast<char*>(&header), sizeof(header)) &&
        header.Machine == machine && (header.Characteristics & IMAGE_FILE_DLL) != 0;
}

inline std::filesystem::path binary(const std::filesystem::path& bundle, WORD machine) {
    std::error_code ignored;
    auto path = bundle;
    if (std::filesystem::is_directory(bundle, ignored)) {
        const auto* architectureDirectory = machine == IMAGE_FILE_MACHINE_ARM64 ? L"arm64-win" : L"x86_64-win";
        path = bundle / L"Contents" / architectureDirectory / bundle.filename();
    }
    return hasArchitecture(path, machine) ? path : std::filesystem::path{};
}

} // namespace bb::vst3Platform
