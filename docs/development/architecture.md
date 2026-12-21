# 架构与源码导航

[文档首页](../README.md) · [构建与测试](build.md) · [平台注意事项](platforms.md)

Clash-X 用 Flutter 展示和操作配置，用 Go 封装 [Mihomo v1.19.35](https://github.com/MetaCubeX/mihomo/tree/v1.19.35)。桌面应用拥有一个子进程，Android 服务拥有一个原生实例，Web 浏览器则连接已经运行的共享服务。这三个所有权边界决定了谁可以启动、重载和停止内核。

## 改动应该放在哪里？

| 想改的内容 | 入口和职责 |
| --- | --- |
| 窗口、初始化、快捷键 | [`lib/main.dart`](../../lib/main.dart)、[`lib/app.dart`](../../lib/app.dart) 负责启动和应用外层；[`ui/shells`](../../lib/ui/shells/) 组织桌面、移动和 Web 导航。 |
| 页面和样式 | [`ui/views`](../../lib/ui/views/) 组合业务页面，`control/` 和 `profiles/` 按功能拆分；[`ui/widgets`](../../lib/ui/widgets/) 放跨页控件，[`theme`](../../lib/theme/) 放颜色、字体和主题。 |
| 操作和状态 | [`AppScope`](../../lib/ui/app_scope.dart) 提供 [`AppController`](../../lib/state/app_controller.dart)。控制器协调功能，不直接实现文件、网络、插件或进程操作。 |
| 配置、节点、连接、日志、速度、出口 | [`state/features`](../../lib/state/features/) 按功能管理快照、更新、失效和通知。日志有独立的批量刷新和筛选通知，不靠整页重新渲染追踪每条消息。 |
| 平台会话 | [`state/core`](../../lib/state/core/) 的 `CoreLauncher` 创建会话，`CoreLifecycle` 串行调度启动、重配置与停止，`CoreSupervisor` 检查当前会话是否健康。 |
| 网络变化与刷新 | 平台适配器只上报“网络发生变化”；Go 的 `cxcore`/`netrefresh` 负责合并事件、刷新 Mihomo 缓存与 DNS，再通过 `/cx/network` WebSocket 推送；Flutter 只同步界面状态。 |
| 数据与转换 | [`models`](../../lib/models/) 定义数据结构；[`domain`](../../lib/domain/) 生成运行时 YAML、解析节点和连接、计算重启退避。这里不访问 Flutter 或平台插件。 |
| 外部接口 | [`services`](../../lib/services/) 封装 REST、WebSocket、订阅、持久化、文件选择、托盘及平台适配。Windows 的原生进程和系统代理代码在 `services/windows/`。 |

[`architecture_layers_test.dart`](../../test/architecture_layers_test.dart) 检查依赖方向。界面不直接调用服务，服务不反向依赖页面或业务状态。跨层变化用构造函数参数、操作方法或监听器传递。

## 同一个内核，三种入口

- **桌面**：[`clashx-core`](../../core/cmd/clashx-core/) 与应用一起分发。客户端通过随机回环地址和独立密钥访问 REST、流量和日志。关闭流量接管不等于关闭进程。
- **Android**：[`MainActivity` 和 `ClashXVpnService`](../../android/app/src/main/kotlin/com/clashx/app/) 通过 MethodChannel 接收命令，服务经 [`NativeCore`](../../android/app/src/main/kotlin/com/clashx/core/NativeCore.kt) 调用 [`clashx-mobile`](../../core/cmd/clashx-mobile/) 生成的动态库。只有服务能建立或撤销系统 VPN。界面用实际返回的服务状态，而不是开关偏好判断是否接管。
- **Web**：[`clashx-web`](../../core/cmd/clashx-web/) 内嵌 Flutter 构建目录。[`webhost`](../../core/internal/webhost/) 提供静态资源、登录和同源 `/api/` 反向代理。浏览器断开不会停止服务，也不能调用 `/api/cx/shutdown`。

三个入口共享 [`cxcore`](../../core/internal/cxcore/) 的监听器、地理数据和扩展路由。`/cx/info` 返回版本和端口，`/cx/exit-ip` 执行出口探测，`/cx/mode` 处理嵌入模式切换，`/cx/shutdown` 用于受控退出。
`/cx/network` 是核心事件流，不承担配置写入。

## 网络变化如何处理

- **平台监听**：桌面和 Web 复用 Mihomo 的 `sing-tun` 监听器，再经默认接口监控只保留实际出口网卡或地址变化；Android 在 `ClashXVpnService` 中用 `NetworkChangeMonitor` 监听底层网络，过滤自身 VPN 与启动回放后经 JNI 上报。
- **核心刷新**：[`internal/netrefresh`](../../core/internal/netrefresh/) 负责非阻塞触发、去抖和最大等待，合并平台事件突发；[`cxcore/network_refresh.go`](../../core/internal/cxcore/network_refresh.go) 清接口缓存、DNS 缓存和解析器连接，Android 额外更新系统 DNS 快照。刷新只由当前运行的核心会话拥有，不关闭现有代理连接。
- **界面同步**：[`MihomoStreamClient`](../../lib/services/mihomo_stream_client.dart) 订阅 `/cx/network`；Flutter 收到新修订号后重新读取 LAN IP、刷新连接列表并重测出口 IP。界面没有额外的网络状态轮询，核心重启后由新的初始快照重新建立基线。

## 从配置到内核

[`ProfileLibrary`](../../lib/state/features/profile_library.dart) 管理原文、名称、订阅地址和当前选择。导入、编辑、更新走同一提交逻辑；提交前重新检查对应的原文和地址，避免异步下载覆盖后来的修改。新配置存储在列表头，展示时按添加顺序排列，不按更新时间重排。

[`buildRuntimeConfig`](../../lib/domain/runtime_config.dart) 只使用原文和客户端设置。无配置时使用 `MATCH,DIRECT`。它管理模式、混合端口、日志等级与平台必要的 TUN/DNS 设置，移除冲突监听端口及内部控制信息，不改写原文。只读预览使用同一生成器，不经过提交、保存或切换流程。没有额外的覆写层。

桌面和 Android 将配置保存在本机。Web 启动和重连时从 `/api/cx/profiles` 读取服务器配置库，更新时只提交一项更改、当前选择和所依据的版本。需要应用时，同一次请求携带运行时 YAML；只改名称和地址不重载内核。过期写入会被拒绝，浏览器不能用旧副本回滚共享服务。具体行为见[配置与更新](../guide/profiles.md)。

## 节点与实时数据

`ProxyStore` 合并 `/proxies` 和 `/providers/proxies`，按配置中的组顺序展示，只有全局模式显示置顶的 `GLOBAL`。测速按节点返回结果；Provider 节点走对应的健康检查。同一节点出现在多组时共享本轮结果。切换成功后重新探测出口。

连接根据实际出站及其 Provider 的类型归类，不能仅靠名称中包含某段文字判断。被拒绝的请求不作为活跃连接展示；内核规则和原始日志不因此改变。日志按内核等级筛选，最多保留 800 条。离开会话时取消轮询、关掉旧数据流，丢弃过期请求的返回值。
