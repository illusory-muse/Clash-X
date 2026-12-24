#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
version="${1:-$(awk '/^version:/{split($2,v,"+"); print v[1]}' "$root/pubspec.yaml")}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
web="${2:-$root/build/web}"
concord_src="${CONCORD_SRC:?Set CONCORD_SRC to the pinned concord checkout}"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

bash "$root/scripts/build_core.sh" web "$web" "$stage/clashx-web"
bash "$root/scripts/build_concord.sh" desktop "$concord_src" \
  "$stage/concord" "$stage/libconcord_easytier.so"
mkdir -p "$root/dist"
archive="$root/dist/Clash-X-$version-web-linux-amd64.tar.gz"
tar -C "$stage" -czf "$archive" clashx-web concord libconcord_easytier.so
printf 'Built %s\n' "$archive"
