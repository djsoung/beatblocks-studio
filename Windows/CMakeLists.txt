cmake_minimum_required(VERSION 3.20)
project(BeatBlocksWindows VERSION 0.1.2 LANGUAGES CXX)

add_executable(BeatBlocksAudioSmoke AudioSmoke.cpp)
target_compile_features(BeatBlocksAudioSmoke PRIVATE cxx_std_17)
enable_testing()
add_test(NAME audio-core COMMAND BeatBlocksAudioSmoke)

if(WIN32)
    enable_language(RC)
    set(BEATBLOCKS_JSON_INCLUDE "${CMAKE_BINARY_DIR}/deps" CACHE PATH "Folder containing nlohmann json.hpp 3.12.0")
    if(NOT EXISTS "${BEATBLOCKS_JSON_INCLUDE}/json.hpp")
        file(MAKE_DIRECTORY "${BEATBLOCKS_JSON_INCLUDE}")
        file(DOWNLOAD "https://github.com/nlohmann/json/releases/download/v3.12.0/json.hpp"
            "${BEATBLOCKS_JSON_INCLUDE}/json.hpp"
            EXPECTED_HASH SHA256=aaf127c04cb31c406e5b04a63f1ae89369fccde6d8fa7cdda1ed4f32dfc5de63
            TLS_VERIFY ON TIMEOUT 120)
    endif()
    set(BEATBLOCKS_ONNX_RUNTIME_INCLUDE "${CMAKE_BINARY_DIR}/deps/onnxruntime" CACHE PATH
        "ONNX Runtime 1.24.4 public headers")
    set(ort_headers
        onnxruntime_c_api.h=9ed0d7054a4e74249467365b25b415d36f51a44a6349e2a994a1812e4723d1e2
        onnxruntime_ep_c_api.h=e94ac3490697bdb107844fa9d403952ee7136134132a057eae5c1207b57ce352
        onnxruntime_cxx_api.h=5eb8809db561261210ffcafcf9823873f0603fd799542797b6b728bb3f75e5f6
        onnxruntime_cxx_inline.h=022f4559009a35b157bc05a1aae9a59a2603a17e535d9410a49d0f9187f18039
        onnxruntime_float16.h=88b242845d25981633a0bbd1c148e273cf8bfb016ea3f57c4af41a06530f72b0)
    foreach(entry IN LISTS ort_headers)
        string(REPLACE "=" ";" header_record "${entry}")
        list(GET header_record 0 header_name)
        list(GET header_record 1 header_hash)
        if(NOT EXISTS "${BEATBLOCKS_ONNX_RUNTIME_INCLUDE}/${header_name}")
            file(MAKE_DIRECTORY "${BEATBLOCKS_ONNX_RUNTIME_INCLUDE}")
            file(DOWNLOAD
                "https://raw.githubusercontent.com/microsoft/onnxruntime/v1.24.4/include/onnxruntime/core/session/${header_name}"
                "${BEATBLOCKS_ONNX_RUNTIME_INCLUDE}/${header_name}" EXPECTED_HASH SHA256=${header_hash}
                TLS_VERIFY ON TIMEOUT 30)
        endif()
    endforeach()
    add_executable(BeatBlocksVST3Host ../VST3/BeatBlocksVST3Host.cpp)
    target_include_directories(BeatBlocksVST3Host PRIVATE ../VST3)
    target_compile_features(BeatBlocksVST3Host PRIVATE cxx_std_17)
    target_compile_definitions(BeatBlocksVST3Host PRIVATE UNICODE _UNICODE NOMINMAX _WIN32_WINNT=0x0A00)
    target_link_libraries(BeatBlocksVST3Host PRIVATE ole32)
    if(MINGW)
        target_link_options(BeatBlocksVST3Host PRIVATE -static -municode)
    elseif(MSVC)
        set_property(TARGET BeatBlocksVST3Host PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
        target_compile_options(BeatBlocksVST3Host PRIVATE /utf-8)
    endif()
    foreach(edition IN ITEMS PRO Lite)
        set(target "BeatBlocks${edition}")
        add_executable(${target} WIN32 main.cpp stem_engine.cpp BeatBlocks.rc)
        set_property(TARGET ${target} PROPERTY OUTPUT_NAME "BeatBlocks ${edition}")
        target_include_directories(${target} PRIVATE "${BEATBLOCKS_JSON_INCLUDE}" "${BEATBLOCKS_ONNX_RUNTIME_INCLUDE}"
            "${CMAKE_CURRENT_SOURCE_DIR}")
        target_compile_features(${target} PRIVATE cxx_std_17)
        target_compile_definitions(${target} PRIVATE UNICODE _UNICODE NOMINMAX _WIN32_WINNT=0x0A00)
        if(edition STREQUAL "PRO")
            target_compile_definitions(${target} PRIVATE BEATBLOCKS_WINDOWS_PRO)
        endif()
        target_link_libraries(${target} PRIVATE gdi32 comctl32 comdlg32 shell32 mfplat mfreadwrite mfuuid ole32 uuid winmm)
        if(MINGW)
            target_link_options(${target} PRIVATE -static -municode -Wl,-s)
            if(edition STREQUAL "Lite")
                target_compile_options(${target} PRIVATE -Os)
            endif()
        elseif(MSVC)
            set_property(TARGET ${target} PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
            target_compile_options(${target} PRIVATE /utf-8)
        endif()
    endforeach()
    if(MINGW)
        target_link_options(BeatBlocksAudioSmoke PRIVATE -static)
    elseif(MSVC)
        set_property(TARGET BeatBlocksAudioSmoke PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
        target_compile_options(BeatBlocksAudioSmoke PRIVATE /utf-8)
    endif()
endif()
