# Sourced after build-assets.sh. Writes the complete offline engine to a Contents directory.
build_lite_stems() {
    local destination="$1"
    local ort_version="1.24.4"
    local ort_name="onnxruntime-osx-arm64-$ort_version"
    local ort_archive="$ort_name.tgz"
    local cache="$build/.lite-stems"
    local archive runtime model_base model checksum asset
    local notices="$destination/Resources/ThirdParty/OpenUnmix"
    local models="$destination/Resources/StemModels"
    local library="libonnxruntime.$ort_version.dylib"

    archive="$(download_release_asset "$cache" "$ort_archive" \
        "https://github.com/microsoft/onnxruntime/releases/download/v$ort_version/$ort_archive" \
        93787795f47e1eee369182e43ed51b9e5da0878ab0346aecf4258979b8bba989)" || return 1
    /usr/bin/tar -xzf "$archive" -C "$stage"
    runtime="$stage/$ort_name"
    mkdir -p "$destination/MacOS" "$destination/Frameworks" "$models" "$notices"
    /usr/bin/ditto "$runtime/lib/$library" "$destination/Frameworks/$library"
    /usr/bin/ditto "$runtime/LICENSE" "$notices/ONNX-Runtime-LICENSE.txt"
    /usr/bin/ditto "$runtime/ThirdPartyNotices.txt" "$notices/ONNX-Runtime-ThirdPartyNotices.txt"
    /usr/bin/ditto "$runtime/Privacy.md" "$notices/ONNX-Runtime-Privacy.md"

    model_base="https://github.com/santiquiroz/port-openunmix-onnx/releases/download/models-v1.0"
    while read -r model checksum; do
        asset="$(download_release_asset "$cache" "$model" "$model_base/$model" "$checksum")" || return 1
        /usr/bin/ditto "$asset" "$models/$model"
    done <<'MODELS'
umxhq_bass.onnx cb9d14b180ed2e7dcf1c76acfa96cc373f6228c71b80a0f3096e282e9106c040
umxhq_drums.onnx b5472fe5f683cfa27e44caa82859984400788e4dd8ea7602a721fa4ea365e8c2
umxhq_other.onnx 2650bc0def77e52de6ffeb32c5bb6063e84896e80a32cc33e53ebea010a54034
umxhq_vocals.onnx d1297b08e1849f0264da64d995d7489d85e07160b659ccce19b55b7e553ff854
MODELS

    while read -r model asset checksum; do
        local license
        license="$(download_release_asset "$cache" "$model" "$asset" "$checksum")" || return 1
        /usr/bin/ditto "$license" "$notices/$model"
    done <<'LICENSES'
Open-Unmix-MIT-LICENSE.txt https://raw.githubusercontent.com/sigsep/open-unmix-pytorch/814f144e34b2d1ed517eb605ce928dcb838abbed/LICENSE 4f7b047ffafb9fbb39a40d605bab961b9b030711addce6e9d23886c2ae3b105e
Open-Unmix-ONNX-MIT-LICENSE.txt https://raw.githubusercontent.com/santiquiroz/port-openunmix-onnx/4301db4a1e48315027f6fc414d4dd63c71116504/LICENSE 6c2ae10f5f7004800aa23d5e7581e7103bb6cc0ce2e295d9f8bf3a8a4d51b1cf
LICENSES
    cat > "$notices/NOTICE.txt" <<NOTICE
BeatBlocks Studio Lite includes ONNX Runtime and the Open-Unmix UMX-HQ separation models.

ONNX Runtime $ort_version, Microsoft, MIT
https://github.com/microsoft/onnxruntime/releases/tag/v$ort_version

Original UMX-HQ weights, Open-Unmix / SigSep, MIT
https://zenodo.org/records/3370489

ONNX checkpoints converted by Santiago Quiroz, MIT
https://github.com/santiquiroz/port-openunmix-onnx/releases/tag/models-v1.0
NOTICE

    /usr/bin/clang++ -std=c++17 -O3 -Wall -Wextra -arch arm64 -mmacosx-version-min=14.0 \
        -isystem "$runtime/include" "$root/Stem/BeatBlocksStem.cpp" \
        "$destination/Frameworks/$library" -Wl,-rpath,@executable_path/../Frameworks \
        -o "$destination/MacOS/BeatBlocksStem"
    /usr/bin/lipo "$destination/MacOS/BeatBlocksStem" -verify_arch arm64
    /usr/bin/lipo "$destination/Frameworks/$library" -verify_arch arm64
}
