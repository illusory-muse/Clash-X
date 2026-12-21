# Web 部署

[文档首页](../README.md) · [从源码构建](../development/build.md)

Web 版管理的是**运行服务的那台 Linux 服务器**，不会自动接管浏览器所在电脑的流量。v0.2 的压缩包只包含一个 `clashx-web` 可执行文件。Mihomo、Flutter 页面、CanvasKit、图标、字体资源和许可声明都在程序内，不需要另装 Web 服务器，也不需要 `web/` 或 `start.sh`。中文界面的常用字形随程序提供。对于配置里少见的文字或表情符号，Flutter 仍可能尝试从外部加载补充字体。

## 在本机试用

下载并[核对](faq.md) `Clash-X-0.3.4-web-linux-amd64.tar.gz`，在 Linux x64 的空目录中运行：

```bash
tar -xzf Clash-X-0.3.4-web-linux-amd64.tar.gz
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

v0.3.4 起可在 Linux amd64 上用 Docker 运行自带 Web 页面和内核的服务，不需要另装运行时依赖。镜像为 `ghcr.io/myflv/clash-x:0.3.4`，也提供 `latest` 标签。镜像基于固定摘要的 Alpine 3.22，包含 CA 证书、时区数据与 `/usr/share/licenses/Clash-X/` 许可文件。

**容器默认直接以 `root`（UID 0）运行。** 这不是为了写入数据，而是为了让 `cap_add: NET_ADMIN` 提供有效的 `CAP_NET_ADMIN`，配合 `/dev/net/tun` 在容器内使用虚拟网卡（TUN）。Docker 的 `cap_add` 不会让这里的非 root 进程获得有效能力。仍然不需要 `privileged: true`；只授予 `NET_ADMIN` 和 TUN 设备即可。宿主机没有 `/dev/net/tun` 时先启用 TUN 内核模块，并先在测试环境确认能恢复网络。

下面 Compose 与旧 `mihomo-ui` 部署结构一致，可直接在服务器上创建 `docker-compose.yml`：

```yaml
services:
  clash-x:
    image: ghcr.io/myflv/clash-x:0.3.4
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
      - ./data:/data/mihomo-ui
```

```bash
docker compose up -d
docker compose logs -f
```

`network_mode: host` 已共享宿主机网络，不需要再写 `ports`，`ports` 在该模式下会被 Docker 忽略。用服务器实际 IP 或域名替换 `CLASHX_PUBLIC_URL`；`CLASHX_SECRET` 请用 `openssl rand -hex 24` 生成后固定保存，不要把真实值提交到仓库。首次启动可在日志中查看登录链接，登录后使用 `http://服务器IP:7080/`。容器默认时区已是 `Asia/Shanghai`，显式写入环境变量便于迁移。

数据目录默认是 `/data/mihomo-ui`，首次启动会生成 `config.yaml`、地理数据和缓存；如果数据目录根下已有 `/data/config.yaml`（v0.3.3 的 `/data` 卷布局），入口脚本会继续使用 `/data`。为兼容旧 Compose，未设置 `CLASHX_WEB_LISTEN` 时会读取 `UI_LISTEN`，未设置 `CLASHX_SECRET` 时会读取 `UI_PASSWORD`；后两个新变量更明确，建议新部署直接使用，弱密码会降低控制台安全性。只兼容旧环境变量和挂载路径，不保证旧 `mihomo-ui` 的数据文件与 Clash-X 通用；升级前先备份，最好挂载新的空目录。

TUN 会在服务器网络命名空间中创建网卡、修改路由和 DNS，`network_mode: host` 时影响宿主机。确认服务器能通过其他方式登录并准备好恢复方法，不要在远程生产机上直接试错。Web 控制台监听 `7080` 等端口后，防火墙只应允许可信来源；公网使用请放在 HTTPS 反向代理后。不要把 Mihomo 混合代理端口或控制 API 暴露到公网。如果只需要 Web 控制台而不使用 TUN，可以去掉 `network_mode: host`、`cap_add`、`/dev/net/tun`，只保留 `-p 127.0.0.1:7080:8080` 之类的端口映射；容器仍会以 root 运行，但不需要额外内核能力。

镜像健康检查请求容器内 `http://127.0.0.1:8080/`。验证 TUN 是否生效可在容器启动并开启虚拟网卡后检查日志及容器网络接口；切换节点、修改配置或关闭虚拟网卡前确认 Web 连接仍可用。升级时保留数据目录和固定的 `CLASHX_SECRET`，停止并删除旧容器后用新版本标签重建；不要删除数据目录。本地构建方法见[构建说明](../development/build.md)。

## 远程访问

建议使用独立的非特权账户和专用域名，服务仅监听回环地址，由可信的 HTTPS 反向代理转发根路径 `/` 和 `/api/`。保留 WebSocket 升级头，覆盖 `X-Forwarded-Proto` 为真实协议，避免记录查询参数或 Cookie。`--public-url` 只决定登录地址，不会自行配置 TLS、访问控制或防火墙。不要把混合代理端口或内核控制端口直接暴露到公网。

如果页面可以打开但没有实时流量，检查代理是否支持 WebSocket。添加或更新「订阅链接」时，由 `clashx-web` 后端代为下载，因此不受订阅服务商的浏览器跨域限制，但服务器自身必须能直接访问该订阅地址；单次最多读取 4 MB，最长约 30 秒。为避免被用来访问服务器内部资源，指向本机、内网、链路本地、共享地址及其他保留网段的订阅地址会被拒绝；这类地址或必须经代理访问的订阅，可先在本机下载后通过「本地文件」导入。Web 不能修改浏览器设备的系统代理。远程切换服务器虚拟网卡可能改变管理连接的路由，需事先确认权限和恢复方式。
