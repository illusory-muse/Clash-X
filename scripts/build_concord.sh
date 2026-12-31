#!/usr/bin/env bash
# Builds the concord (Rust) core from a pinned upstream checkout.
# EasyTier is part of the core since concord 7305c41; there is no
# separate plugin library and no protoc requirement.
# Usage:
#   build_concord.sh desktop <concord-checkout> <output-binary>
#   build_concord.sh android <concord-checkout> <ndk-dir> <abi> <output-so>
# Tailscale is a Rust node inside the core (mesh.tailscale, off by
# default); no Go toolchain is needed for the core.
set -euo pipefail

mode=${1:?mode}
checkout=${2:?concord checkout}
cd "$checkout"

case "$mode" in
  desktop)
    out=${3:?output binary}
    case "$(uname -s)" in
      MINGW*|MSYS*|CYGWIN*) core_name=concord.exe ;;
      *) core_name=concord ;;
    esac
    CONCORD_VERSION="${CONCORD_VERSION:-0.1.1}" \
      cargo build --release --locked -p concord-desktop
    install -m 755 "target/release/$core_name" "$out"
    ;;
  android)
    ndk=${3:?ndk dir}
    abi=${4:?abi}
    out=${5:?output so}
    api=${ANDROID_API:-26}
    bin=$(echo "$ndk"/toolchains/llvm/prebuilt/*/bin)
    host=$(dirname "$bin")
    case "$abi" in
      arm64-v8a) triple=aarch64-linux-android; clang_prefix=aarch64-linux-android ;;
      armeabi-v7a) triple=armv7-linux-androideabi; clang_prefix=armv7a-linux-androideabi ;;
      x86_64) triple=x86_64-linux-android; clang_prefix=x86_64-linux-android ;;
      *) echo "unknown abi: $abi" >&2; exit 1 ;;
    esac
    underscored=$(echo "$triple" | tr '-' '_')
    clang="$bin/${clang_prefix}${api}-clang"
    toolchain=$(mktemp --suffix=.cmake)
    cat > "$toolchain" <<CMAKE
set(ANDROID_ABI "$abi")
set(ANDROID_PLATFORM "android-$api")
include("$ndk/build/cmake/android.toolchain.cmake")
CMAKE
    export "CC_$underscored=$clang"
    export "CXX_$underscored=${clang}++"
    export "AR_$underscored=$bin/llvm-ar"
    export "CARGO_TARGET_$(echo "$underscored" | tr '[:lower:]' '[:upper:]')_LINKER=$clang"
    export "CMAKE_TOOLCHAIN_FILE_$underscored=$toolchain"
    export "BINDGEN_EXTRA_CLANG_ARGS_$underscored=--sysroot=$host/sysroot --target=${clang_prefix}$api"
    export BORING_BSSL_RUST_CPPLIB=c++_static
    rustup target add "$triple" >/dev/null 2>&1 || true
    # A restored rust-cache carries boring-sys CMake dirs referencing the
    # previous runner's /tmp toolchain file; drop them so BoringSSL
    # reconfigures against this runner's NDK.
    rm -rf "target/$triple/release/build/boring-sys"
    CONCORD_VERSION="${CONCORD_VERSION:-0.1.1}" \
      cargo build --release --locked -p concord-android --target "$triple"
    install -m 755 "target/$triple/release/libconcord.so" "$out"
    ;;
  *)
    echo "unknown mode: $mode" >&2
    exit 1
    ;;
esac
