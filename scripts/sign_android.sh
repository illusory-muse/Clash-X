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
build="$(awk '/^version:/{split($2,v,"+"); print v[2]}' "$root/pubspec.yaml")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]]
fingerprint='b9c2980509474b1918209496e8818789fbe21f82f9f021aef9a76d54a42765f5'
test -s "$keys/release.p12" && test -s "$keys/release.pass"
mkdir "$output"
cleanup_failed_sign() {
  local status=$?
  if (( status != 0 )); then
    rm -f "$output"/Clash-X-*-android-*.apk
  fi
}
trap cleanup_failed_sign EXIT
for abi in arm64-v8a armeabi-v7a x86_64; do
  src="$input/app-$abi-release.apk"
  dst="$output/Clash-X-$version-android-$abi.apk"
  offset=0
  case "$abi" in
    arm64-v8a) offset=2000 ;;
    armeabi-v7a) offset=1000 ;;
    x86_64) offset=4000 ;;
  esac
  test -s "$src"
  "$tools/zipalign" -c -P 16 4 "$src"
  "$tools/apksigner" sign --ks "$keys/release.p12" --ks-type PKCS12 \
    --ks-key-alias release --ks-pass "file:$keys/release.pass" \
    --v4-signing-enabled false --out "$dst" "$src"
  certs="$("$tools/apksigner" verify --min-sdk-version 24 --print-certs "$dst")"
  if [[ "$(grep -c 'certificate SHA-256 digest:' <<< "$certs")" != 1 ]] ||
     ! grep -Fq "certificate SHA-256 digest: $fingerprint" <<< "$certs"; then
    echo "签名证书指纹不匹配: $abi" >&2
    exit 1
  fi
  badging="$("$tools/aapt" dump badging "$dst")"
  expected="package: name='com.clashx.app' versionCode='$((build + offset))' versionName='$version'"
  if [[ "$badging" != "$expected"$'\n'* ]] ||
     ! grep -Fqx "native-code: '$abi'" <<< "$badging"; then
    echo "APK 包名、版本或 ABI 不匹配: $abi" >&2
    exit 1
  fi
  "$tools/zipalign" -c -P 16 4 "$dst"
done
python3 -I "$root/scripts/verify_android.py" "$input" "$output"
