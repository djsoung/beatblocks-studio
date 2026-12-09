# Shared, checksum-pinned dependencies for the macOS builds.

verify_release_asset() {
    local digest
    digest="$(/usr/bin/shasum -a 256 "$1")" || return 1
    [[ "${digest%% *}" == "$2" ]]
}

download_release_asset() {
    local cache_dir="$1" filename="$2" url="$3" expected_sha256="$4"
    local cached="$cache_dir/$filename"
    if [[ ! -f "$cached" ]] || ! verify_release_asset "$cached" "$expected_sha256"; then
        /usr/bin/curl --fail --location --proto '=https' --proto-redir '=https' --connect-timeout 15 --retry 3 \
            --output "$stage/$filename" "$url" || return 1
        if ! verify_release_asset "$stage/$filename" "$expected_sha256"; then
            printf 'Release checksum did not match: %s\n' "$filename" >&2
            return 1
        fi
        mkdir -p "$cache_dir" || return 1
        mv -f "$stage/$filename" "$cached" || return 1
    fi
    printf '%s\n' "$cached"
}

build_lame() {
    local lame_binary="$1" lame_archive_destination="$2"
    local lame_archive lame_sha256 lame_source
    lame_archive="lame-3.100.tar.gz"
    lame_sha256="ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e"
    if ! lame_source="$(download_release_asset "$build/.lame" "$lame_archive" \
        "https://downloads.sourceforge.net/project/lame/lame/3.100/$lame_archive" "$lame_sha256")"; then
        lame_source="$(download_release_asset "$build/.lame" "$lame_archive" \
            "https://download.videolan.org/pub/contrib/lame/$lame_archive" "$lame_sha256")"
    fi
    /usr/bin/tar -xzf "$lame_source" -C "$stage"
    (
        cd "$stage/lame-3.100"
        CC=/usr/bin/clang CFLAGS="-O2 -arch arm64 -mmacosx-version-min=14.0" \
            LDFLAGS="-arch arm64 -mmacosx-version-min=14.0" \
            ./configure --build=aarch64-apple-darwin --host=aarch64-apple-darwin \
                --disable-shared --enable-static --disable-decoder --with-fileio=lame \
                --without-libiconv-prefix --without-gtk --disable-gtktest
        /usr/bin/make -j 4
    ) >&2
    /usr/bin/ditto "$stage/lame-3.100/frontend/lame" "$lame_binary"
    /usr/bin/lipo "$lame_binary" -verify_arch arm64
    /usr/bin/ditto "$lame_source" "$lame_archive_destination"
}
