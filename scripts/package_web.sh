#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-$(awk '/^version:/{print $2}' "$ROOT/pubspec.yaml" | cut -d+ -f1)}"
WEB_DIR="${2:-$ROOT/build/web}"
CORE_BIN="${3:-}"
STAGE="$ROOT/dist/Clash-X-web"

if [[ ! -f "$WEB_DIR/index.html" ]]; then
  echo "Flutter web build not found at $WEB_DIR (run: flutter build web --release)" >&2
  exit 1
fi

rm -rf "$STAGE"
mkdir -p "$STAGE/web" "$ROOT/dist"
if [[ -n "$CORE_BIN" && -f "$CORE_BIN" ]]; then
  cp "$CORE_BIN" "$STAGE/clashx-core"
else
  "$ROOT/scripts/build_core.sh" desktop linux amd64 "$STAGE/clashx-core"
fi
chmod +x "$STAGE/clashx-core"
cp -a "$WEB_DIR"/. "$STAGE/web/"
cp -R "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$ROOT/licenses" "$STAGE/"

cat > "$STAGE/start.sh" <<'START'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
export CLASHX_WEB_DIR="${CLASHX_WEB_DIR:-$PWD/web}"
exec ./clashx-core web "$@"
START
chmod +x "$STAGE/start.sh"

cat > "$STAGE/README-web.txt" <<'README'
Clash-X Web 服务端（Linux amd64）
=================================

1. 直接运行：
     CLASHX_SECRET=你的登录密钥 ./start.sh

   常用环境变量：
     CLASHX_SECRET       登录密钥（不设置则自动生成随机密钥，重启后会变化）
     CLASHX_WEB_LISTEN   监听地址，默认 :8080
     CLASHX_CONFIG       Mihomo 配置文件路径；不指定时使用数据目录下的 config.yaml（首次自动生成直连示例配置）
     CLASHX_HOME         数据目录（默认 ~/.config/ClashX）
     CLASHX_PUBLIC_URL   生成登录链接时使用的外部地址，例如 https://clash.example.com
     CLASHX_WEB_DIR      Web 静态资源目录（start.sh 已默认为本目录下的 web）

2. 启动后终端会打印：
     登录链接 (Login URL): http://<ip>:8080/?token=<密钥>

3. 在浏览器打开登录链接即可自动登录。登录成功后浏览器会保存 HttpOnly Cookie，
   之后直接访问 http://<ip>:8080/ 即可，无需再次输入密钥。

4. 浏览器只访问本服务，所有 API 与 WebSocket 请求由本服务反向代理到内部 Mihomo
   控制器，界面中不需要填写后端地址或密钥。若暴露到公网，请在前方使用 HTTPS 反向代理。
README

TAR_PATH="$ROOT/dist/Clash-X-${VERSION}-web-linux-amd64.tar.gz"
tar -C "$ROOT/dist" -czf "$TAR_PATH" Clash-X-web
rm -rf "$STAGE"
echo "Built $TAR_PATH"
