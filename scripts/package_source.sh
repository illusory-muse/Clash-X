#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
version="$(awk '/^version:/{split($2,v,"+"); print v[1]}' pubspec.yaml)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
name="Clash-X-$version-source"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p dist "$tmp/$name"
git archive HEAD | tar -x -C "$tmp/$name"
(
  cd "$tmp/$name/core"
  go mod vendor
  go mod verify
  python3 -I ../scripts/go_notices.py vendor > "$tmp/notices.txt"
  cmp ../licenses/Go-dependencies.txt "$tmp/notices.txt"
)
tar -C "$tmp" -czf "dist/$name.tar.gz" "$name"
