#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE_DIR="$ROOT/core"
VERSION="$(awk '/github.com\/metacubex\/mihomo v/{print $2; exit}' "$CORE_DIR/go.mod")"
[[ "$VERSION" == v* ]] || { echo 'Missing Mihomo version' >&2; exit 1; }
LDFLAGS="-s -w -X github.com/metacubex/mihomo/constant.Version=${VERSION}"

prepare_module() {
  local module=github.com/metacubex/mihomo
  # Build below the checkout so Go still stamps the revision. Never patch the
  # module cache or the source archive's original vendor tree.
  mkdir -p "$ROOT/core/bin"
  MK="$(mktemp -d "$ROOT/core/bin/.build.XXXXXXXX")"
  trap 'cd "$ROOT" && rm -rf "$MK"' EXIT
  mkdir "$MK/core"
  cp -R "$CORE_DIR"/{go.mod,go.sum,cmd,internal} "$MK/core/"
  if [[ -d "$CORE_DIR/vendor" ]]; then cp -R "$CORE_DIR/vendor" "$MK/core/"; fi
  CORE_DIR="$MK/core"
  cd "$CORE_DIR"
  if [[ -d vendor ]]; then
    source_dir="$CORE_DIR/vendor/$module"
  else
    go mod download "$module"
    cp -R "$(go list -m -f '{{.Dir}}' "$module")" mihomo
    go mod edit -replace="$module=./mihomo"
    source_dir="$CORE_DIR/mihomo"
  fi
  chmod -R u+w "$source_dir"
  patch -s -F 0 -p1 -d "$source_dir" < "$ROOT/scripts/mihomo-runtime.patch"
}

prepare_android() {
  prepare_module
  patch -s -F 0 -p1 -d "$source_dir" < "$ROOT/scripts/mihomo-android.patch"
  if grep -q 'DefaultSocketHook != nil' "$source_dir/component/dialer/dialer.go"; then
    echo 'Review the socket policy patch for this Mihomo version.' >&2
    exit 1
  fi
}

build_abi() {
  local abi="$1" goarch="$2" cc_name="$3" goarm="${4:-}"
  local out_dir="$OUT_ROOT/$abi"
  mkdir -p "$out_dir"
  echo "Building Android core: $abi -> $out_dir/libclashx_core.so"
  CGO_ENABLED=1 GOOS=android GOARCH="$goarch" GOARM="$goarm" \
    CC="$TOOLCHAIN/bin/$cc_name" \
    CGO_CFLAGS="-I$TOOLCHAIN/sysroot/usr/include" \
    CGO_LDFLAGS="-Wl,-z,max-page-size=16384" \
    go build -tags 'with_gvisor cmfa' -buildmode=c-shared -trimpath -ldflags "$LDFLAGS" \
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
    echo "Building desktop core: $GOOS_TARGET/$GOARCH_TARGET -> $OUT"
    prepare_module
    CGO_ENABLED=0 GOOS="$GOOS_TARGET" GOARCH="$GOARCH_TARGET" \
      go build -tags with_gvisor -trimpath -ldflags "$LDFLAGS" -o "$OUT" ./cmd/clashx-core
    ;;
  web)
    WEB_DIR="${2:-$ROOT/build/web}"
    OUT="${3:-$CORE_DIR/bin/clashx-web}"
    if [[ "$OUT" != /* ]]; then OUT="$PWD/$OUT"; fi
    WEB_DIR="$(cd "$WEB_DIR" && pwd)"
    for asset in index.html flutter_bootstrap.js main.dart.js canvaskit/canvaskit.wasm assets/{LICENSE,THIRD_PARTY_NOTICES.md,NOTICES}; do
      [[ -s "$WEB_DIR/$asset" ]] || { printf 'Missing Web asset: %s\n' "$asset" >&2; exit 1; }
    done
    mkdir -p "$(dirname "$OUT")"
    prepare_module
    cp -R "$WEB_DIR" cmd/clashx-web/web
    python3 -I "$ROOT/scripts/embed_web_fonts.py" cmd/clashx-web/web/assets
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
      go build -tags 'with_gvisor cx_web' -trimpath -ldflags "$LDFLAGS" -o "$OUT" ./cmd/clashx-web
    ;;
  test)
    prepare_module
    go test -race -tags 'with_gvisor cx_runtime' "${@:2}" ./...
    ;;
  test-android)
    prepare_android
    go test -race -tags 'with_gvisor cmfa cx_runtime cx_android_dialer' ./internal/cxcore
    ;;
  android)
    # Keep the three-ABI local developer build when no channel is given.
    channel="${3-stable}"
    if (( $# > 3 )) || [[ "$channel" != prerelease && "$channel" != stable ]]; then
      echo 'Expected android [ndk-dir] [prerelease|stable]' >&2
      exit 1
    fi
    NDK_DIR="${2:-${ANDROID_NDK_HOME:-${ANDROID_NDK:-}}}"
    SDK="${ANDROID_HOME:-$HOME/Android/Sdk}"
    if [[ -z "$NDK_DIR" && -d "$SDK/ndk" ]]; then
      NDK_DIR="$(ls -1d "$SDK"/ndk/* | sort -V | tail -1)"
    fi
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
    prepare_android
    build_abi arm64-v8a arm64 aarch64-linux-android24-clang
    if [[ "$channel" == stable ]]; then
      build_abi armeabi-v7a arm armv7a-linux-androideabi24-clang 7
      build_abi x86_64 amd64 x86_64-linux-android24-clang
    fi
    ;;
  *)
    printf 'Usage: %s desktop [goos] [goarch] [output] | web [flutter-web-dir] [output] | android [ndk-dir] [prerelease|stable] | test [go-test-flags] | test-android\n' "$0" >&2
    exit 1
    ;;
esac
