#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
build="$root/build"
edition="${1:-pro}"
case "$edition" in
    pro)
        product="BeatBlocks Studio PRO"
        bundle_identifier="local.djsoung.beatblocks"
        session_rank="Owner"
        edition_flag="BEATBLOCKS_PRO"
        version="1.0.6"
        build_number="37"
        optimization=(-O)
        ;;
    lite)
        product="BeatBlocks Studio Lite"
        bundle_identifier="local.djsoung.beatblocks.lite"
        session_rank="Alternate"
        edition_flag="BEATBLOCKS_LITE"
        version="1.0.8"
        build_number="39"
        optimization=(-Osize -whole-module-optimization -Xlinker -dead_strip)
        ;;
    *)
        printf 'Usage: %s [pro|lite]\n' "$0" >&2
        exit 2
        ;;
esac
app="$build/$product.app"
mkdir -p "$build"
stage="$(mktemp -d "$build/.staging.XXXXXX")"
stemd_mount=""
cleanup() {
    if [[ -n "$stemd_mount" ]]; then
        /usr/bin/hdiutil detach "$stemd_mount" -quiet || /usr/bin/hdiutil detach "$stemd_mount" -force -quiet || return 1
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
bundle="$stage/$product.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Helpers" "$bundle/Contents/Resources"

source "$root/Packaging/build-assets.sh"

if [[ "$edition" == "lite" ]]; then
    source "$root/Packaging/build-lite-stems.sh"
    build_lite_stems "$bundle/Contents"
    /usr/bin/codesign --force --sign - "$bundle/Contents/Frameworks/libonnxruntime.1.24.4.dylib"
    /usr/bin/codesign --force --sign - "$bundle/Contents/MacOS/BeatBlocksStem"
fi

if [[ "$edition" == "pro" ]]; then
    mkdir -p "$bundle/Contents/Resources/StemModels"
    stemd_version="0.3.0"
    stemd_dmg="stemd-${stemd_version}-macos-arm64.dmg"
    stemd_sha256="990f37b6be342e5efcd4922a05aba50e26459bb5e1c9ca90d34a946744763e9e"
    stemd_url="https://github.com/nsaintot/stemd/releases/download/v${stemd_version}/${stemd_dmg}"
    stemd_requirement='anchor apple generic and identifier "io.nasper.stemd" and certificate leaf[subject.OU] = "3QUDHQZFS7"'
    stemd_model="stemd_roformer.safetensors"
    stemd_model_sha256="ce3802b634d04d955626cffe038ec5ac8f26ef1c90f3d4cfe5ac542ad6da4b37"
    stemd_model_url="https://github.com/nsaintot/stemd/releases/download/models-v3/$stemd_model"

    verify_stemd_app() {
        local candidate="$1"
        local candidate_version
        candidate_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$candidate/Contents/Info.plist")" || return 1
        if [[ "$candidate_version" != "$stemd_version" ]]; then
            printf 'Expected Stemd %s, found %s at %s\n' "$stemd_version" "$candidate_version" "$candidate" >&2
            return 1
        fi
        /usr/bin/lipo "$candidate/Contents/MacOS/stemd" -verify_arch arm64 &&
            /usr/bin/codesign --verify --strict --deep -R="$stemd_requirement" "$candidate"
    }

    stemd_source="${BEATBLOCKS_STEMD_APP:-}"
    if [[ -z "$stemd_source" ]]; then
        stemd_image="$(download_release_asset "$build/.stemd" "$stemd_dmg" "$stemd_url" "$stemd_sha256")"
        mount_point="$stage/stemd-mounted"
        mkdir -p "$mount_point"
        /usr/bin/hdiutil attach "$stemd_image" -readonly -nobrowse -noautoopen -mountpoint "$mount_point" -quiet
        stemd_mount="$mount_point"
        stemd_source="$stemd_mount/Stemd.app"
    fi

    stemd_bundle="$bundle/Contents/Helpers/Stemd.app"
    verify_stemd_app "$stemd_source"
    /usr/bin/ditto "$stemd_source" "$stemd_bundle"
    verify_stemd_app "$stemd_bundle"
    if [[ -n "$stemd_mount" ]]; then
        /usr/bin/hdiutil detach "$stemd_mount" -quiet
        stemd_mount=""
    fi

    stemd_model_source="${BEATBLOCKS_STEMD_MODEL:-}"
    if [[ -z "$stemd_model_source" ]]; then
        stemd_model_source="$(download_release_asset "$build/.stemd" "$stemd_model" "$stemd_model_url" "$stemd_model_sha256")"
    fi
    stemd_model_path="$bundle/Contents/Resources/StemModels/$stemd_model"
    /usr/bin/ditto "$stemd_model_source" "$stemd_model_path"
    if ! verify_release_asset "$stemd_model_path" "$stemd_model_sha256"; then
        printf 'Stemd Quality model checksum did not match: %s\n' "$stemd_model_source" >&2
        exit 1
    fi

    mda_source="${BEATBLOCKS_MDA_VST3:-}"
    if [[ -n "$mda_source" ]]; then
        /usr/bin/codesign --verify --strict --deep "$mda_source"
    else
        if ! command -v cmake >/dev/null; then
            printf 'CMake 3.25 or newer is required to build the bundled MDA VST3 effects.\n' >&2
            exit 1
        fi
        vst3_sdk_tag="v3.8.0_build_66"
        vst3_sdk_commit="9fad9770f2ae8542ab1a548a68c1ad1ac690abe0"
        vst3_sdk="$stage/vst3sdk"
        /usr/bin/git clone --quiet --depth 1 --branch "$vst3_sdk_tag" https://github.com/steinbergmedia/vst3sdk.git "$vst3_sdk"
        if [[ "$(/usr/bin/git -C "$vst3_sdk" rev-parse HEAD)" != "$vst3_sdk_commit" ]]; then
            printf 'The VST3 SDK source commit did not match.\n' >&2
            exit 1
        fi
        /usr/bin/git -C "$vst3_sdk" submodule update --init --depth 1 -- base cmake pluginterfaces public.sdk >&2
        cmake -S "$vst3_sdk" -B "$stage/mda-build" -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
            -DSMTG_ENABLE_VSTGUI_SUPPORT=OFF -DSMTG_ENABLE_VST3_HOSTING_EXAMPLES=OFF \
            -DSMTG_RUN_VST_VALIDATOR=OFF -DSMTG_CREATE_PLUGIN_LINK=OFF \
            -DSMTG_MDA_VST3_VST2_COMPATIBLE=OFF >&2
        cmake --build "$stage/mda-build" --config Release --target mda-vst3 --parallel 4 >&2
        mda_source="$stage/mda-build/VST3/Release/mda-vst3.vst3"
    fi

    mda_bundle="$bundle/Contents/PlugIns/mda-vst3.vst3"
    mkdir -p "$bundle/Contents/PlugIns"
    /usr/bin/ditto "$mda_source" "$mda_bundle"
    test -s "$mda_bundle/Contents/Resources/moduleinfo.json"
    /usr/bin/lipo "$mda_bundle/Contents/MacOS/mda-vst3" -verify_arch arm64
    /usr/bin/codesign --force --sign - "$mda_bundle"
    /usr/bin/codesign --verify --strict --deep "$mda_bundle"
fi

mkdir -p "$bundle/Contents/Resources/ThirdParty/LAME"
lame_binary="$bundle/Contents/Helpers/lame"
build_lame "$lame_binary" "$bundle/Contents/Resources/ThirdParty/LAME/lame-3.100.tar.gz"
/usr/bin/codesign --force --sign - "$lame_binary"

/usr/bin/swiftc -swift-version 5 "${optimization[@]}" -target arm64-apple-macosx14.0 \
    -D "$edition_flag" -parse-as-library -module-name BeatBlocks "$root"/Sources/*.swift \
    -o "$bundle/Contents/MacOS/BeatBlocks"

if [[ "$edition" == "pro" ]]; then
    /usr/bin/clang++ -std=c++17 -O2 -arch arm64 -mmacosx-version-min=14.0 -I "$root/VST3" \
        "$root/VST3/BeatBlocksVST3Host.cpp" -framework AudioToolbox -framework CoreFoundation \
        -o "$bundle/Contents/MacOS/BeatBlocksVST3Host"
    /usr/bin/codesign --force --sign - "$bundle/Contents/MacOS/BeatBlocksVST3Host"
    /usr/bin/ditto "$root/VST3/pluginterfaces/LICENSE.txt" "$bundle/Contents/Resources/Steinberg-VST3-LICENSE.txt"
fi

if [[ -d "$root/Resources" ]]; then
    if [[ "$edition" == "pro" ]]; then
        /usr/bin/ditto "$root/Resources" "$bundle/Contents/Resources"
        /usr/bin/ditto "$root/Packaging/PROAppIcon.icns" "$bundle/Contents/Resources/AppIcon.icns"
    else
        for resource in "$root"/Resources/*; do
            [[ "${resource##*/}" == "ThirdParty" ]] && continue
            /usr/bin/ditto "$resource" "$bundle/Contents/Resources/${resource##*/}"
        done
        /usr/bin/ditto "$root/Resources/ThirdParty/LAME" "$bundle/Contents/Resources/ThirdParty/LAME"
    fi
fi
/usr/bin/sed -e "/^<html /s/data-edition=\"pro\"/data-edition=\"$edition\"/" \
    -e "s/BeatBlocks Studio PRO/$product/g" \
    "$root/docs/index.html" > "$bundle/Contents/Resources/使用說明.html"
chmod 644 "$bundle/Contents/Resources/dj-soung-logo.png"
/usr/bin/ditto "$root/LICENSE" "$bundle/Contents/Resources/BeatBlocks-LICENSE.txt"
cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh-Hant-TW</string>
    <key>CFBundleLocalizations</key><array><string>zh-Hant-TW</string><string>en</string></array>
    <key>CFBundleDisplayName</key><string>$product</string>
    <key>CFBundleExecutable</key><string>BeatBlocks</string>
    <key>CFBundleIdentifier</key><string>$bundle_identifier</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$product</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build_number</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>BeatBlocks Studio Session</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>$session_rank</string>
            <key>LSItemContentTypes</key><array><string>local.djsoung.beatblocks.session</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Adobe Audition Session</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key><array><string>local.djsoung.beatblocks.audition-session</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Audio File</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.microsoft.waveform-audio</string>
                <string>public.mp3</string>
                <string>public.aiff-audio</string>
                <string>com.apple.m4a-audio</string>
                <string>public.aac-audio</string>
                <string>org.xiph.flac</string>
                <string>com.apple.coreaudio-format</string>
            </array>
        </dict>
    </array>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>local.djsoung.beatblocks.session</string>
            <key>UTTypeDescription</key><string>BeatBlocks Studio Session</string>
            <key>UTTypeConformsTo</key><array><string>public.json</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key><array><string>beatblocks</string></array>
            </dict>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>local.djsoung.beatblocks.audition-session</string>
            <key>UTTypeDescription</key><string>Adobe Audition Session</string>
            <key>UTTypeConformsTo</key><array><string>public.xml</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key><array><string>sesx</string></array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

if [[ -f "$bundle/Contents/Resources/AppIcon.icns" ]]; then
    /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' "$bundle/Contents/Info.plist"
fi
/usr/bin/plutil -lint "$bundle/Contents/Info.plist" >/dev/null
# Preserve the vendor signature on the embedded Stemd app.
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict --deep "$bundle"

if [[ -e "$app" ]]; then
    mv "$app" "$stage/previous.app"
    if ! mv "$bundle" "$app"; then
        mv "$stage/previous.app" "$app"
        exit 1
    fi
else
    mv "$bundle" "$app"
fi
printf '%s\n' "$app"
