# 平台注意事项

[文档首页](../README.md) · [架构](architecture.md) · [构建与测试](build.md)

这里记录容易在重构或升级依赖时破坏的约束。遇到安装和联网问题请先看[用户排障指南](../guide/faq.md)。

## 共用控制器

Mihomo 的控制器入口异步启动，无法直接把绑定错误交还给调用方。[`controller.go`](../../core/internal/cxcore/controller.go) 同步绑定监听器，用 `go:linkname` 复用指定版本的认证路由。它依赖上游非公开签名。升级前核对 `hub/route/server.go` 的 `router`、认证和路由注册顺序，重跑 Go 竞态、移动补丁、桌面进程重启和 Web 登录测试。跨站请求校验依赖 Web 代理层，不依赖上游路由默认值。

仅关闭 HTTP Server 不会回收已升级的 WebSocket。重启前先取消旧会话的流，结束监听并等待端口释放。常见回归是第二次启动端口占用、旧连接仍推送数据，或旧请求覆盖了新会话。用临时数据目录和空闲端口测试，不要对正在使用的代理发关机请求。普通控制器请求与配置热重载在核心生命周期读锁内执行，停止使用写锁；WebSocket 遥测只读、不占锁。Mihomo v1.19.35 的 `dns.ReCreateServer` 管理全局指针缺少同步，因此 DNS 清理的功能测试放在非 `-race` 套件；升级 Mihomo 时优先检查该项。提权辅助进程的日志、规则数据与缓存复制全部限制在 home 根目录内，不跟随指向外部的符号链接；混合端口预检同时覆盖 TCP/UDP，并沿用 `allow-lan` 与 `bind-address`。

## 持续运行验收

- **控制接口失联不等于转发停止**。在现有连接上传输数据，连续让 `/version` 失败，再恢复；检查同一连接仍可读写、PID 不变、系统代理未被重写。桌面三端执行 `test/core_continuity_test.dart`。另测子进程真实退出后退避重启，手动停止必须取消重试。
- **Android**：启用 VPN 后划掉任务并重新进入、熄屏切换 Wi-Fi 和蜂窝网络，核对 `dumpsys connectivity` 中 VPN 的网络 ID 和 `logcat` 断连事件，不能只看首页开关。启用系统「始终开启 VPN」后重启隔离模拟器，解锁但不打开界面，确认服务恢复。分别验证撤权、用户关闭后不自动重连；注入进程退出只在独立测试设备上操作。
- **Web**：断开浏览器和流量订阅后用第二个客户端核对内核 PID；后端暂时不可达时保留编辑草稿并自动重连，登录失效则停止重试。不要用客户端的断线作为重启服务的依据。

## Windows、macOS 与 Linux

- **进程与端口**：普通启动使用独立进程，`--parent-pid` 约束进程寿命。桌面默认混合端口被占用时可改用空闲端口。验证时同时检查控制 API、混合监听端口和进程是否存活，不能把子进程创建成功等同于 TUN 可用。启动诊断在应用数据目录下的 `core/core.log`；Linux / macOS 提权目录为 `core-elevated`。
- **macOS**：提权启动通过 AppleScript 返回实际内核 PID，退出时通过本机控制器请求关闭，再确认该进程已退出。不要用能否重新绑定控制端口判断退出。构建时运行 `test/macos_core_process_test.dart`；管理员授权与真实 TUN 路由回收仍需在 Mac 上手动复测。
- **Windows**：提权通过 [`ShellExecuteExW`](../../lib/services/windows/core_process.dart)，路径和参数分开，保留进程句柄。不要通过 PowerShell 拼接参数列表，含空格、引号或结尾反斜线的路径会被错误拆分。自动测试使用不提权的同一原生路径，实际 UAC 确认、取消和 TUN 路由需要在专用测试桌面另验。
- **退出**：窗口隐藏和退出是两条路径。退出先在核心仍可连接时还原系统代理，再停止子进程；还原失败时保留核心与窗口供重试，不能强制退出留下指向死端口的代理。Windows 写注册表后同步通知 WinINet，消除后台 isolate 在强制退出时被截断的风险；不要阻塞等待单实例文件锁。macOS 的 `networksetup` 在任一网络服务失败时停止并回滚；取消授权或超时后应确认系统代理已清理。停止或退出失败时不要把未完成的系统代理状态只记在内存里。
- **平台差异**：Linux 系统代理使用 GNOME `gsettings`，提权依赖 `pkexec` 和可用的授权代理。WSLg 出现渲染问题时可单次使用 `LIBGL_ALWAYS_SOFTWARE=1 flutter run -d linux` 判断是否和 GPU 路径有关。macOS 包含主程序和子进程，两个 Mach-O 都要验证架构，最后再签整个 `.app`。

## Android

- **编译**：Go 库使用 `with_gvisor cmfa`。缺少 `cmfa` 时可能走读取受保护的 `/data/system/packages.xml` 的路径。补丁只在 VPN 接管时启用套接字保护，关闭接管后应保留原生绑定策略。更新 Mihomo 时检查补丁是否仍适用，不能忽略补丁失败。
- **服务所有权**：界面重建时通过与原生命令相同的队列读取运行中的控制端点，不重写运行文件或重建隧道。控制密钥只在内存中传递。VPN 成功建立后保存分应用策略和端口，系统重新拉起时读取应用私有的 `runtime.yaml` 并生成新的回环控制端点。未成功开启过 VPN、缺少配置或已撤权时不接管流量。
- **服务与文件描述符**：命令串行执行，`ResultReceiver` 返回实际结果。系统授权后，`detachFd()` 将描述符交给原生代码，仅本次启动有效。正常停止由 TUN 实现释放；失败时区分尚未移交和可能已被关闭的描述符，防止重复关闭复用的套接字。不要把 fd 写入 YAML。
- **路由和解析**：`VpnService.Builder` 使用 `198.18.0.1/30`，DNS 为 `198.18.0.2`，对应 `fake-ip-range: 198.18.0.1/16`。本地模式提前准备 DNS，原生层在 VPN 启动时接入描述符。`protect` 避免出站回环，`systemDns` 不应返回当前 VPN 的 DNS。修改 `resolveUid`、`resolvePackage` 等 JNI 回调时同步检查 R8 保留规则。查询连接 UID 需要 Android 10+。
- **热重载**：嵌入模式切换出站使用 `POST /cx/mode`。替换原文时通过服务重载，保留已有的 VPN 状态。若 VPN 初始化失败，回退到本地内核；不要用上次保存的偏好伪造连接成功。
- **前台通知**：同一 VPN 会话固定通知 ID 和 `when`，只在速率文本改变时更新。每次 `startForegroundService(ACTION_VPN_ON)` 都必须调用 `startForeground`，包括 VPN 已开启时的规则重载，并在原生命令完成后重新确认前台状态；启动失败必须 `stopSelf` 清除超时。`setShowWhen(false)` 只隐藏时钟，`setOnlyAlertOnce(true)` 只控制提醒，均不能锁定系统排序。网速来自回环 `/traffic` 流，不需要为通知每秒读取全部连接；关闭监控时主动断开阻塞连接。Android 14 的 `specialUse` 子类型使用 `<property>` 声明。复测时同时运行另一个低重要性下载通知，检查实际速率变化、排序时间、首次允许通知、关闭 VPN 和系统撤销授权后的行为。不同系统的通知分区由系统控制。

## Web

`clashx-web` 只提供编译时嵌入的 Flutter 文件，工作目录和数据目录不是静态资源目录。只嵌入干净的构建产物，不要在其中放置 `.env`、密钥、用户配置或调试日志。

外部登录密钥与内核密钥分离。登录链接交换 HttpOnly Cookie，服务清除查询参数后重定向。Cookie 会话的写请求与 WebSocket 升级校验 `Origin`（兼容反向代理的 `X-Forwarded-Host/Proto`），并拒绝 `/api/restart`、`/api/upgrade`、`/api/cx/shutdown` 与 `/api/configs/geo`；Bearer 或 token 客户端不依赖浏览器 Origin。Web 的订阅拉取由后端 `POST /api/cx/subscription` 完成，沿用同样认证与同源校验，只接受 HTTP(S)，最多跟随 5 次重定向、读取 4 MB、30 秒超时；拨号前解析并固定公网 IP，拒绝回环、私网、链路本地（含云元数据）、共享地址和文档等保留网段，并禁用环境代理以免绕过目标校验。反向代理需要支持 WebSocket 并正确标明 HTTPS；不要保留带查询参数的访问日志。`/api/cx/profiles` 只向已认证的管理者提供配置库，禁止缓存。共享配置可能包含凭据，请保护好服务端数据目录。详见 [Web 部署](../guide/web.md)。
