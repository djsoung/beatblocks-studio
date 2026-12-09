#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build="$root/build"
work="${BEATBLOCKS_APP_STORE_BUILD_DIR:-$build/AppStore}"
team="${BEATBLOCKS_APP_STORE_TEAM_ID:-}"
bundle_id="${BEATBLOCKS_APP_STORE_BUNDLE_ID:-local.djsoung.beatblocks.lite}"
version="${BEATBLOCKS_APP_STORE_VERSION:-1.0.7}"
build_number="${BEATBLOCKS_APP_STORE_BUILD_NUMBER:-36}"
action="${1:-archive}"
case "$action" in
    prepare|archive) ;;
    *) printf 'Usage: %s [prepare|archive]\n' "$0" >&2; exit 2 ;;
esac
if [[ ! "$bundle_id" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]+$ || ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ||
      ! "$build_number" =~ ^[1-9][0-9]*$ ||
      ( -n "$team" && ! "$team" =~ ^[A-Z0-9]{10}$ ) ]]; then
    printf 'Invalid App Store bundle ID, version, build number, or Apple team ID.\n' >&2
    exit 2
fi

mkdir -p "$work/Inputs/ThirdParty/LAME"
work="$(cd "$work" && pwd)"
stage="$(mktemp -d "$work/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
source "$root/Packaging/build-assets.sh"
source "$root/Packaging/build-lite-stems.sh"

/usr/bin/ditto "$root/Resources/ThirdParty/LAME" "$work/Inputs/ThirdParty/LAME"
build_lame "$work/Inputs/lame" "$work/Inputs/ThirdParty/LAME/lame-3.100.tar.gz"
build_lite_stems "$stage/stem-runtime"
/usr/bin/ditto "$stage/stem-runtime/MacOS/BeatBlocksStem" "$work/Inputs/BeatBlocksStem"
/usr/bin/ditto "$stage/stem-runtime/Frameworks/libonnxruntime.1.24.4.dylib" "$work/Inputs/libonnxruntime.1.24.4.dylib"
/usr/bin/ditto "$stage/stem-runtime/Resources/StemModels" "$work/Inputs/StemModels"
/usr/bin/ditto "$stage/stem-runtime/Resources/ThirdParty/OpenUnmix" "$work/Inputs/ThirdParty/OpenUnmix"
signing_options=()
if [[ -n "$team" ]]; then
    signing_options+=(--options runtime)
fi
for helper in lame BeatBlocksStem; do
    /usr/bin/codesign --force --sign - --identifier "$bundle_id.$helper" \
        ${signing_options[@]+"${signing_options[@]}"} \
        --entitlements "$root/Packaging/AppStore/Helpers.entitlements" "$work/Inputs/$helper"
done
/usr/bin/ditto "$root/LICENSE" "$work/Inputs/BeatBlocks-LICENSE.txt"
/usr/bin/python3 "$root/Packaging/AppStore/generate-project.py" "$work" "$bundle_id" "$version" "$build_number" "$team"
printf 'Xcode project: %s\n' "$work/BeatBlocksStore.xcodeproj"

if [[ "$action" == "archive" ]]; then
    options=()
    if [[ -n "$team" ]]; then
        options+=(-allowProvisioningUpdates)
    fi
    archive="$work/BeatBlocks Studio Lite $version ($build_number).xcarchive"
    /usr/bin/xcodebuild -project "$work/BeatBlocksStore.xcodeproj" -scheme BeatBlocksStore \
        -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$work/DerivedData" \
        -archivePath "$archive" ${options[@]+"${options[@]}"} archive
    app="$archive/Products/Applications/BeatBlocks Studio Lite.app"
    /usr/bin/codesign --verify --deep --strict "$app"
    /usr/bin/lipo "$app/Contents/MacOS/BeatBlocks" -verify_arch arm64
    /usr/bin/lipo "$app/Contents/MacOS/lame" -verify_arch arm64
    test ! -e "$app/Contents/Resources/使用說明.html"
    stem="$app/Contents/MacOS/BeatBlocksStem"
    /usr/bin/lipo "$stem" -verify_arch arm64
    runtime="$app/Contents/Frameworks/libonnxruntime.1.24.4.dylib"
    /usr/bin/lipo "$runtime" -verify_arch arm64
    if [[ -n "$team" ]]; then
        /usr/bin/codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$stem"
        /usr/bin/codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$runtime"
    fi
    /usr/bin/codesign -d --entitlements :- "$stem" 2>/dev/null | \
        /usr/bin/plutil -extract 'com\.apple\.security\.inherit' raw -o - - | /usr/bin/grep -qx true
    for part in bass drums other vocals; do
        test -s "$app/Contents/Resources/StemModels/umxhq_$part.onnx"
    done
    test -s "$app/Contents/Resources/ThirdParty/OpenUnmix/NOTICE.txt"
    test ! -e "$app/Contents/Helpers/Stemd.app"
    test ! -d "$app/Contents/PlugIns"
    printf 'Xcode archive: %s\n' "$archive"
fi
