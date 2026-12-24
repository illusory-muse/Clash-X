# Packages the verified release build produced by scripts/package_web.sh.
# Build context: a directory containing clashx-web, LICENSE,
# THIRD_PARTY_NOTICES.md and licenses/.
FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f

LABEL org.opencontainers.image.title="Clash-X" \
      org.opencontainers.image.description="Self-hosted Mihomo proxy client with an embedded Web console and optional TUN" \
      org.opencontainers.image.source="https://github.com/myflv/Clash-X" \
      org.opencontainers.image.licenses="GPL-3.0-only"

# TUN needs CAP_NET_ADMIN and /dev/net/tun. A non-root entrypoint does not
# receive effective capabilities from compose's cap_add, so run as root;
# the container still needs no privileged flag.
RUN apk add --no-cache ca-certificates tzdata \
 && mkdir -p /data /usr/share/licenses/Clash-X

COPY --chmod=0755 clashx-web /usr/local/bin/clashx-web
# QEMU can run a mismatched binary. Compare the ELF e_machine fields directly.
RUN test "$(od -An -tu2 -j18 -N2 /usr/local/bin/clashx-web)" = "$(od -An -tu2 -j18 -N2 /bin/busybox)" \
 || { echo "clashx-web does not match the target architecture" >&2; exit 1; }
COPY LICENSE THIRD_PARTY_NOTICES.md /usr/share/licenses/Clash-X/
COPY licenses/ /usr/share/licenses/Clash-X/licenses/

ENV TZ=Asia/Shanghai \
    CLASHX_HOME=/data \
    CLASHX_WEB_LISTEN=0.0.0.0:8080 \
    HOME=/data

EXPOSE 8080
USER 0:0

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD wget -q -O /dev/null "http://127.0.0.1:${CLASHX_WEB_LISTEN##*:}/" || exit 1

ENTRYPOINT ["/usr/local/bin/clashx-web"]
