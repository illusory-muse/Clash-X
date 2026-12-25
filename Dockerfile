# Packages the verified release build produced by scripts/package_web.sh.
# Build context: a directory containing clashx-web, concord,
# libconcord_easytier.so, LICENSE, THIRD_PARTY_NOTICES.md and licenses/.
# Debian slim, not Alpine: concord is a glibc binary.
FROM debian:bookworm-slim

LABEL org.opencontainers.image.title="Clash-X" \
      org.opencontainers.image.description="Self-hosted proxy client with an embedded Web console and optional TUN (concord core)" \
      org.opencontainers.image.source="https://github.com/illusory-muse/Clash-X" \
      org.opencontainers.image.licenses="GPL-3.0-only"

# TUN needs CAP_NET_ADMIN and /dev/net/tun. A non-root entrypoint does not
# receive effective capabilities from compose's cap_add, so run as root;
# the container still needs no privileged flag.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates tzdata wget \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /data /usr/share/licenses/Clash-X

COPY --chmod=0755 clashx-web concord /usr/local/bin/
# QEMU can run a mismatched binary. Compare the ELF e_machine fields directly.
RUN test "$(od -An -tu2 -j18 -N2 /usr/local/bin/clashx-web)" = "$(od -An -tu2 -j18 -N2 /usr/local/bin/concord)" \
 || { echo "clashx-web and concord do not match architectures" >&2; exit 1; }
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
