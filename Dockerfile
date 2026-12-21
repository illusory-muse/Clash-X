# Packages the verified release build produced by scripts/package_web.sh.
# Build context: a directory containing clashx-web, entrypoint.sh, LICENSE,
# THIRD_PARTY_NOTICES.md and licenses/.
FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f

LABEL org.opencontainers.image.title="Clash-X" \
      org.opencontainers.image.description="Self-hosted Mihomo proxy client with an embedded Web console and optional TUN" \
      org.opencontainers.image.source="https://github.com/myflv/Clash-X" \
      org.opencontainers.image.licenses="GPL-3.0-only"

# TUN needs CAP_NET_ADMIN and /dev/net/tun. A non-root entrypoint does not
# receive effective capabilities from compose's cap_add, so run as root like
# the previous mihomo-ui image; the container still needs no privileged flag.
RUN test "$(apk --print-arch)" = "x86_64" || { echo "Build with --platform linux/amd64 for the x86_64 Web binary" >&2; exit 1; } \
 && apk add --no-cache ca-certificates tzdata \
 && mkdir -p /data/mihomo-ui /usr/share/licenses/Clash-X

COPY --chmod=0755 clashx-web /usr/local/bin/clashx-web
COPY --chmod=0755 entrypoint.sh /usr/local/bin/clashx-entrypoint
COPY LICENSE THIRD_PARTY_NOTICES.md /usr/share/licenses/Clash-X/
COPY licenses/ /usr/share/licenses/Clash-X/licenses/

ENV TZ=Asia/Shanghai \
    HOME=/data

EXPOSE 8080
USER 0:0

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD wget -q -O /dev/null http://127.0.0.1:8080/ || exit 1

ENTRYPOINT ["/usr/local/bin/clashx-entrypoint"]
