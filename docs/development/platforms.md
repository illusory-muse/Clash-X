# 平台注意事项

[文档首页](../README.md) · [架构](architecture.md) · [构建与测试](build.md)

这里记录重构或升级依赖时容易破坏的约束。

## 共用控制器

Mihomo 控制器入口异步启动，[`controller.go`](../../core/internal/cxcore/controller.go) 同步绑定监听器并用 `go:linkname` 复用指定版本的认证路由，依赖上游非公开签名。升级前核对 `hub/route/server.go` 的 `router`、认证和路由注册顺序，并运行 Go 竞态、Android 回调、桌面重启和 Web 登录测试。

关闭 HTTP Server 不会回收已升级的 WebSocket；重启前取消旧会话流、关闭监听并等待端口释放。先认证、限长并读完请求体，再取生命周期锁；普通请求用读锁，配置写入与停止用写锁，旧控制器不能改写新实例。DNS 对外监听由宿主同步绑定并确认 TCP/UDP 均已启动。提权辅助进程的日志、规则数据与缓存复制限制在 home 根目录内，不跟随外部符号链接。混合端口预检同时覆盖 TCP/UDP，并沿用 `allow-lan` 与 `bind-address`。

## TUN 地址与 IPv6

TUN 接口地址统一固定：运行配置中的 `dns.fake-ip-range` 规整为 `198.18.0.1/16`，对应 TUN IPv4 `198.18.0.1/30`。顶层 `ipv6: true` 时固定 `fdfe:dcba:9876::1/126`，`ipv6: false` 时不分配 IPv6。`dns.ipv6` 由配置独立控制，不做强制覆盖；实际 DNS IPv6 解析需要顶层 `ipv6: true` 且 `dns.ipv6: true`，它只影响 AAAA 解析，不决定 TUN IPv6。Mihomo 要求宿主机有全局 IPv6 地址才启用 TUN IPv6，只有 `fe80::` 时不会分配。

## 桌面

- 普通启动使用独立进程，`--parent-pid` 约束进程寿命；启动内核优先使用配置的有效 `mixed-port`，否则使用 `7890`，TCP 或 UDP 不可用则请求临时空闲端口，端口不写入用户设置。
- 系统代理写入前保存接管记录：Windows 使用 WinINet 连接选项与用户 DPAPI，macOS 通过 SystemConfiguration 按服务 ID 对应，GNOME 保存手动端点、认证开关与原模式。只还原仍归本应用控制的值，不覆盖外部修改；无法还原时保留备份并提示“系统代理待还原”。
- macOS 提权启动通过 AppleScript 返回实际内核 PID，退出通过本机控制器确认进程退出；Windows 提权使用 `ShellExecuteExW` 并保留进程句柄，不经 PowerShell 拼接参数。
- 关闭按钮、系统关闭请求及 macOS 红色关闭按钮默认隐藏到托盘，无法确认托盘可用时最小化。完整退出先确认草稿、还原系统代理并确认子进程退出；控制密钥使用私有临时文件交接，不进入命令行。

## Android

- Go 库使用 `with_gvisor cmfa`；进程初始化时注册一次 `DefaultSocketHook`，VPN 接管时调用 `VpnService.protect(fd)`，失败则终止该次拨号。DNS 服务器集合变化时更新上游系统解析器。
- `RuntimeControlService` 与 VPN 同进程，只接受同 UID 私有 IPC；新 Activity 重新附着获得新会话凭据，旧会话无权修改或关闭。自动恢复和分应用刷新不能请求授权。
- `EngineBinding` 绑定最多等待 8 秒；启动/重载限 12 秒，停止/网络通知限 2 秒。超时丢弃迟到结果；JNI 卡死时 `:engine` 看门狗结束自身进程。
- VPN 进程保留 `Builder.establish()` 的原始描述符并将副本交给引擎。引擎退出后按 0.8、1.6、3.2 秒重试，状态写回计划；连续运行 60 秒后清空重试次数，次数耗尽后暂停自动恢复。手动开启创建新计划。
- `VpnService.Builder` 固定 IPv4 `198.18.0.1/30`、DNS `198.18.0.2`；顶层 `ipv6: true` 时配置 IPv6 `fdfe:dcba:9876::1/126`、`::/0` 路由与 `fdfe:dcba:9876::2` 解析器，否则不配置 IPv6。修改 `resolveUid`、`resolvePackage` 等 JNI 回调时同步检查 R8 保留规则。
- 配置切换由服务调用 `NativeCore.reload`，不改变原始描述符和控制端点；VPN 策略变化或顶层 `ipv6` 变化导致接口增删 IPv6 时重建隧道并启动内核，失败时恢复原 VPN 和配置，恢复失败才回退本地内核。
- 前台通知在每次 `startForegroundService(ACTION_VPN_ON)` 后调用 `startForeground`，启动失败必须 `stopSelf` 清除超时；网速来自回环 `/traffic` 流。

## Web

`clashx-web` 只提供编译时嵌入的 Flutter 文件，只嵌入干净构建产物，不放置密钥、配置或调试日志。外部登录密钥与内核密钥分离；登录链接换取有效期 30 天的 HttpOnly Cookie。

内网直连按请求协议和 `Host` 核对来源；HTTPS 页面通过 `GET /api/cx/profiles` 的 `X-ClashX-Origin` 登记来源，Cookie 写入请求和 WebSocket 握手必须携带匹配的 `Origin`。反向代理须保留来源头与 Cookie、支持 WebSocket 升级且不记录含查询参数的访问日志。

服务拒绝控制台调用 `/api/restart`、`/api/upgrade`、`/api/cx/shutdown` 与 `/api/configs/geo`。Web 点击当前配置前调用 `POST /api/cx/profiles/diff` 比较目标 profile 与 `liveYAML`，一致时直接 no-op；真正提交仍在 revision 锁内二次校验。

订阅拉取由后端 `POST /api/cx/subscription` 完成，限制 HTTP(S)、5 次重定向、4 MB 和 30 秒超时；拨号前解析并固定公网 IP，拒绝回环、私网、链路本地、共享地址及文档保留网段，禁用环境代理。`/api/cx/profiles` 只向已认证管理员提供配置库且禁止缓存。
