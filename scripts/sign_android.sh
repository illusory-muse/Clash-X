#!/usr/bin/env bash
# Sign split APKs outside Gradle and CI, using Android SDK Build Tools.
set -euo pipefail
umask 077

root="$(cd "$(dirname "$0")/.." && pwd)"
input="${1:?Usage: sign_android.sh <unsigned-apk-directory> <new-output-directory>}"
output="${2:?Provide a new output directory}"
keys="${CLASHX_SIGNING_DIR:?Set CLASHX_SIGNING_DIR to a private directory containing release.p12 and release.pass}"
tools="${ANDROID_BUILD_TOOLS:-${ANDROID_HOME:?Set ANDROID_HOME}/build-tools/36.0.0}"
version="$(awk '/^version:/{split($2,v,"+"); print v[1]}' "$root/pubspec.yaml")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
test -s "$keys/release.p12" && test -s "$keys/release.pass"
mkdir "$output"
for abi in arm64-v8a armeabi-v7a x86_64; do
  src="$input/app-$abi-release.apk"
  dst="$output/Clash-X-$version-android-$abi.apk"
  "$tools/zipalign" -c -P 16 4 "$src"
  "$tools/apksigner" sign --ks "$keys/release.p12" --ks-type PKCS12 \
    --ks-key-alias release --ks-pass "file:$keys/release.pass" \
    --v4-signing-enabled false --out "$dst" "$src"
  "$tools/apksigner" verify --min-sdk-version 24 --print-certs "$dst" | grep 'certificate SHA-256 digest:'
  "$tools/zipalign" -c -P 16 4 "$dst"
done
