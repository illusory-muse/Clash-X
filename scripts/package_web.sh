#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
version="${1:-$(awk '/^version:/{split($2,v,"+"); print v[1]}' "$root/pubspec.yaml")}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
web="${2:-$root/build/web}"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

bash "$root/scripts/build_core.sh" web "$web" "$stage/clashx-web"
mkdir -p "$root/dist"
archive="$root/dist/Clash-X-$version-web-linux-amd64.tar.gz"
tar -C "$stage" -czf "$archive" clashx-web
printf 'Built %s\n' "$archive"
