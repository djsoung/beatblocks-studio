#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build="$root/build"
work="${BEATBLOCKS_APP_STORE_BUILD_DIR:-$build/AppStore}"
team="${BEATBLOCKS_APP_STORE_TEAM_ID:-}"
bundle_id="${BEATBLOCKS_APP_STORE_BUNDLE_ID:-local.djsoung.beatblocks.lite}"
build_number="${BEATBLOCKS_APP_STORE_BUILD_NUMBER:-33}"
action="${1:-archive}"
case "$action" in
    prepare|archive) ;;
    *) printf 'Usage: %s [prepare|archive]\n' "$0" >&2; exit 2 ;;
esac
if [[ ! "$bundle_id" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]+$ || ! "$build_number" =~ ^[1-9][0-9]*$ ||
      ( -n "$team" && ! "$team" =~ ^[A-Z0-9]{10}$ ) ]]; then
    printf 'Invalid App Store bundle ID, build number, or Apple team ID.\n' >&2
    exit 2
fi

mkdir -p "$work/Inputs/ThirdParty/LAME"
work="$(cd "$work" && pwd)"
stage="$(mktemp -d "$work/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
source "$root/Packaging/build-assets.sh"

/usr/bin/ditto "$root/Resources/ThirdParty/LAME" "$work/Inputs/ThirdParty/LAME"
build_lame "$work/Inputs/lame" "$work/Inputs/ThirdParty/LAME/lame-3.100.tar.gz"
/usr/bin/codesign --force --sign - --identifier "$bundle_id.lame" --options runtime \
    --entitlements "$root/Packaging/AppStore/LAME.entitlements" "$work/Inputs/lame"
/usr/bin/ditto "$root/LICENSE" "$work/Inputs/BeatBlocks-LICENSE.txt"
/usr/bin/python3 "$root/Packaging/AppStore/generate-project.py" "$work" "$bundle_id" "$build_number" "$team"
printf 'Xcode project: %s\n' "$work/BeatBlocksStore.xcodeproj"

if [[ "$action" == "archive" ]]; then
    options=()
    if [[ -n "$team" ]]; then
        options+=(-allowProvisioningUpdates)
    fi
    archive="$work/BeatBlocks Studio Lite 1.0.2 ($build_number).xcarchive"
    /usr/bin/xcodebuild -project "$work/BeatBlocksStore.xcodeproj" -scheme BeatBlocksStore \
        -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$work/DerivedData" \
        -archivePath "$archive" ${options[@]+"${options[@]}"} archive
    app="$archive/Products/Applications/BeatBlocks Studio Lite.app"
    /usr/bin/codesign --verify --deep --strict "$app"
    /usr/bin/lipo "$app/Contents/MacOS/BeatBlocks" -verify_arch arm64
    /usr/bin/lipo "$app/Contents/MacOS/lame" -verify_arch arm64
    test ! -e "$app/Contents/Resources/使用說明.html"
    test ! -e "$app/Contents/Resources/StemModels"
    test ! -d "$app/Contents/PlugIns"
    printf 'Xcode archive: %s\n' "$archive"
fi
