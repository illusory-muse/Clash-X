# 平台注意事项

[文档首页](../README.md) · [架构](architecture.md) · [构建与测试](build.md)

这里记录容易在重构或升级依赖时破坏的约束。遇到安装和联网问题请先看[用户排障指南](../guide/faq.md)。

## 共用控制器

Mihomo 的控制器入口异步启动，无法直接把绑定错误交还给调用方。[`controller.go`](../../core/internal/cxcore/controller.go) 同步绑定监听器，用 `go:linkname` 复用指定版本的认证路由。它依赖上游非公开签名。升级前核对 `hub/route/server.go` 的 `router`、认证和路由注册顺序，重跑 Go 竞态、移动补丁、桌面进程重启和 Web 登录测试。

仅关闭 HTTP Server 不会回收已升级的 WebSocket。重启前先取消旧会话的流，结束监听并等待端口释放。常见回归是第二次启动端口占用、旧连接仍推送数据，或旧请求覆盖了新会话。用临时数据目录和空闲端口测试，不要对正在使用的代理发关机请求。

## Windows、macOS 与 Linux

- **进程与端口**：普通启动使用独立进程，`--parent-pid` 约束进程寿命。桌面默认混合端口被占用时可改用空闲端口。验证时同时检查控制 API、混合监听端口和进程是否存活，不能把子进程创建成功等同于 TUN 可用。启动诊断在应用数据目录下的 `core/core.log`；Linux / macOS 提权目录为 `core-elevated`。
- **Windows**：提权通过 [`ShellExecuteExW`](../../lib/services/windows/core_process.dart)，路径和参数分开，保留进程句柄。不要通过 PowerShell 拼接参数列表，含空格、引号或结尾反斜线的路径会被错误拆分。自动测试使用不提权的同一原生路径，实际 UAC 确认、取消和 TUN 路由需要在专用测试桌面另验。
- **退出**：窗口隐藏和退出是两条路径。退出先处理系统代理，再停止子进程。Windows 写注册表后异步通知 WinINet，退出时不要阻塞等待单实例文件锁。macOS 的 `networksetup` 可能需要授权，取消授权或超时后应确认系统代理已清理。
- **平台差异**：Linux 系统代理使用 GNOME `gsettings`，提权依赖 `pkexec` 和可用的授权代理。WSLg 出现渲染问题时可单次使用 `LIBGL_ALWAYS_SOFTWARE=1 flutter run -d linux` 判断是否和 GPU 路径有关。macOS 包含主程序和子进程，两个 Mach-O 都要验证架构，最后再签整个 `.app`。

## Android

- **编译**：Go 库使用 `with_gvisor cmfa`。缺少 `cmfa` 时可能走读取受保护的 `/data/system/packages.xml` 的路径。补丁只在 VPN 接管时启用套接字保护，关闭接管后应保留原生绑定策略。更新 Mihomo 时检查补丁是否仍适用，不能忽略补丁失败。
- **服务与文件描述符**：命令串行执行，`ResultReceiver` 返回实际结果。系统授权后，`detachFd()` 将描述符交给原生代码，仅本次启动有效。正常停止由 TUN 实现释放；失败时区分尚未移交和可能已被关闭的描述符，防止重复关闭复用的套接字。不要把 fd 写入 YAML。
- **路由和解析**：`VpnService.Builder` 使用 `198.18.0.1/30`，DNS 为 `198.18.0.2`，对应 `fake-ip-range: 198.18.0.1/16`。本地模式提前准备 DNS，原生层在 VPN 启动时接入描述符。`protect` 避免出站回环，`systemDns` 不应返回当前 VPN 的 DNS。修改 `resolveUid`、`resolvePackage` 等 JNI 回调时同步检查 R8 保留规则。查询连接 UID 需要 Android 10+。
- **热重载**：嵌入模式切换出站使用 `POST /cx/mode`。替换原文时通过服务重载，保留已有的 VPN 状态。若 VPN 初始化失败，回退到本地内核；不要用上次保存的偏好伪造连接成功。
- **前台通知**：同一 VPN 会话固定通知 ID 和 `when`，只在速率文本改变时更新。`setShowWhen(false)` 只隐藏时钟，`setOnlyAlertOnce(true)` 只控制提醒，均不能锁定系统排序。网速来自回环 `/traffic` 流，不需要为通知每秒读取全部连接。复测时同时运行另一个低重要性下载通知，检查实际速率变化、排序时间、首次允许通知、关闭 VPN 和系统撤销授权后的行为。不同系统的通知分区由系统控制。

## Web

`clashx-web` 只提供编译时嵌入的 Flutter 文件，工作目录和数据目录不是静态资源目录。只嵌入干净的构建产物，不要在其中放置 `.env`、密钥、用户配置或调试日志。

外部登录密钥与内核密钥分离。登录链接交换 HttpOnly Cookie，服务清除查询参数后重定向。反向代理需要支持 WebSocket 并正确标明 HTTPS；不要保留带查询参数的访问日志。登录不是浏览器本地配置的加密机制。实际应用配置会影响所有访问同一服务的人，不能自动把过期的浏览器副本写回。详见 [Web 部署](../guide/web.md)。
