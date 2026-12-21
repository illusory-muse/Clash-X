# Web 部署

[文档首页](../README.md) · [从源码构建](../development/build.md)

Web 版管理的是**运行服务的那台 Linux 服务器**，不会自动接管浏览器所在电脑的流量。v0.2 的压缩包只包含一个 `clashx-web` 可执行文件。Mihomo、Flutter 页面、CanvasKit、图标、字体资源和许可声明都在程序内，不需要另装 Web 服务器，也不需要 `web/` 或 `start.sh`。中文界面的常用字形随程序提供。对于配置里少见的文字或表情符号，Flutter 仍可能尝试从外部加载补充字体。

## 在本机试用

下载并[核对](faq.md) `Clash-X-0.3.3-web-linux-amd64.tar.gz`，在 Linux x64 的空目录中运行：

```bash
tar -xzf Clash-X-0.3.3-web-linux-amd64.tar.gz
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

v0.3.3 起可在 Linux amd64 上用 Docker 运行同一个自带 Web 页面和内核的服务，不需要另装运行时依赖。镜像为 `ghcr.io/myflv/clash-x:0.3.3`，也提供 `latest` 标签；版本标签适合长期部署。镜像以非 root 的 UID/GID `10001` 运行，默认监听容器内 `0.0.0.0:8080`，数据目录 `/data`，已包含 CA 证书、时区数据和 `/usr/share/licenses/Clash-X/` 下的许可文件。不要用 `--privileged` 或 `--network host` 启动，也不要暴露混合代理端口到公网。

```bash
docker volume create clash-x-data
docker run -d --name clash-x --restart unless-stopped \
  -p 127.0.0.1:8080:8080 \
  -e CLASHX_SECRET="$(openssl rand -hex 24)" \
  -e CLASHX_PUBLIC_URL="http://127.0.0.1:8080" \
  -v clash-x-data:/data \
  ghcr.io/myflv/clash-x:0.3.3
docker logs clash-x
```

容器首次启动会在卷中生成 `/data/config.yaml` 和地理数据，日志会打印登录链接。把命令中的 `CLASHX_SECRET` 换成长时间固定的随机值，否则重建容器会改变密钥并使旧登录 Cookie 失效；不要把真实密钥提交到仓库。映射到其他主机端口或域名时同步修改 `CLASHX_PUBLIC_URL`；HTTPS 反向代理后填写外部 HTTPS 地址并保留 WebSocket 升级头。如果改用主机目录挂载，请先准备目录并设为 `sudo chown 10001:10001 .clash-x-data`，再挂载 `-v "$PWD/.clash-x-data:/data"`。浏览器保存的配置列表仍位于浏览器本地，只有 `/data` 是服务端持久数据。

镜像健康检查请求容器内 `http://127.0.0.1:8080/`。更新时先备份卷或 `config.yaml`，停止并删除旧容器，拉取新版本标签后以相同的卷、端口、密钥和环境变量重新创建；不要升级时删除数据卷。镜像只封装发布归档中的 `clashx-web`，本地构建方法见[构建说明](../development/build.md)。

## 远程访问

建议使用独立的非特权账户和专用域名，服务仅监听回环地址，由可信的 HTTPS 反向代理转发根路径 `/` 和 `/api/`。保留 WebSocket 升级头，覆盖 `X-Forwarded-Proto` 为真实协议，避免记录查询参数或 Cookie。`--public-url` 只决定登录地址，不会自行配置 TLS、访问控制或防火墙。不要把混合代理端口或内核控制端口直接暴露到公网。

如果页面可以打开但没有实时流量，检查代理是否支持 WebSocket。添加或更新「订阅链接」时，由 `clashx-web` 后端代为下载，因此不受订阅服务商的浏览器跨域限制，但服务器自身必须能直接访问该订阅地址；单次最多读取 4 MB，最长约 30 秒。为避免被用来访问服务器内部资源，指向本机、内网、链路本地、共享地址及其他保留网段的订阅地址会被拒绝；这类地址或必须经代理访问的订阅，可先在本机下载后通过「本地文件」导入。Web 不能修改浏览器设备的系统代理。远程切换服务器虚拟网卡可能改变管理连接的路由，需事先确认权限和恢复方式。
