#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
build="$root/build"
product="BeatBlocks Studio"
app="$build/$product.app"
mkdir -p "$build"
stage="$(mktemp -d "$build/.staging.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/$product.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"

/usr/bin/swiftc -swift-version 5 -O -target arm64-apple-macosx14.0 \
    -parse-as-library -module-name BeatBlocks "$root"/Sources/*.swift \
    -o "$bundle/Contents/MacOS/BeatBlocks"

/usr/bin/clang++ -std=c++17 -O2 -arch arm64 -mmacosx-version-min=14.0 -I "$root/VST3" \
    "$root/VST3/BeatBlocksVST3Host.cpp" -framework AudioToolbox -framework CoreFoundation \
    -o "$bundle/Contents/MacOS/BeatBlocksVST3Host"
/usr/bin/codesign --force --sign - "$bundle/Contents/MacOS/BeatBlocksVST3Host"
/usr/bin/ditto "$root/VST3/pluginterfaces/LICENSE.txt" "$bundle/Contents/Resources/Steinberg-VST3-LICENSE.txt"

if [[ -d "$root/Resources" ]]; then
    /usr/bin/ditto "$root/Resources" "$bundle/Contents/Resources"
fi
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh-Hant-TW</string>
    <key>CFBundleLocalizations</key><array><string>zh-Hant-TW</string><string>en</string></array>
    <key>CFBundleDisplayName</key><string>BeatBlocks Studio</string>
    <key>CFBundleExecutable</key><string>BeatBlocks</string>
    <key>CFBundleIdentifier</key><string>local.djsoung.beatblocks</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>BeatBlocks Studio</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.9.2</string>
    <key>CFBundleVersion</key><string>14</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>BeatBlocks Studio Session</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>LSItemContentTypes</key><array><string>local.djsoung.beatblocks.session</string></array>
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
</dict>
</plist>
PLIST

if [[ -f "$bundle/Contents/Resources/AppIcon.icns" ]]; then
    /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' "$bundle/Contents/Info.plist"
fi
/usr/bin/plutil -lint "$bundle/Contents/Info.plist" >/dev/null
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"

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
