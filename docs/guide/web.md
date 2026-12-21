# Web 部署

[文档首页](../README.md) · [从源码构建](../development/build.md)

Web 版管理的是**运行服务的那台 Linux 服务器**，不会自动接管浏览器所在电脑的流量。v0.2 的压缩包只包含一个 `clashx-web` 可执行文件。Mihomo、Flutter 页面、CanvasKit、图标、字体资源和许可声明都在程序内，不需要另装 Web 服务器，也不需要 `web/` 或 `start.sh`。中文界面的常用字形随程序提供。对于配置里少见的文字或表情符号，Flutter 仍可能尝试从外部加载补充字体。

## 在本机试用

下载并[核对](faq.md) `Clash-X-0.3.8-web-linux-amd64.tar.gz`，在 Linux x64 的空目录中运行：

```bash
tar -xzf Clash-X-0.3.8-web-linux-amd64.tar.gz
./clashx-web --listen 127.0.0.1:8080
```

打开启动日志里的**登录链接**。浏览器会用链接中的密钥换取 HttpOnly Cookie，随后跳转到不带密钥的地址。已登录时直接访问 `http://127.0.0.1:8080/` 即可。未设置 `CLASHX_SECRET` 时，每次重启都会生成新密钥。按 `Ctrl+C` 停止服务，关闭浏览器不会停止它。

**登录链接具有管理权限**，不要转发，也不要把包含它的启动日志、浏览器历史或代理访问日志公开给他人。会话最长 30 天；变更密钥并重启可使旧会话失效。

![Web 版连接页，使用模拟数据](../screenshots/v0.2.0/web-connections-light.png)

上图为演示数据。浏览器保存自己的配置列表，登录并不加密浏览器存储。所有使用者操作同一个内核，切换节点、应用配置、修改出站模式或启用虚拟网卡会影响其他人。避免在共享浏览器保存订阅。

## 服务配置

| 环境变量 | 参数 | 默认行为 |
| --- | --- | --- |
| `CLASHX_SECRET` | 仅环境变量 | 随机生成。长期运行时，通过服务管理器的私有环境文件提供足够长的随机值。 |
| `CLASHX_WEB_LISTEN` | `--listen` | `:8080`，可能监听所有网卡。本机或反向代理场景请显式指定 `127.0.0.1:8080`。 |
| `CLASHX_HOME` | `--home` | 系统配置目录下的 `ClashX`，通常是 `~/.config/ClashX`。存放配置、地理数据和缓存。 |
| `CLASHX_CONFIG` | `--config` | 默认使用数据目录下的 `config.yaml`，首次启动会创建直连示例。显式指定的文件必须已存在。 |
| `CLASHX_PUBLIC_URL` | `--public-url` | 用于生成登录链接。反向代理后填写外部 HTTPS 地址，例如 `https://proxy.example.org`。 |

程序本身是单文件，**运行数据仍需可写目录**。升级时先备份配置和数据，停止旧服务，换用新程序并指定原来的数据目录。v0.1 的 `clashx-core web`、`--web-dir` 和 `CLASHX_WEB_DIR` 不再使用。浏览器中应用的内容不等于启动文件；要让服务重启时加载特定配置，请维护 `config.yaml` 或指定 `--config`。

## Docker

v0.3.8 起可在 Linux amd64 上用 Docker 运行自带 Web 页面和内核的服务。镜像为 `ghcr.io/myflv/clash-x:0.3.8`，也提供 `latest`；版本标签适合长期部署。镜像基于固定摘要的 Alpine 3.22，包含 CA 证书、时区数据和 `/usr/share/licenses/Clash-X/` 许可文件，默认时区 `Asia/Shanghai`，默认监听容器内 `0.0.0.0:8080`，数据目录 `/data`。

**容器默认直接以 `root`（UID 0）运行。** 这样做是为了让 `cap_add: NET_ADMIN` 真正提供有效的 `CAP_NET_ADMIN`，配合 `/dev/net/tun` 创建虚拟网卡（TUN）。Docker 不会给这里的非 root 进程授予有效能力。仍不需要 `privileged: true`。将容器直接作为宿主机的代理/虚拟网卡来用、避免在宿主机安装客户端，正是这套配置的用途；`network_mode: host` 会让 TUN 的路由和 DNS 变更直接作用于宿主机，请确认服务器有可用的恢复方式。

以下是按 Clash-X 自己的环境变量和数据目录编写的最小 Compose（旧 `mihomo-ui` 的 `UI_LISTEN`、`UI_PASSWORD` 和 `/data/mihomo-ui` 不适用）：

```yaml
services:
  clash-x:
    image: ghcr.io/myflv/clash-x:0.3.8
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
      - CLASHX_PUBLIC_URL=http://服务器IP:7080
    volumes:
      - ./data:/data
```

```bash
docker compose up -d
docker compose logs -f
```

`CLASHX_WEB_LISTEN` 是 `clashx-web` 从一开始就使用的原生监听变量，也对应命令行参数 `--listen`；默认 `:8080`，镜像内显式设为 `0.0.0.0:8080`，Compose 示例将其改为宿主机 `7080`。`CLASHX_SECRET` 是原生登录密钥变量，对应登录链接中的 token；请用 `openssl rand -hex 24` 生成后固定保存，并把 `CLASHX_PUBLIC_URL` 换成服务器实际 IP 或域名。首次用 `docker compose logs` 打印的登录链接访问，登录后直接打开 `http://服务器IP:7080/`。`network_mode: host` 已共享宿主机网络，不需要也不应再配置 `ports`；`TZ` 镜像已有默认值，可保留或删除。

数据全部位于 `/data`：首次启动生成 `/data/config.yaml` 和地理数据。升级时保留该目录挂载和固定的 `CLASHX_SECRET`，停止并删除旧容器后用新版本标签重建；不要在升级时删除数据目录。浏览器本地保存的配置列表不在 `/data` 中。宿主机没有 `/dev/net/tun` 时需先启用 TUN 内核模块。

注意：

- `network_mode: host` 下 TUN 会修改宿主机的路由和 DNS，操作前确认可以恢复网络，不要在无法本地登录的远程机器上直接试错。
- Web 控制台会监听在指定端口；不要直接暴露到公网，远程访问请放在 HTTPS 反向代理后并限制来源。不要在日志或仓库中公开登录链接和 `CLASHX_SECRET`。
- 服务默认启用虚拟网卡（TUN）和 `find-process-mode: always`。配置文件未写 `tun` 或 `find-process-mode` 时自动采用这些默认值，已有的显式值（包括关闭 TUN 或 `strict`）保持不变。首次启动生成的新默认配置也包含这两项。
- 如果完全不使用 TUN，可在 `config.yaml` 显式写 `tun: {enable: false}`，去掉 `network_mode: host`、`cap_add` 和 `devices`，改用端口映射，例如 `-p 127.0.0.1:7080:8080`；容器仍以 root 运行，但不需要额外能力。
- 镜像健康检查请求容器内 `http://127.0.0.1:8080/`。本地构建方法见[构建说明](../development/build.md)。

## 远程访问

建议使用独立的非特权账户和专用域名，服务仅监听回环地址，由可信的 HTTPS 反向代理转发根路径 `/` 和 `/api/`。保留 WebSocket 升级头，覆盖 `X-Forwarded-Proto` 为真实协议，避免记录查询参数或 Cookie。`--public-url` 只决定登录地址，不会自行配置 TLS、访问控制或防火墙。不要把混合代理端口或内核控制端口直接暴露到公网。

如果页面可以打开但没有实时流量，检查代理是否支持 WebSocket。添加或更新「订阅链接」时，由 `clashx-web` 后端代为下载，因此不受订阅服务商的浏览器跨域限制，但服务器自身必须能直接访问该订阅地址；如果宿主机 TUN 把系统 DNS 返回为 Fake-IP，后端会改用固定公网 IP 的公共 DoH 解析真实地址，再执行同样的公网地址校验。单次最多读取 4 MB，最长约 30 秒。为避免被用来访问服务器内部资源，指向本机、内网、链路本地、共享地址及其他保留网段的订阅地址会被拒绝；这类地址或必须经代理访问的订阅，可先在本机下载后通过「本地文件」导入。Web 不能修改浏览器设备的系统代理。远程切换服务器虚拟网卡可能改变管理连接的路由，需事先确认权限和恢复方式。
