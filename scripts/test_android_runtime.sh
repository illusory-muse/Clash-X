#!/usr/bin/env bash
# Exercise the VPN worker's transaction and retry rules on the JVM.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/android"
src=app/src/main/kotlin/com/clashx/app
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
kotlinc "$src/RuntimeTransaction.kt" "$src/VpnRecovery.kt" \
  test/RuntimeTransactionTest.kt test/VpnRecoveryTest.kt \
  -include-runtime -d "$tmp/checks.jar"
for test in RuntimeTransactionTest VpnRecoveryTest; do
  java -cp "$tmp/checks.jar" "com.clashx.app.${test}Kt"
  echo "$test passed"
done
