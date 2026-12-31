# 平台注意事项

[文档首页](../README.md) · [架构](architecture.md) · [构建与测试](build.md)

这里记录容易在重构或升级依赖时破坏的约束。遇到安装和联网问题请先看[用户排障指南](../guide/faq.md)。

## 共用控制器

Mihomo 的控制器入口异步启动，无法直接把绑定错误交还给调用方。[`controller.go`](../../core/internal/cxcore/controller.go) 同步绑定监听器，用 `go:linkname` 复用指定版本的认证路由。它依赖上游非公开签名。升级前核对 `hub/route/server.go` 的 `router`、认证和路由注册顺序，重跑 Go 竞态、Android 回调、桌面进程重启和 Web 登录测试。跨站请求校验依赖 Web 代理层，不依赖上游路由默认值。

仅关闭 HTTP Server 不会回收已升级的 WebSocket。重启前先取消旧会话的流，结束监听并等待端口释放。常见回归是第二次启动端口占用、旧连接仍推送数据，或旧请求覆盖了新会话。用临时数据目录和空闲端口测试，不要对正在使用的代理发关机请求。先认证、限长并读完请求体，再取生命周期锁。普通请求用读锁，配置写入与停止用写锁，旧控制器不能改写新实例。流式遥测不长期占锁。DNS 对外监听由宿主同步绑定并确认 TCP 和 UDP 均已启动；检查热重载、失败回滚及立即退出时能否正确释放端口。升级 Mihomo 时用 `bash scripts/build_core.sh test` 验证端口交接、并发握手与重载，另用 `test-race` 检查上游并发行为。提权辅助进程的日志、规则数据与缓存复制全部限制在 home 根目录内，不跟随指向外部的符号链接；混合端口预检同时覆盖 TCP/UDP，并沿用 `allow-lan` 与 `bind-address`。

## 持续运行验收

- **控制接口失联不等于转发停止**。在现有连接上传输数据，连续让 `/version` 失败，再恢复；检查同一连接仍可读写、PID 不变、系统代理未被重写。桌面三端执行 `test/core_continuity_test.dart`；还要拒绝端口冲突、模拟提交时磁盘写失败，核对旧模式、组和同一条连接。另测子进程真实退出后退避重启，手动停止必须取消重试。桌面内核 5 分钟内异常退出 3 次后暂停自动重启，手动启动重置计数。连续健康检查只重置退避时间。
- **Android**：启用 VPN 后划掉任务并重新进入、熄屏切换 Wi-Fi 和蜂窝网络，核对 `dumpsys connectivity` 中 VPN 的网络 ID 和 `logcat` 断连事件，不能只看首页开关。启用系统「始终开启 VPN」后重启隔离模拟器，解锁但不打开界面，确认服务恢复。分别验证撤权、用户关闭后不自动重连；注入进程退出只在独立测试设备上操作。
- **Web**：在节点、日志和配置编辑页面切到后台，确认不再探测 `/api/version`，切回时只启动一轮检查。模拟超时和临时 404，确认原页面、滚动位置、筛选和草稿仍在，断线时禁止提交，恢复后重新同步。401 必须清除敏感数据并停止重试。用第二个客户端确认服务端 PID 和转发未变。整页重载只恢复页签，不持久化草稿。

## Windows、macOS 与 Linux

- **进程与端口**：普通启动使用独立进程，`--parent-pid` 约束进程寿命。每次启动内核优先使用配置的有效 `mixed-port`，否则使用 `7890`；TCP 或 UDP 不可用则请求临时空闲端口。当前端口归运行会话所有，不写进用户设置。恢复窗口、重新连接 UI、热更新配置不重新选端口。验证时同时检查控制 API、混合监听端口和进程是否存活，不能把子进程创建成功等同于 TUN 可用。启动诊断在应用数据目录下的 `core/core.log`；Linux / macOS 提权目录为 `core-elevated`。
- **macOS**：提权启动通过 AppleScript 返回实际内核 PID，退出时通过本机控制器请求关闭，再确认该进程已退出。不要用能否重新绑定控制端口判断退出。构建时运行 `test/macos_core_process_test.dart`；管理员授权与真实 TUN 路由回收仍需在 Mac 上手动复测。
- **Windows**：提权通过 [`ShellExecuteExW`](../../lib/services/windows/core_process.dart)，路径和参数分开，保留进程句柄。不要通过 PowerShell 拼接参数列表，含空格、引号或结尾反斜线的路径会被错误拆分。自动测试使用不提权的同一原生路径，实际 UAC 确认、取消和 TUN 路由需要在专用测试桌面另验。
- **系统代理**：写入前在应用目录保存接管记录。Windows 使用 WinINet 连接选项和当前用户 DPAPI；macOS 通过 SystemConfiguration 按服务 ID 对应；GNOME 保存手动端点、认证开关与原模式。只还原仍归本应用控制的值，不覆盖后来的外部修改。`desktop_proxy_ownership_test.dart` 用假后端验证部分失败、并发、重启和重试，不能代替真机授权验收。
- **托盘**：Windows 和 Linux 的关闭按钮、系统关闭请求，以及 macOS 的红色关闭按钮只隐藏窗口；无法确认托盘可用就最小化。验证重复关闭、托盘恢复和第二次启动唤回时，窗口可达、内核 PID 不变、已有转发继续。macOS 还要验证 Dock 唤回和 ⌘Q。
- **退出**：用托盘菜单或命令面板里的「退出 Clash-X」。退出时先确认没有未保存或正在保存的草稿，先还原系统代理，再确认子进程退出。清理失败保留句柄供重试，禁止自动启动第二个内核。控制密钥用私有临时文件交接，不进命令行；`core.log` 最多 4 MiB。
- **TUN 地址与 IPv6**：TUN 接口地址统一固定，运行配置中的 `dns.fake-ip-range` 规整为 `198.18.0.1/16`，对应 TUN IPv4 `198.18.0.1/30`；顶层 `ipv6: true` 时固定 `fdfe:dcba:9876::1/126`，`ipv6: false` 时不分配。`dns.ipv6` 由配置独立控制、不做强制覆盖；Mihomo 实际 DNS IPv6 解析需要顶层 `ipv6: true` 且 `dns.ipv6: true`，它只影响 AAAA 解析，不决定 TUN 是否有 IPv6。Mihomo 原生要求宿主机存在全局 IPv6 地址才启用 TUN IPv6，因此只有链路本地 `fe80::` 的 NAS/Windows 即使 `ipv6: true` 也不会分配 TUN IPv6。
- **平台差异**：Linux 系统代理使用 GNOME `gsettings`，提权依赖 `pkexec` 和可用的授权代理。WSLg 出现渲染问题时可单次使用 `LIBGL_ALWAYS_SOFTWARE=1 flutter run -d linux` 判断是否和 GPU 路径有关。macOS 包含主程序和子进程，两个 Mach-O 都要验证架构，最后再签整个 `.app`。

桌面主实例取得单实例锁后，先检查上次接管备份，再读偏好和配置库。测试时分别破坏临时配置库、拒绝还原权限、只修改 PAC 或自动检测，同时保留当前本地端口。应用应保留外部改动和无法安全释放的备份，提示“系统代理待还原”。用户把系统代理切离受管端口后再重试。对于仍存活的进程，在确认系统代理已还原前不能主动关闭监听器。此机制无法消除整个应用被强制结束到下一次启动之间的断网窗口。

## Android

- **编译**：Go 库使用 `with_gvisor cmfa`。缺少 `cmfa` 时可能走读取受保护的 `/data/system/packages.xml` 的路径。与 CMFA 一样，在进程初始化时注册一次 `DefaultSocketHook`。VPN 接管时调用 `VpnService.protect(fd)`，失败则终止该次拨号。本地模式直接放行。原版内核在回调已注册的情况下会跳过指定出站网卡、路由标记和出站 TCP Fast Open。DNS 服务器集合变化时才更新上游系统解析器，锁只覆盖桥接层的写入，无法同步上游内部的读取。
- **服务所有权**：`RuntimeControlService` 与 VPN 同进程，只接受同 UID 的私有 IPC。新 Activity 重新附着取得新会话凭据；旧会话无权修改或关闭。用户关闭、系统撤权立即使旧操作版本失效，自动恢复和分应用刷新不能请求授权。恢复只读最后成功提交的策略及其私有 YAML，不能用 Flutter 开关推断 VPN 已开启。
- [`EngineBinding`](../../android/app/src/main/kotlin/com/clashx/app/EngineBinding.kt) 等待绑定最多 8 秒。启动和重载各限 12 秒，停止和网络通知各限 2 秒，VPN 进程额外留出 500 毫秒接收回复。每次调用各有时限，一次切换可能包含多次调用。超时后丢弃迟到结果，旧命令在引擎取得执行权时必须仍在有效期内。若 JNI 卡死，独立的 `:engine` 看门狗会结束自己的进程。若停机时测速仍未退出，引擎也会退出以释放原生状态。VPN 进程继续负责原始描述符及有上限的恢复。设备测试应分别检查引擎无响应时关闭 VPN、系统撤权、重载超时及旧回复迟到。
- **隧道描述符和自动恢复**由 VPN 进程管理。它保留 `Builder.establish()` 的原始 `ParcelFileDescriptor`，通过 AIDL 把副本交给引擎进程。只有副本通过 `detachFd()` 交给 JNI。引擎退出后，VPN 工作线程保留隧道，依次等待 0.8、1.6、3.2 秒后重试。每次调度前将开机计数和已用次数写回最后成功提交的计划。恢复过程中 VPN 进程也退出时，系统或界面再次拉起 VPN 会占用下一次机会。同一引擎连续运行满 60 秒后清空重试次数。次数用尽后释放资源，并记录本次开机内暂停自动恢复。手动开启成功会创建新计划，重启设备后可按已有授权恢复。无法读取开机计数时，暂停后须手动开启。写入恢复记录失败时会暂停重试，此时仅当前进程能保证暂停。旧 TCP 连接随引擎退出而中断。VPN 进程自身退出后依赖 Android 调度，可能产生新的网络 ID。`START_STICKY` 无法保证持续在线，强行停止不属于恢复场景。
- **路由和解析**：`VpnService.Builder` 固定使用 IPv4 `198.18.0.1/30`、DNS `198.18.0.2`；运行配置中的 `dns.fake-ip-range` 和 `tun.inet6-address` 不可修改接口地址。顶层 `ipv6: true` 时额外配置固定 IPv6 `fdfe:dcba:9876::1/126`、`::/0` 路由和 `fdfe:dcba:9876::2` 解析器；`ipv6: false` 时不配置 IPv6，按 Android [`allowFamily`](https://developer.android.com/reference/android/net/VpnService.Builder#allowFamily(int)) 的约定受管应用的 IPv6 由系统阻断。`dns.ipv6` 由配置独立控制、不做强制覆盖；实际 DNS IPv6 解析需顶层 `ipv6: true` 且 `dns.ipv6: true`。Android 10 及以上的 [`setMetered(false)`](https://developer.android.com/reference/android/net/VpnService.Builder#setMetered(boolean)) 让 VPN 继承底层网络的计费属性。本地模式提前准备 DNS，原生层在 VPN 启动时接入描述符。`protect` 避免出站回环，`systemDns` 不应返回当前 VPN 的 DNS。修改 `resolveUid`、`resolvePackage` 等 JNI 回调时同步检查 R8 保留规则。查询连接 UID 需要 Android 10+。
- **热重载**：嵌入模式切换出站使用 `POST /cx/mode`。配置切换由服务调用 `NativeCore.reload`，原始描述符和控制端点都不变。VPN 策略变化，或运行配置的顶层 `ipv6` 变化导致接口需要增删 IPv6 时，服务重新建立隧道并启动内核；新配置失败或被拒绝时恢复原 VPN 和配置，恢复也失败才回退本地内核。不要用上次保存的偏好伪造连接成功。
- **前台通知**：同一 VPN 会话固定通知 ID 和 `when`，只在速率文本改变时更新。每次 `startForegroundService(ACTION_VPN_ON)` 都必须调用 `startForeground`，并在原生命令完成后重新确认前台状态；启动失败必须 `stopSelf` 清除超时。`setShowWhen(false)` 只隐藏时钟，`setOnlyAlertOnce(true)` 只控制提醒，均不能锁定系统排序。网速来自回环 `/traffic` 流，不需要为通知每秒读取全部连接；关闭监控时主动断开阻塞连接。Android 14 的 `specialUse` 子类型使用 `<property>` 声明。复测时同时运行另一个低重要性下载通知，检查实际速率变化、排序时间、首次允许通知、关闭 VPN 和系统撤销授权后的行为。不同系统的通知分区由系统控制。

## Web

`clashx-web` 只提供编译时嵌入的 Flutter 文件，工作目录和数据目录不是静态资源目录。只嵌入干净的构建产物，不要在其中放置 `.env`、密钥、用户配置或调试日志。

外部登录密钥与内核密钥分离。登录链接换取有效期 30 天的 HttpOnly Cookie，服务清除查询参数后重定向。`CLASHX_PUBLIC_URL` 仅用于生成启动日志中的登录链接。

内网直连按请求协议和 `Host` 核对来源。HTTPS 页面在打开 WebSocket 前读取 `GET /api/cx/profiles`，通过 `X-ClashX-Origin` 传入页面来源。此接口不允许跨域预检。服务在已登录的会话中签入该来源，设置 `Secure`，保持原到期时间。后续 Cookie 写入请求和 WebSocket 握手必须携带与会话来源相符的 `Origin`。同一实例的不同域名各自保存会话，网关改写 `Host` 时也无需登记域名。反向代理须保留浏览器来源头和 Cookie，支持 WebSocket 升级，并避免记录含查询参数的访问日志。

服务拒绝通过控制台调用 `/api/restart`、`/api/upgrade`、`/api/cx/shutdown` 与 `/api/configs/geo`。Bearer 或 token 客户端可以不发送浏览器 Origin。

Web 点击当前配置前会调用只读比较接口 `POST /api/cx/profiles/diff`，提交目标 profile ID 和客户端生成的最终 runtime YAML，由服务端与当前 `liveYAML` 比较；一致时直接 no-op，不显示 loading、不重载内核。真正提交仍由 `profiles.Change` 在 revision 锁内二检目标 ID、runtime 和内核状态。runtime 比较按 YAML 语义而非纯文本，避免 mode/TUN 实时 patch 重排格式导致误判。

Web 的订阅拉取由后端 `POST /api/cx/subscription` 完成，沿用同样认证与同源校验，只接受 HTTP(S)，最多跟随 5 次重定向、读取 4 MB、30 秒超时；拨号前解析并固定公网 IP，拒绝回环、私网、链路本地（含云元数据）、共享地址和文档等保留网段，并禁用环境代理以免绕过目标校验。仅在系统结果全为 `198.18.0.0/15` 伪地址且不是本地名称时尝试公网 DoH。`/api/cx/profiles` 只向已认证的管理者提供配置库，禁止缓存。共享配置可能包含凭据，请保护好服务端数据目录。详见 [Web 部署](../guide/web.md)。
