#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE_DIR="$ROOT/core"
VERSION="$(awk '/github.com\/metacubex\/mihomo v/{print $2; exit}' "$CORE_DIR/go.mod")"
if [[ -z "${VERSION}" ]]; then
  VERSION="v0.0.0"
fi
LDFLAGS="-s -w -X github.com/metacubex/mihomo/constant.Version=${VERSION}"

usage() {
  cat <<'EOF'
Usage:
  scripts/build_core.sh desktop [goos] [goarch] [output]
  scripts/build_core.sh android [ndk-dir]

Examples:
  scripts/build_core.sh desktop linux amd64
  scripts/build_core.sh desktop windows amd64 dist/clashx-core.exe
  scripts/build_core.sh desktop darwin arm64
  scripts/build_core.sh android
EOF
}

cmd="${1:-}"
shift || true

case "$cmd" in
  desktop)
    GOOS_TARGET="${1:-$(go env GOOS)}"
    GOARCH_TARGET="${2:-$(go env GOARCH)}"
    EXT=""
    if [[ "$GOOS_TARGET" == "windows" ]]; then EXT=".exe"; fi
    OUT="${3:-$CORE_DIR/bin/clashx-core-${GOOS_TARGET}-${GOARCH_TARGET}${EXT}}"
    if [[ "$OUT" != /* && ! "$OUT" =~ ^[A-Za-z]: ]]; then
      OUT="$ROOT/$OUT"
    fi
    mkdir -p "$(dirname "$OUT")"
    echo "Building desktop core: $GOOS_TARGET/$GOARCH_TARGET -> $OUT"
    (
      cd "$CORE_DIR"
      CGO_ENABLED=0 GOOS="$GOOS_TARGET" GOARCH="$GOARCH_TARGET" \
        go build -tags with_gvisor -trimpath -ldflags "$LDFLAGS" -o "$OUT" ./cmd/clashx-core
    )
    ;;
  android)
    NDK_DIR="${1:-${ANDROID_NDK_HOME:-${ANDROID_NDK:-}}}"
    if [[ -z "$NDK_DIR" ]]; then
      if [[ -d "${ANDROID_HOME:-$HOME/Android/Sdk}/ndk" ]]; then
        NDK_DIR="$(ls -1d "${ANDROID_HOME:-$HOME/Android/Sdk}/ndk"/* | sort -V | tail -1)"
      fi
    fi
    if [[ -z "$NDK_DIR" || ! -d "$NDK_DIR" ]]; then
      echo "Android NDK not found. Pass the NDK directory as the first argument." >&2
      exit 1
    fi
    HOST_TAG="linux-x86_64"
    case "$(uname -s)" in
      Darwin) HOST_TAG="darwin-x86_64" ;;
    esac
    TOOLCHAIN="$NDK_DIR/toolchains/llvm/prebuilt/$HOST_TAG"
    if [[ ! -d "$TOOLCHAIN" ]]; then
      echo "NDK toolchain not found at $TOOLCHAIN" >&2
      exit 1
    fi
    OUT_ROOT="${ANDROID_JNI_OUT:-$ROOT/android/app/src/main/jniLibs}"
    MK="$(mktemp -d)"
    trap 'rm -rf "$MK"' EXIT

    build_abi() {
      local abi="$1" goarch="$2" cc_name="$3" goarm="${4:-}"
      local out_dir="$OUT_ROOT/$abi"
      mkdir -p "$out_dir"
      echo "Building Android core: $abi -> $out_dir/libclashx_core.so"
      (
        cd "$CORE_DIR"
        CGO_ENABLED=1 GOOS=android GOARCH="$goarch" GOARM="$goarm" \
          CC="$TOOLCHAIN/bin/$cc_name" \
          CGO_CFLAGS="-I$TOOLCHAIN/sysroot/usr/include" \
          CGO_LDFLAGS="-Wl,-z,max-page-size=16384" \
          go build -tags "with_gvisor cmfa" -buildmode=c-shared -trimpath -ldflags "$LDFLAGS" \
          -o "$out_dir/libclashx_core.so" ./cmd/clashx-mobile
      )
      # The generated header is only needed for the C ABI; keep artifacts tidy.
      rm -f "$out_dir/libclashx_core.h"
    }

    build_abi arm64-v8a arm64 aarch64-linux-android24-clang
    build_abi armeabi-v7a arm armv7a-linux-androideabi24-clang 7
    build_abi x86_64 amd64 x86_64-linux-android24-clang
    ;;
  *)
    usage
    exit 1
    ;;
esac
