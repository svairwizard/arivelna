#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
workspace="${ARIVELNA_DEPS_DIR:-${TMPDIR:-/tmp}/arivelna-deps}"
revision=ba53e6aefe05047ca11c476bfad519c5d580e7d5
openssl_release=3.5.10
openssl_sha=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
jobs="${QUIETGRAM_BUILD_JOBS:-4}"
cmake="${QUIETGRAM_CMAKE:-cmake}"

mkdir -p "$workspace"
workspace="$(cd "$workspace" && pwd)"

if [[ ! -f "$workspace/td/CMakeLists.txt" ]]; then
    curl --proto '=https' --fail --location --silent --show-error \
        "https://codeload.github.com/tdlib/td/tar.gz/$revision" -o "$workspace/td.tar.gz"
    tar -xzf "$workspace/td.tar.gz" -C "$workspace"
    mv "$workspace/td-$revision" "$workspace/td"
fi
td="$workspace/td"
for change in privacy proxy-only; do
    if [[ ! -f "$td/.quietgram-$change-patch" ]]; then
        (cd "$td" && patch -p1 < "$project/Vendor/tdlib-$change.patch")
        touch "$td/.quietgram-$change-patch"
    fi
done

source_name="openssl-$openssl_release"
openssl_dir="$workspace/openssl-download"
if [[ ! -f "$openssl_dir/$source_name/Configure" ]]; then
    mkdir -p "$openssl_dir"
    (
        cd "$openssl_dir"
        upstream="https://github.com/openssl/openssl/releases/download/$source_name"
        curl --proto '=https' --fail --location --silent --show-error "$upstream/$source_name.tar.gz" -o "$source_name.tar.gz"
        printf '%s  %s.tar.gz\n' "$openssl_sha" "$source_name" | shasum -a 256 -c
        tar -xzf "$source_name.tar.gz"
    )
fi

if [[ "${QUIETGRAM_TD_GENERATED:-0}" != 1 ]]; then
    "$cmake" -S "$td" -B "$workspace/native" -DTD_GENERATE_SOURCE_FILES=ON -DCMAKE_BUILD_TYPE=Release
    "$cmake" --build "$workspace/native" --parallel "$jobs" --target prepare_cross_compiling
fi

platforms=("$@")
if [[ ${#platforms[@]} -eq 0 ]]; then
    platforms=(iphonesimulator iphoneos)
fi

for platform in "${platforms[@]}"; do
    system=iOS
    case "$platform" in
        macosx) system=Darwin; openssl_target=darwin64-arm64-cc; min_version=-mmacosx-version-min=27.0 ;;
        iphoneos) openssl_target=ios64-xcrun; min_version=-miphoneos-version-min=27.0 ;;
        iphonesimulator) openssl_target=iossimulator-arm64-xcrun; min_version=-mios-simulator-version-min=27.0 ;;
        *) printf 'Unsupported SDK %s\n' "$platform" >&2; exit 1 ;;
    esac
    sdk="$(xcrun --sdk "$platform" --show-sdk-path)"
    openssl_build="$workspace/openssl-$platform"
    mkdir -p "$openssl_build"
    (
        cd "$openssl_build"
        if [[ ! -f Makefile ]]; then
            "$openssl_dir/$source_name/Configure" "$openssl_target" no-shared no-module no-tests no-apps no-docs no-dso no-legacy \
                "$min_version"
        fi
        make -j "$jobs" build_libs
    )
    openssl_headers="$openssl_build/combined-include"
    mkdir -p "$openssl_headers"
    cp -R "$openssl_dir/$source_name/include/openssl" "$openssl_headers/"
    cp -R "$openssl_build/include/openssl" "$openssl_headers/"
    td_build="$workspace/td-$platform"
    # Keep local paths out of TDLib assertion strings in distributed builds.
    release_flags="-Os -DNDEBUG -ffile-prefix-map=\"$td\"=tdlib"
    "$cmake" -S "$td" -B "$td_build" \
        -DCMAKE_SYSTEM_NAME="$system" -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CXX_FLAGS_RELEASE="$release_flags" -DCMAKE_C_FLAGS_RELEASE="$release_flags" \
        -DOPENSSL_FOUND=ON -DOPENSSL_CRYPTO_LIBRARY="$openssl_build/libcrypto.a" \
        -DOPENSSL_SSL_LIBRARY="$openssl_build/libssl.a" \
        -DOPENSSL_INCLUDE_DIR="$openssl_headers" \
        -DOPENSSL_LIBRARIES="$openssl_build/libssl.a;$openssl_build/libcrypto.a" \
        -DTD_GIT_COMMIT_HASH="$revision" -DTD_INSTALL_STATIC_LIBRARIES=ON -DTD_ENABLE_PCH=ON
    "$cmake" --build "$td_build" --parallel "$jobs" --target tdjson_static
    mkdir -p "$project/Vendor/lib/$platform"
    libraries=()
    while IFS= read -r library; do
        libraries+=("$library")
    done < <(find "$td_build" -type f -name '*.a' | sort)
    xcrun libtool -static -o "$project/Vendor/lib/$platform/libarivelnatd.a" \
        "${libraries[@]}" "$openssl_build/libssl.a" "$openssl_build/libcrypto.a"
done
cp "$openssl_dir/$source_name/LICENSE.txt" "$project/Vendor/OpenSSL-LICENSE.txt"
