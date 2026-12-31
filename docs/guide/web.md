# Web 部署

[文档首页](../README.md) · [从源码构建](../development/build.md)

Web 版管理的是**运行服务的那台 Linux 服务器**，不会自动接管浏览器所在电脑的流量。压缩包只含一个 `clashx-web` 可执行文件，已内嵌 Mihomo、Flutter 页面、资源与许可声明。

首页「出口检测」按服务端实际的 TUN 状态选择路径：关闭 TUN 时绕过 Mihomo 代理端口，开启 TUN 时交给 Mihomo。Docker 中显示的是容器发起请求的出口。

## 手机浏览器

控制台保留单行顶部导航和桌面布局，桌面布局最小宽度 1024 CSS 像素。手机打开时默认显示整页宽度，支持双指缩放和平移；竖屏、横屏会自动适配。反向代理需允许同源内页嵌入，否则缩放可能不可用。

## 在本机试用

用 `uname -m` 选择架构：`x86_64` 用 `web-linux-amd64`，`aarch64` 用 `web-linux-arm64`。下载并[核对](faq.md)归档后在空目录解压运行：

```bash
tar -xzf Clash-X-0.8.16-web-linux-amd64.tar.gz
./clashx-web --listen 127.0.0.1:8080
```

打开启动日志里的**登录链接**。浏览器会用链接中的密钥换取 HttpOnly Cookie，随后跳转到不带密钥的地址；之后直接访问 `http://127.0.0.1:8080/` 即可。未设置 `CLASHX_SECRET` 时每次重启都会生成新密钥。按 `Ctrl+C` 停止服务，关闭浏览器不会停止它。

**登录链接具有管理权限**，不要转发或公开包含它的日志、浏览器历史和访问记录。会话最长 30 天；变更密钥并重启可使旧会话失效。登录同一服务的所有人共享配置库和内核，可查看订阅地址、原始 YAML 和节点凭据；只向可信管理员开放登录权限，远程访问使用 HTTPS。

## 服务配置

| 环境变量 | 参数 | 默认行为 |
| --- | --- | --- |
| `CLASHX_SECRET` | 仅环境变量 | 随机生成；长期运行请使用固定随机值。 |
| `CLASHX_WEB_LISTEN` | `--listen` | `:8080`；本机或反向代理场景请显式指定 `127.0.0.1:8080`。 |
| `CLASHX_HOME` | `--home` | 系统配置目录下的 `ClashX`，通常为 `~/.config/ClashX`。 |
| `CLASHX_CONFIG` | `--config` | 指定时从该文件启动且不改写；未指定时优先恢复 `profiles.json` 的运行配置，没有时读取或创建 `config.yaml`。 |
| `CLASHX_PUBLIC_URL` | `--public-url` | 仅指定启动日志中登录链接的地址；留空或无效时自动生成。 |

启动日志会打印登录链接。不要把 `CLASHX_SECRET`、登录链接或数据目录中的配置放进公开日志或仓库。

## Docker

镜像位于 `ghcr.io/myflv/clash-x:0.8.16`（也提供 `latest`），支持 Linux x64 和 ARM64。镜像基于固定摘要的 Alpine 3.22，包含 CA 证书、时区数据和 `/usr/share/licenses/Clash-X/` 许可文件，默认时区 `Asia/Shanghai`，监听容器内 `0.0.0.0:8080`，数据目录 `/data`。

**容器默认直接以 `root`（UID 0）运行。** 这样 `cap_add: NET_ADMIN` 才能与 `/dev/net/tun` 配合创建 TUN；不需要 `privileged: true`。`network_mode: host` 会让 TUN 路由和 DNS 变更直接作用于宿主机，请确认服务器有可用的恢复方式。

最小 Compose 配置：

```yaml
services:
  clash-x:
    image: ghcr.io/myflv/clash-x:0.8.16
    restart: unless-stopped
    network_mode: host
    cap_add:
      - NET_ADMIN
    devices:
      - /dev/net/tun:/dev/net/tun
    environment:
      - TZ=Asia/Shanghai
      - CLASHX_WEB_LISTEN=0.0.0.0:7080
      - CLASHX_SECRET=请替换为固定随机密钥
    volumes:
      - ./data:/data
```

```bash
docker compose up -d
docker compose logs -f
```

用 `openssl rand -hex 24` 生成并保存固定的 `CLASHX_SECRET`。首次使用时打开 `docker compose logs` 打印的登录链接。更新前备份整个 `/data` 目录，重建容器时保留挂载和固定的 `CLASHX_SECRET`。

- 不要在无法本地登录的远程机器上直接测试 `network_mode: host` 的 TUN 变更；远程访问请放在 HTTPS 反向代理后并限制来源。
- 未设置 `tun` 时默认启用虚拟网卡；`find-process-mode` 由 Mihomo 按需处理。已有配置中显式设置的值仍然生效。
- 完全不使用 TUN 时，可在首次启动前于 `config.yaml` 写入 `tun: {enable: false}`，去掉 `network_mode: host`、`cap_add` 和 `devices`，改用端口映射（例如 `-p 127.0.0.1:7080:8080`）。
- 镜像健康检查通过容器内 `127.0.0.1` 访问首页，端口跟随 `CLASHX_WEB_LISTEN`。

## 远程访问

### 多入口访问

同一容器可同时通过内网 IP 和网关/反向代理域名访问，各入口保存独立登录 Cookie，共享同一份配置和节点选择。需要通过 HTTPS 入口登录时，把 Clash-X 登录链接的 `/?token=…` 部分接到该 HTTPS 地址后访问一次，不要把参数填到第三方登录页。

控制台接口返回 401 时在当前入口重新登录；切换节点返回 403 时刷新控制台并检查网关是否改写或移除来源请求头；没有实时流量时确认网关支持 WebSocket 升级。

### 自建反向代理

使用专用域名，将服务监听限制在回环地址或可信内网。通过 HTTPS 代理转发 `/` 和 `/api/`，支持 WebSocket 升级；保留浏览器发送的 `Origin`、`X-ClashX-Origin` 和 Cookie，转发 `Set-Cookie`；建议设置 `X-Forwarded-Proto: https`。不要记录查询参数或 Cookie，也不要把混合代理端口或内核控制端口暴露到公网。

### 服务器网络与权限

添加或更新「订阅链接」时由 `clashx-web` 后端代为下载。服务器必须能直接访问订阅地址；单次最多读取 4 MB、最长约 30 秒。指向本机、内网、链路本地、共享地址及其他保留网段的订阅地址会被拒绝，这类地址请在本机下载后通过「本地文件」导入。Web 不能修改浏览器设备的系统代理。
