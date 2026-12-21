#!/bin/sh
set -eu

# Keep /data working for v0.3.3 volumes; new installs use the legacy
# mihomo-ui mount path so existing compose files carry over unchanged.
if [ -z "${CLASHX_HOME:-}" ]; then
  if [ -f /data/config.yaml ]; then
    CLASHX_HOME=/data
  else
    CLASHX_HOME=/data/mihomo-ui
  fi
  export CLASHX_HOME
fi

if [ -z "${CLASHX_WEB_LISTEN:-}" ]; then
  CLASHX_WEB_LISTEN="${UI_LISTEN:-0.0.0.0:8080}"
  export CLASHX_WEB_LISTEN
fi

if [ -z "${CLASHX_SECRET:-}" ] && [ -n "${UI_PASSWORD:-}" ]; then
  CLASHX_SECRET="$UI_PASSWORD"
  export CLASHX_SECRET
fi

exec /usr/local/bin/clashx-web "$@"
