# Web 部署

[文档首页](../README.md) · [从源码构建](../development/build.md)

Web 版管理的是**运行服务的那台 Linux 服务器**，不会自动接管浏览器所在电脑的流量。压缩包只包含一个 `clashx-web` 可执行文件。Mihomo、Flutter 页面、CanvasKit、图标、字体资源和许可声明都在程序内，不需要另装 Web 服务器，也不需要 `web/` 或 `start.sh`。中文界面的常用字形随程序提供。对于配置里少见的文字或表情符号，Flutter 仍可能尝试从外部加载补充字体。

从 v0.6.3 起，首页「出口检测」按服务端实际的 TUN 状态选择路径。关闭 TUN 时，检测请求绕过 Mihomo 的代理端口。开启 TUN 时，请求交给 Mihomo，实际出口由当前模式和规则决定。使用 Docker 时，页面显示容器发起请求的出口，浏览器所在设备可能使用不同的出口。

## 手机浏览器

从 v0.7.2 起，Web 控制台保留单行顶部导航和桌面布局。手机打开时默认显示整页宽度，双指张开放大，单指移动查看局部。双指合拢回到整页宽度后，单指上下滑动可滚动节点、连接和日志列表。横屏时文字和按钮更大。

如果首页只看到「本次流量」一行，下方留有大片空白，请把 Web 服务或 Docker 镜像升级到 v0.7.3 或更高版本，再刷新页面。若反向代理缓存了旧版页面，请清理其 `console.html` 缓存。触屏设备上，控制台会限制内部画布的像素数，避免部分浏览器裁掉顶部内容。

控制台通过同源内页保持缩放前后的点击位置一致。如果反向代理禁止同源页面嵌入，浏览器会尝试直接打开控制台，此时双指缩放可能不可用。

## 在本机试用

下载并[核对](faq.md) `Clash-X-0.7.3-web-linux-amd64.tar.gz`，在 Linux x64 的空目录中运行：

```bash
tar -xzf Clash-X-0.7.3-web-linux-amd64.tar.gz
./clashx-web --listen 127.0.0.1:8080
```

打开启动日志里的**登录链接**。浏览器会用链接中的密钥换取 HttpOnly Cookie，随后跳转到不带密钥的地址。已登录时直接访问 `http://127.0.0.1:8080/` 即可。未设置 `CLASHX_SECRET` 时，每次重启都会生成新密钥。按 `Ctrl+C` 停止服务，关闭浏览器不会停止它。

**登录链接具有管理权限**，不要转发，也不要把包含它的启动日志、浏览器历史或代理访问日志公开给他人。会话最长 30 天；变更密钥并重启可使旧会话失效。

![Web 版连接页，使用模拟数据](../screenshots/v0.2.0/web-connections-light.png)

上图为演示数据。**登录同一服务的所有人共享配置库和内核**，可以查看订阅地址、原始 YAML 和节点凭据。请只向可信管理员提供登录权限，并使用 HTTPS。

## 服务配置

| 环境变量 | 参数 | 默认行为 |
| --- | --- | --- |
| `CLASHX_SECRET` | 仅环境变量 | 随机生成。长期运行时，通过服务管理器的私有环境文件提供足够长的随机值。 |
| `CLASHX_WEB_LISTEN` | `--listen` | `:8080`，可能监听所有网卡。本机或反向代理场景请显式指定 `127.0.0.1:8080`。 |
| `CLASHX_HOME` | `--home` | 系统配置目录下的 `ClashX`，通常是 `~/.config/ClashX`。存放配置、地理数据和缓存。 |
| `CLASHX_CONFIG` | `--config` | 指定时从该文件启动，不改写它。未指定时优先恢复 `profiles.json` 中的运行配置；没有时读取或创建 `config.yaml`。 |
| `CLASHX_PUBLIC_URL` | `--public-url` | 可选，仅指定启动日志中登录链接的地址。填写格式为 `http(s)://主机[:端口]`。留空或格式无效时自动生成登录地址，不限制控制台的访问地址。 |

**配置存储**：名称、订阅地址、原文、更新时间、当前选择及运行配置保存在数据目录的 `profiles.json`。更换设备或清除浏览器数据不会丢失服务端配置。模式和虚拟网卡开关也由服务保存。多个设备同时编辑发生冲突时，重新打开最新内容后再保存。使用 `--config` 临时启动时，改名和切换模式不会改掉下次常规启动的默认配置。

每个数据目录只运行一个 `clashx-web` 实例。启动时报 `cannot lock data directory` 时，检查是否有另一个实例或容器正在使用同一目录，再检查存储卷是否支持文件锁。多个管理员可以同时连接同一个服务。升级后请刷新页面，让控制台与服务端使用同一版协议。从 v0.6.0 升级且使用配置库时，请再点一次当前配置卡片，按原文重新生成运行配置，避免沿用旧版自动添加的 [`empty-fallback: REJECT`](profiles.md#代理组没有节点时会怎样)。

控制台的 `/api/` 只开放页面所需的操作。第三方工具调用未列入清单的 Mihomo 路径会收到 HTTP 403。

## Docker

可在 Linux amd64 上用 Docker 运行自带 Web 页面和内核的服务。镜像为 `ghcr.io/myflv/clash-x:0.7.3`，也提供 `latest`；版本标签适合长期部署。镜像基于固定摘要的 Alpine 3.22，包含 CA 证书、时区数据和 `/usr/share/licenses/Clash-X/` 许可文件，默认时区 `Asia/Shanghai`，默认监听容器内 `0.0.0.0:8080`，数据目录 `/data`。

**容器默认直接以 `root`（UID 0）运行。** 这样做是为了让 `cap_add: NET_ADMIN` 真正提供有效的 `CAP_NET_ADMIN`，配合 `/dev/net/tun` 创建虚拟网卡（TUN）。Docker 不会给这里的非 root 进程授予有效能力。仍不需要 `privileged: true`。将容器直接作为宿主机的代理/虚拟网卡来用、避免在宿主机安装客户端，正是这套配置的用途；`network_mode: host` 会让 TUN 的路由和 DNS 变更直接作用于宿主机，请确认服务器有可用的恢复方式。

最小 Compose 配置：

```yaml
services:
  clash-x:
    image: ghcr.io/myflv/clash-x:0.7.3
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

`CLASHX_WEB_LISTEN` 指定监听地址，对应命令行参数 `--listen`。镜像默认监听 `0.0.0.0:8080`，示例改用宿主机的 `7080` 端口。使用 `network_mode: host` 时无需配置 `ports`。镜像已有默认时区，可省略 `TZ`。

用 `openssl rand -hex 24` 生成并保存固定的 `CLASHX_SECRET`。首次使用时，打开 `docker compose logs` 打印的登录链接。如果自动生成的地址不可达，只替换链接中 `/?token=` 之前的部分，保留后面的登录参数。登录后直接访问 `http://服务器IP:7080/` 即可。

更新前备份整个 `/data` 目录。重建容器时保留挂载和固定的 `CLASHX_SECRET`。

注意：

- `network_mode: host` 下 TUN 会修改宿主机的路由和 DNS，操作前确认可以恢复网络，不要在无法本地登录的远程机器上直接试错。
- Web 控制台会监听在指定端口；不要直接暴露到公网，远程访问请放在 HTTPS 反向代理后并限制来源。不要在日志或仓库中公开登录链接和 `CLASHX_SECRET`。
- 未设置 `tun` 时默认启用虚拟网卡。`find-process-mode` 由 Mihomo 按需处理，不再默认设为 `always`。已有配置中显式设置的值仍然生效。
- 如果完全不使用 TUN，首次启动前可在 `config.yaml` 写 `tun: {enable: false}`，去掉 `network_mode: host`、`cap_add` 和 `devices`，改用端口映射，例如 `-p 127.0.0.1:7080:8080`。已有运行配置时以实际启动来源为准。
- 镜像健康检查通过容器内的 `127.0.0.1` 访问首页，端口跟随 `CLASHX_WEB_LISTEN`（默认 `8080`）。本地构建方法见[构建说明](../development/build.md)。

## 远程访问

### 同时使用内网 IP 和绿联 UGLink

同一个容器可以同时通过内网 IP 和绿联 Docker 端口链接（`ugdocker.link`）访问。无需填写 `CLASHX_PUBLIC_URL`。如果已填内网地址，可以保留。升级后请刷新页面，确保浏览器加载了新版控制台。

1. 在内网使用服务器 IP 和端口打开 Clash-X 登录链接。
2. 在外网先登录绿联，打开该容器的 Docker 端口链接。确认地址栏是自己 NAS 的 HTTPS 控制台地址，再将 Clash-X 登录链接中的 `/?token=…` 部分接到这个地址后访问一次。不要把参数填到绿联账号登录页。
3. 两个地址各自保存登录 Cookie。之后直接打开对应的控制台地址即可。两边共用同一份配置和节点选择。

浏览器会在 WebSocket 握手和应用清单请求中自动携带相应的 Cookie。若清单请求跳转到绿联登录页，请先检查绿联登录状态。控制台接口返回 401 时，请在当前入口重新登录 Clash-X。如果切换节点仍返回 403，请刷新控制台并检查网关是否改写或移除了来源请求头。若切换正常但没有实时流量，请确认网关支持 WebSocket 升级，握手成功时状态码为 101。

### 自建反向代理

建议使用专用域名，将服务监听地址限制在回环地址或可信内网。通过 HTTPS 代理转发根路径 `/` 和 `/api/`，支持 WebSocket 升级。保留浏览器发送的 `Origin`、`X-ClashX-Origin` 和 Cookie，并转发响应中的 `Set-Cookie`。禁止代理替浏览器生成来源请求头或开放跨域访问。建议由代理设置 `X-Forwarded-Proto: https`，让首次登录的 Cookie 带上 `Secure`。不要记录查询参数或 Cookie，也不要把混合代理端口或内核控制端口直接暴露到公网。

### 服务器网络权限

添加或更新「订阅链接」时，由 `clashx-web` 后端代为下载，因此不受订阅服务商的浏览器跨域限制，但服务器自身必须能直接访问该订阅地址；如果宿主机 TUN 把系统 DNS 返回为 Fake-IP，后端会改用固定公网 IP 的公共 DoH 解析真实地址，再执行同样的公网地址校验。单次最多读取 4 MB，最长约 30 秒。为避免被用来访问服务器内部资源，指向本机、内网、链路本地、共享地址及其他保留网段的订阅地址会被拒绝；这类地址或必须经代理访问的订阅，可先在本机下载后通过「本地文件」导入。Web 不能修改浏览器设备的系统代理。远程切换服务器虚拟网卡可能改变管理连接的路由，需事先确认权限和恢复方式。
