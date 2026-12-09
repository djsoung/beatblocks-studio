#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
check="$(mktemp -d "${TMPDIR:-/tmp}/BeatBlocks-check.XXXXXX")"
trap 'rm -rf "$check"' EXIT
bundle="$check/BeatBlocksChecks.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources/en.lproj" "$check/tmp"
cp "$root/Resources/en.lproj/Localizable.strings" "$bundle/Contents/Resources/en.lproj/"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>BeatBlocksChecks</string>
  <key>CFBundleIdentifier</key><string>studio.beatblocks.engine-checks</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict>
</plist>
PLIST

compiler_args=(-swift-version 5 -O -target arm64-apple-macosx14.0 -parse-as-library)
case "${1:-}" in
    --lite-stems) compiler_args+=(-D BEATBLOCKS_LITE) ;;
    --store-lite-stems) compiler_args+=(-D BEATBLOCKS_LITE -D BEATBLOCKS_MAC_APP_STORE) ;;
esac
if [[ -n "${BEATBLOCKS_LITE_STEM_APP:-}" ]]; then
    contents="${BEATBLOCKS_LITE_STEM_APP}/Contents"
    /usr/bin/ditto "$contents/MacOS/BeatBlocksStem" "$bundle/Contents/MacOS/BeatBlocksStem"
    /usr/bin/ditto "$contents/Frameworks" "$bundle/Contents/Frameworks"
    /usr/bin/ditto "$contents/Resources/StemModels" "$bundle/Contents/Resources/StemModels"
fi

/usr/bin/swiftc "${compiler_args[@]}" \
    "$root/Sources/AudioIO.swift" "$root/Sources/AudioOutputPicker.swift" "$root/Sources/SongAnalyzer.swift" \
    "$root/Sources/BuildEdition.swift" \
    "$root/Sources/AuditionSessionImport.swift" \
    "$root/Sources/StemIsolation.swift" "$root/Sources/MasterAudioUnit.swift" "$root/Sources/MasteringDSP.swift" \
    "$root/Sources/MasteringAnalyzer.swift" "$root/Sources/MasteringAnalysisOptions.swift" "$root/Sources/MP3Export.swift" \
    "$root/Sources/SessionModel.swift" "$root/Sources/SessionPackage.swift" "$root/Sources/SandboxFileAccess.swift" "$root/Sources/ArrangementModel.swift" \
    "$root/Sources/SessionExport.swift" "$root/Sources/TrackEffect.swift" "$root/Sources/TargetLengthEdit.swift" \
    "$root/Sources/FirstUseGuideState.swift" "$root/Sources/AppText.swift" "$root/Sources/SeratoLibrary.swift" "$root/Sources/TimelineZoom.swift" \
    "$root/Checks/EngineSmoke.swift" "$root/Checks/ArrangementSmoke.swift" "$root/Checks/SeratoSmoke.swift" \
    "$root/Checks/TimelineGridSmoke.swift" "$root/Checks/AuditionSessionSmoke.swift" "$root/Checks/LiteStemSmoke.swift" \
    -o "$bundle/Contents/MacOS/BeatBlocksChecks"
TMPDIR="$check/tmp" "$bundle/Contents/MacOS/BeatBlocksChecks" "$@"
