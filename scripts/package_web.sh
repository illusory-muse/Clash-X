#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
version="${1:-$(awk '/^version:/{split($2,v,"+"); print v[1]}' "$root/pubspec.yaml")}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
web="${2:-$root/build/web}"
# Fork divergence: one archive per native runner (concord is built
# natively, not cross-compiled); upstream builds both arches in one job.
arch="${3:-$(uname -m)}"
case "$arch" in
  x86_64|amd64) arch=amd64 ;;
  aarch64|arm64) arch=arm64 ;;
  *) echo "Unsupported Web architecture: $arch" >&2; exit 1 ;;
esac
concord_src="${CONCORD_SRC:?Set CONCORD_SRC to the pinned concord checkout}"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

bash "$root/scripts/build_core.sh" web "$web" "$stage/clashx-web" "$arch"
bash "$root/scripts/build_concord.sh" desktop "$concord_src" "$stage/concord"
mkdir -p "$root/dist"
archive="$root/dist/Clash-X-$version-web-linux-$arch.tar.gz"
tar -C "$stage" -czf "$archive" clashx-web concord
printf 'Built %s\n' "$archive"
