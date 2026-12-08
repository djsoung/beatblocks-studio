#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
check="$(mktemp -d "${TMPDIR:-/tmp}/BeatBlocks-check.XXXXXX")"
trap 'rm -rf "$check"' EXIT

/usr/bin/swiftc -swift-version 5 -O -target arm64-apple-macosx14.0 -parse-as-library \
    "$root/Sources/AudioIO.swift" "$root/Sources/SongAnalyzer.swift" \
    "$root/Sources/StemIsolation.swift" "$root/Sources/MasterAudioUnit.swift" "$root/Sources/MP3Export.swift" \
    "$root/Sources/SessionModel.swift" "$root/Sources/SessionPackage.swift" "$root/Sources/ArrangementModel.swift" \
    "$root/Sources/SessionExport.swift" "$root/Sources/TrackEffect.swift" \
    "$root/Checks/EngineSmoke.swift" -o "$check/BeatBlocksChecks"
"$check/BeatBlocksChecks" "$@"
