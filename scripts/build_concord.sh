#!/usr/bin/env bash
# Builds the concord (Rust) core from a pinned upstream checkout, with
# the EasyTier plugin library on every platform.
# Usage:
#   build_concord.sh desktop <concord-checkout> <output-binary> <output-plugin>
#   build_concord.sh android <concord-checkout> <ndk-dir> <abi> <output-so> <output-plugin>
#
# EasyTier loading convention (crates/easytier-host/src/load.rs):
#   desktop: libconcord_easytier.so/.dylib (Windows concord_easytier.dll)
#     beside the concord binary
#     (macOS also ../Frameworks); a release core only loads bytes whose
#     SHA-256 matches the CONCORD_EASYTIER_SHA256 pin it was built
#     with, so the plugin is built first and the core pinned to it.
#     On macOS the plugin is ad-hoc codesigned before hashing, as
#     upstream xtask dist does.
#   android: libconcord_easytier.so by bare name among the app's
#     native libraries (jniLibs), no pin.
# Building the plugin needs protoc. Tailscale Go library only if the
# build finds Go (it warns otherwise).
set -euo pipefail

mode=${1:?mode}
checkout=${2:?concord checkout}
cd "$checkout"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

case "$mode" in
  desktop)
    out=${3:?output binary}
    plugin_out=${4:?output plugin}
    case "$(uname -s)" in
      Darwin) plugin_name=libconcord_easytier.dylib; core_name=concord ;;
      MINGW*|MSYS*|CYGWIN*) plugin_name=concord_easytier.dll; core_name=concord.exe ;;
      *) plugin_name=libconcord_easytier.so; core_name=concord ;;
    esac
    (cd plugins/easytier && cargo build --release --locked --lib)
    built="plugins/easytier/target/release/$plugin_name"
    test -f "$built"
    if [ "$(uname -s)" = Darwin ]; then
      signed=$(mktemp -d)/$plugin_name
      cp "$built" "$signed"
      codesign --force --sign - "$signed"
      built=$signed
    fi
    install -m 755 "$built" "$plugin_out"
    pin=$(sha256_of "$plugin_out")
    echo "easytier plugin sha256 pin: $pin"
    CONCORD_EASYTIER_SHA256="$pin" CONCORD_VERSION="${CONCORD_VERSION:-0.1.1}" \
      cargo build --release --locked -p concord-desktop
    install -m 755 "target/release/$core_name" "$out"
    ;;
  android)
    ndk=${3:?ndk dir}
    abi=${4:?abi}
    out=${5:?output so}
    plugin_out=${6:?output plugin}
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
    rm -rf "target/$triple/release/build/boring-sys" \
      "plugins/easytier/target/$triple/release/build/boring-sys"
    (cd plugins/easytier && cargo build --release --locked --lib --target "$triple")
    install -m 755 "plugins/easytier/target/$triple/release/libconcord_easytier.so" "$plugin_out"
    # Android pins no library; empty overrides any pin the caller set.
    CONCORD_EASYTIER_SHA256= CONCORD_VERSION="${CONCORD_VERSION:-0.1.1}" \
      cargo build --release --locked -p concord-android --target "$triple"
    install -m 755 "target/$triple/release/libconcord.so" "$out"
    ;;
  *)
    echo "unknown mode: $mode" >&2
    exit 1
    ;;
esac
