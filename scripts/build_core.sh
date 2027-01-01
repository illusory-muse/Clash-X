#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE_DIR="$ROOT/core"
LDFLAGS="-s -w"

# Web is the only target that needs a staging directory. Its static files
# must be inside the package for go:embed.
prepare_web() {
  mkdir -p "$ROOT/core/bin"
  MK="$(mktemp -d "$ROOT/core/bin/.build.XXXXXXXX")"
  trap 'cd "$ROOT" && rm -rf "$MK"' EXIT
  cp -R "$CORE_DIR"/{go.mod,go.sum,cmd,internal} "$MK/"
  if [[ -d "$CORE_DIR/vendor" ]]; then cp -R "$CORE_DIR/vendor" "$MK/"; fi
  cd "$MK"
}

build_android_abi() {
  local abi="$1" goarch="$2" cc_name="$3" goarm="${4:-}"
  local out_dir="$OUT_ROOT/$abi"
  mkdir -p "$out_dir"
  echo "Building concord + host core: $abi -> $out_dir"
  bash "$ROOT/scripts/build_concord.sh" android "$CONCORD_SRC" "$NDK_DIR" "$abi" \
    "$out_dir/libconcord.so"
  CGO_ENABLED=1 GOOS=android GOARCH="$goarch" GOARM="$goarm" \
    CC="$TOOLCHAIN/bin/$cc_name" \
    CGO_CFLAGS="-I$TOOLCHAIN/sysroot/usr/include" \
    CGO_LDFLAGS="-L$out_dir -Wl,-z,max-page-size=16384" \
    go build -buildmode=c-shared -trimpath -ldflags "$LDFLAGS" \
      -o "$out_dir/libclashx_core.so" ./cmd/clashx-mobile
  rm -f "$out_dir/libclashx_core.h"
}

case "${1:-}" in
  desktop)
    GOOS_TARGET="${2:-$(go env GOOS)}"
    GOARCH_TARGET="${3:-$(go env GOARCH)}"
    EXT=""
    if [[ "$GOOS_TARGET" == windows ]]; then EXT=.exe; fi
    OUT="${4:-$CORE_DIR/bin/clashx-core-${GOOS_TARGET}-${GOARCH_TARGET}${EXT}}"
    if [[ "$OUT" != /* && ! "$OUT" =~ ^[A-Za-z]: ]]; then OUT="$ROOT/$OUT"; fi
    mkdir -p "$(dirname "$OUT")"
    echo "Building desktop host: $GOOS_TARGET/$GOARCH_TARGET -> $OUT"
    cd "$CORE_DIR"
    CGO_ENABLED=0 GOOS="$GOOS_TARGET" GOARCH="$GOARCH_TARGET" \
      go build -trimpath -ldflags "$LDFLAGS" -o "$OUT" ./cmd/clashx-core
    ;;
  web)
    ARCH="${4:-amd64}"
    [[ "$ARCH" == amd64 || "$ARCH" == arm64 ]] || { echo "Unsupported Web architecture: $ARCH" >&2; exit 1; }
    WEB_DIR="${2:-$ROOT/build/web}"
    OUT="${3:-$CORE_DIR/bin/clashx-web}"
    if [[ "$OUT" != /* ]]; then OUT="$PWD/$OUT"; fi
    WEB_DIR="$(cd "$WEB_DIR" && pwd)"
    for asset in index.html viewport.js console.html flutter_bootstrap.js main.dart.js canvaskit/canvaskit.wasm assets/{LICENSE,THIRD_PARTY_NOTICES.md,NOTICES}; do
      [[ -s "$WEB_DIR/$asset" ]] || { printf 'Missing Web asset: %s\n' "$asset" >&2; exit 1; }
    done
    mkdir -p "$(dirname "$OUT")"
    prepare_web
    cp -R "$WEB_DIR" cmd/clashx-web/web
    python3 -I "$ROOT/scripts/embed_web_fonts.py" cmd/clashx-web/web/assets
    CGO_ENABLED=0 GOOS=linux GOARCH="$ARCH" \
      go build -tags cx_web -trimpath -ldflags "$LDFLAGS" -o "$OUT" ./cmd/clashx-web
    ;;
  test)
    cd "$CORE_DIR"
    go vet -tags cx_fake ./...
    go test -tags cx_fake "${@:2}" ./...
    ;;
  test-race|test-race-ci)
    cd "$CORE_DIR"
    go test -race -tags cx_fake "${@:2}" ./...
    ;;
  test-android)
    # Compile-check the Android packages without a device.
    cd "$CORE_DIR"
    GOOS=android GOARCH=arm64 CGO_ENABLED=0 go vet ./internal/cxcore/ ./cmd/clashx-core/
    ;;
  test-android-cgo)
    # Compile-check the cgo engine and JNI helpers themselves (vet builds
    # the C side; no libconcord link needed). Previously these files were
    # only compiled inside the full Android APK build, late and opaque.
    NDK_DIR="${2:-}"
    if [[ -z "$NDK_DIR" && -n "${ANDROID_HOME:-}" ]]; then
      NDK_DIR=$(ls -d "$ANDROID_HOME"/ndk/* 2>/dev/null | sort -V | tail -1 || true)
    fi
    if [[ -z "$NDK_DIR" || ! -d "$NDK_DIR" ]]; then
      echo 'Expected test-android-cgo [ndk-dir] (or ANDROID_HOME with an NDK)' >&2
      exit 1
    fi
    HOST_TAG=linux-x86_64
    if [[ "$(uname -s)" == Darwin ]]; then HOST_TAG=darwin-x86_64; fi
    TOOLCHAIN="${NDK_DIR}/toolchains/llvm/prebuilt/$HOST_TAG"
    cd "$CORE_DIR"
    CGO_ENABLED=1 GOOS=android GOARCH=arm64 \
      CC="$TOOLCHAIN/bin/aarch64-linux-android24-clang" \
      CGO_CFLAGS="-I$TOOLCHAIN/sysroot/usr/include" \
      go vet ./internal/cxcore/ ./cmd/clashx-mobile/
    ;;
  android)
    if (( $# != 2 )) || [[ -z "$2" ]]; then
      echo 'Expected android <ndk-dir>' >&2
      exit 1
    fi
    NDK_DIR="$2"
    CONCORD_SRC="${CONCORD_SRC:?Set CONCORD_SRC to the pinned concord checkout}"
    HOST_TAG=linux-x86_64
    if [[ "$(uname -s)" == Darwin ]]; then HOST_TAG=darwin-x86_64; fi
    TOOLCHAIN="${NDK_DIR}/toolchains/llvm/prebuilt/$HOST_TAG"
    if [[ ! -d "$TOOLCHAIN" ]]; then
      echo "NDK toolchain not found: $TOOLCHAIN. Pass the Android NDK directory as the second argument." >&2
      exit 1
    fi
    TOOLCHAIN="$(cd "$TOOLCHAIN" && pwd)"
    OUT_ROOT="${ANDROID_JNI_OUT:-$ROOT/android/app/src/main/jniLibs}"
    if [[ "$OUT_ROOT" != /* ]]; then OUT_ROOT="$PWD/$OUT_ROOT"; fi
    cd "$CORE_DIR"
    build_android_abi arm64-v8a arm64 aarch64-linux-android24-clang
    ;;
  *)
    printf 'Usage: %s desktop [goos] [goarch] [output] | web [flutter-web-dir] [output] [amd64|arm64] | android <ndk-dir> | test [go-test-flags] | test-android | test-android-cgo [ndk-dir] | test-race | test-race-ci\n' "$0" >&2
    exit 1
    ;;
esac
