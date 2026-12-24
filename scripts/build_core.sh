#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE_DIR="$ROOT/core"
VERSION="$(awk '/github.com\/metacubex\/mihomo v/{print $2; exit}' "$CORE_DIR/go.mod")"
[[ "$VERSION" == v* ]] || { echo 'Missing Mihomo version' >&2; exit 1; }
LDFLAGS="-s -w -X github.com/metacubex/mihomo/constant.Version=${VERSION}"

# Web is the only target that needs a staging directory. Its static files
# must be inside the package for go:embed. All targets use the locked module
# or the source archive's unmodified vendor tree.
prepare_web() {
  mkdir -p "$ROOT/core/bin"
  MK="$(mktemp -d "$ROOT/core/bin/.build.XXXXXXXX")"
  trap 'cd "$ROOT" && rm -rf "$MK"' EXIT
  cp -R "$CORE_DIR"/{go.mod,go.sum,cmd,internal} "$MK/"
  if [[ -d "$CORE_DIR/vendor" ]]; then cp -R "$CORE_DIR/vendor" "$MK/"; fi
  cd "$MK"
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
    cd "$CORE_DIR"
    CGO_ENABLED=0 GOOS="$GOOS_TARGET" GOARCH="$GOARCH_TARGET" \
      go build -tags with_gvisor -trimpath -ldflags "$LDFLAGS" -o "$OUT" ./cmd/clashx-core
    ;;
  web)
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
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
      go build -tags 'with_gvisor cx_web' -trimpath -ldflags "$LDFLAGS" -o "$OUT" ./cmd/clashx-web
    ;;
  test)
    cd "$CORE_DIR"
    go test "${@:2}" ./...
    go test -tags with_gvisor "${@:2}" ./...
    # Keep race detection mandatory for host packages. Run the live engine
    # scenarios in separate processes so an old provider's finalizer cannot
    # overlap the next engine's initialization of Mihomo's global log level.
    go test -race ./cmd/clashx-core ./internal/{application,architecture,netrefresh,policy,profiles,storage,telemetry,webhost}
    for scenario in LiveSelectorRouting RuntimeConcurrentProxySelection SlowGroupResponseDoesNotBlockSelectionOrStop SelectionDuringLeafProbe DelayProbeCapacity DesktopControlReceipt; do
      go test -race -tags with_gvisor -run "^Test${scenario}$" ./internal/cxcore
    done
    ;;
  test-android)
    cd "$CORE_DIR"
    tags='with_gvisor cmfa cx_android_dialer'
    go test -tags "$tags" ./internal/cxcore
    go test -race -tags "$tags" ./cmd/clashx-mobile
    go test -race -tags "$tags" -run '^TestNetworkChangeRunsHookAndPushesEvent$' ./internal/cxcore
    ;;
  test-race|test-race-ci)
    cd "$CORE_DIR"
    # Keep local diagnostics unfiltered. CI also examines the full output,
    # distinguishing previously reproduced upstream reports from new failures.
    runner=(go test -race)
    if [[ "$1" == test-race-ci ]]; then
      runner=(python3 -I "$ROOT/scripts/check_race_reports.py")
    fi
    result=0
    for tags in '' with_gvisor 'with_gvisor cmfa cx_android_dialer'; do
      "${runner[@]}" -tags "$tags" "${@:2}" ./... || result=$?
    done
    exit "$result"
    ;;
  android)
    if (( $# != 3 )) || [[ -z "$2" || ( "$3" != prerelease && "$3" != stable ) ]]; then
      echo 'Expected android <ndk-dir> <prerelease|stable>' >&2
      exit 1
    fi
    NDK_DIR="$2"
    channel="$3"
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
    build_abi arm64-v8a arm64 aarch64-linux-android24-clang
    if [[ "$channel" == stable ]]; then
      build_abi armeabi-v7a arm armv7a-linux-androideabi24-clang 7
      build_abi x86_64 amd64 x86_64-linux-android24-clang
    fi
    ;;
  *)
    printf 'Usage: %s desktop [goos] [goarch] [output] | web [flutter-web-dir] [output] | android <ndk-dir> <prerelease|stable> | test [go-test-flags] | test-android | test-race | test-race-ci\n' "$0" >&2
    exit 1
    ;;
esac
