# 架构与源码导航

[文档首页](../README.md) · [构建与测试](build.md) · [平台注意事项](platforms.md)

> 本文描述当前代码。后续设计及尚未迁移的部分见 [0.x 目标架构](target-architecture.md)。

Clash-X 用 Flutter 展示和操作配置；本 fork 的 Go host 接入 [concord](https://github.com/concord-net/concord)（Rust，固定 7305c41）替代上游 Mihomo，差异见 [upstream-divergence.md](../upstream-divergence.md)。下文 Mihomo 字样指上游设计。桌面应用拥有一个子进程，Android 的 VPN 服务拥有隧道和独立转发进程，Web 浏览器则连接已经运行的共享服务。这三个所有权边界决定了谁可以启动、重载和停止内核。

## 谁可以决定当前状态

| 用户关心的问题 | 决定依据 | 失去证据时的处理 |
| --- | --- | --- |
| 下次启动用什么 | 本地配置库的已提交选择和启动偏好，Android 自动恢复还要看原生计划，Web 由服务端保存 | 配置库无法读取时阻止启动与写入。禁止用空库替代 |
| 现在走哪个模式、端口和 TUN | 本地会话核验的监听器及运行快照，Web 采用与目录版本相符的快照 | 旧响应不能跨越一次变更或换代。观察结果不回写模式和 TUN 偏好 |
| 系统是否被接管 | 桌面由系统代理写入和读回结果、TUN 状态分别确认。Android 以 VPN 服务状态为准 | 进程就绪不代表接管成功。还原失败时保留备份和清理入口，VPN 失联时显示待确认 |
| 切换失败后该运行哪一版 | 执行回执、发布后的文件内容和已确认的旧版本 | 仅在确认磁盘仍为旧版时补偿。无法判断磁盘版本时停止自动重启，手动重新加载后再决定 |
| 控制窗口关闭后谁还在运行 | 桌面进程由本机应用管理，Android 服务和 Web 服务各有独立生命周期 | Activity 或浏览器断开仅释放客户端连接。桌面完整退出需先解除接管 |

`RuntimeRouting` 只包含模式和 TUN 开关。预览、配置切换和补偿共用这个输入，应用设置只在没有运行快照时为生成器提供初值。Android 重新附着时，在接受首个写入前核对原生服务返回的端口和引擎快照。Web 后台轮询、恢复前台、命令确认和手动刷新全部经过 [WebRuntime](../../lib/state/features/web_runtime.dart)。

## 改动应该放在哪里？

| 想改的内容 | 入口和职责 |
| --- | --- |
| 窗口、初始化、快捷键 | [`lib/main.dart`](../../lib/main.dart)、[`lib/app.dart`](../../lib/app.dart) 负责启动和应用外层。[`ui/shells`](../../lib/ui/shells/) 组织平台布局和命令面板，手机和宽屏通过 [ShellPage](../../lib/ui/shells/shell_page.dart) 选择页面。 |
| 页面和样式 | [`ui/views`](../../lib/ui/views/) 下的 `control/`、`proxies/`、`profiles/`、`connections/`、`logs/`、`tools/` 各自放页面与专用组件。[`ui/widgets`](../../lib/ui/widgets/) 放跨页控件，[`theme`](../../lib/theme/) 放颜色、字体和主题。 |
| 操作和状态 | [`AppScope`](../../lib/ui/app_scope.dart) 提供 [`AppController`](../../lib/state/app_controller.dart)。控制器装配各功能并协调会话。首页、命令面板和实际执行入口共用 [ControlActions](../../lib/state/features/control_actions.dart) 的可用性判断。 |
| 配置、节点、连接、日志、速度、出口 | [`state/features`](../../lib/state/features/) 按功能管理快照、更新、失效和通知。配置草稿由 `ProfileEditor` 管理。节点搜索、排序、测速进度、连接与日志筛选、流量和分应用勾选由对应组件单独监听。 |
| 平台会话 | [`state/core`](../../lib/state/core/) 的 `CoreLauncher` 创建会话，`CoreOperationQueue` 串行执行命令并在提交停止时撤销旧的重试。`CoreLifecycle` 持有会话，`CoreSupervisor` 只报告健康状态，`RecoveryPolicy` 决定重试、等前台或等用户处理。 |
| 网络变化与刷新 | 平台适配器只上报“网络发生变化”；Go 的 `cxcore`/`netrefresh` 负责合并事件、刷新 Mihomo 缓存与 DNS，再通过 `/cx/network` WebSocket 推送；Flutter 只同步界面状态。 |
| 数据与转换 | [`models`](../../lib/models/) 定义数据结构；[`domain`](../../lib/domain/) 生成运行时 YAML、解析节点和连接、计算重启退避。这里不访问 Flutter 或平台插件。 |
| 控制协议 | [`lib/client`](../../lib/client/) 校验运行快照，核对桌面写入结果。Dio 收发由 [`MihomoApi`](../../lib/services/mihomo_api.dart) 实现。 |
| 运行事务 | [`application`](../../core/internal/application/) 负责命令排序检查、应用、核验、发布和恢复。[`cxcore`](../../core/internal/cxcore/) 持有 Mihomo 运行对象和锁，实现具体操作。 |
| 配置规则 | [`profiles`](../../core/internal/profiles/) 计算 Web 配置库的下一版本，[`policy`](../../core/internal/policy/) 校验订阅和提供者。文件访问、实际下载和引擎解析留在宿主。 |
| 文件与遥测 | [`storage`](../../core/internal/storage/) 提供受限读取、同目录暂存、替换和写入者锁。[`telemetry`](../../core/internal/telemetry/) 负责 WebSocket 推送、控制帧和写入超时。 |
| 外部接口 | [`services`](../../lib/services/) 封装 REST、WebSocket、订阅、持久化、文件选择、托盘及平台适配。Windows 的原生进程和系统代理代码在 `services/windows/`。 |

[`architecture_layers_test.dart`](../../test/architecture_layers_test.dart) 和 [`layers_test.go`](../../core/internal/architecture/layers_test.go) 检查依赖方向。公共控件不依赖功能页面，两者都不依赖平台布局。界面不直接调用服务，服务不反向依赖页面或业务状态。跨层变化用构造函数参数、操作方法或监听器传递。

## 窗口与导航

[AdaptiveShell](../../lib/ui/shells/adaptive_shell.dart) 根据运行平台选择窗口和快捷键。[ShellPage](../../lib/ui/shells/shell_page.dart) 统一定义页面、图标和导航名称，侧栏、顶部栏和命令面板共用同一份页面列表。

| 运行环境 | 导航 | 平台职责 |
| --- | --- | --- |
| Windows、macOS、Linux | [WideShell](../../lib/ui/shells/wide_shell.dart) 左侧栏 | [DesktopShell](../../lib/ui/shells/desktop_shell.dart) 提供标题栏、拖动、窗口按钮和侧滑编辑器。系统代理和 TUN 由桌面端控制 |
| Android | 当前窗口短边达到 600 dp 时复用左侧栏，低于 600 dp 时显示底栏 | [MobileShell](../../lib/ui/shells/mobile_shell.dart) 处理系统返回、键盘、安全区域和全屏编辑器。两种布局都使用 Android VPN 和分应用代理 |
| Web / Docker | 单行顶部导航，桌面布局最小宽度为 1024 CSS 像素 | [WebShell](../../lib/ui/shells/web_shell.dart) 负责登录、重连提示和弹窗编辑器。浏览器预览其他布局时仍使用 Web 权限 |

Android 的[导航](../../lib/ui/widgets/navigation.dart)和[字号](../../lib/theme/cx_theme.dart)共用窗口短边 600 dp 这个分界。横屏手机仍用底栏，平板分屏可自动收窄。只有手机布局额外放大字号，系统字体缩放在两种布局下都生效。页面内部根据实际宽度决定卡片列数。

「活跃连接」和「内核日志」共用 [FeedLayout](../../lib/ui/widgets/feed_toolbar.dart)。Android 横屏手机在打开搜索时就使用单行工具栏。键盘弹出和收起时，搜索框、筛选项和导航保持原位，只有结果区根据键盘实际遮挡的高度调整。[日志列表](../../lib/ui/views/logs/logs_view.dart)从底部计算滚动距离，键盘高度变化时按可见高度差补偿，保持正在阅读的日志行位置。用户可以上滑查看最新一条。[键盘回归测试](../../test/mobile_layout_test.dart)覆盖手机横竖屏和平板。

平板沿用桌面端的字号、侧栏按钮和配置卡片。配置预览、编辑和分应用代理共用 [SecondaryPageHeader](../../lib/ui/widgets/navigation.dart)。宽屏上的「返回」按钮显示左箭头和文字，高 32 dp。平板通过上下各 8 dp 的透明留白将点击区域扩至 48 dp。

[分应用代理](../../lib/ui/views/tools/per_app_view.dart)是 Android 二级页面。[平板桌面布局](../../lib/ui/views/tools/per_app_desktop.dart)从控制页进入，在标题下方左侧切换模式，白名单和黑名单的搜索框位于右侧，应用列表按可用宽度分列。[手机布局](../../lib/ui/views/tools/per_app_mobile.dart)从工具页进入，保留单列列表。

两种布局共用 [PerAppProxy](../../lib/state/features/per_app_proxy.dart) 的草稿。切换模式和勾选应用只改草稿，调整窗口保留草稿，离开页面放弃未保存的修改。点右上角「保存」后，[SettingsStore](../../lib/state/features/settings_store.dart) 一次写入模式和两份独立名单。控制页、工具页及启动 VPN 时只读取已保存的设置。内核队列核对正在运行的 VPN，仅当生效的模式或应用集合有变化时刷新。Android 只接收当前模式的名单，「全部应用」传空集合。若 VPN 仍在使用旧规则，用户可以再次点「保存」重试。

Web 的[外层页面](../../web/index.html)让浏览器负责缩放。[同源内页](../../web/console.html)保持独立的 Flutter 画布，避免双指缩放改变绘制和点击坐标。[手势设置](../../web/viewport.js)在整页宽度可见时把纵向滑动留给 Flutter 列表，放大后允许浏览器平移。

窗口变化不调用 `setTab`，也不重建 `AppController` 或触发内核命令。搜索词保存在各功能状态中。Android 编辑器位于两种导航布局之外，调整窗口时保留草稿、选区和放弃修改确认框。回归测试覆盖[窗口变化](../../test/adaptive_shell_test.dart)、[搜索](../../test/adaptive_search_test.dart)和[平板首页](../../test/tablet_control_test.dart)。

## 操作顺序与等待时间

每个客户端共用一条 [CoreOperationQueue](../../lib/state/core/operation_queue.dart) 异步队列。启动、停止、接管开关、模式、配置提交和选节点按提交顺序执行。停止请求一提交就作废之前排队的启动和配置修改。已经开始的配置发布要先确认结果。配置库持有队列时直接调用同一次操作的内核变更，避免排队等待自己。

正在运行的会话提交配置、切换模式、更新 Web 运行设置或切换 Android VPN 时，[CoreLifecycle](../../lib/state/core/core_lifecycle.dart) 会暂停健康检查，让旧探测结果失效。应用或回滚完成后，会话仍可用才恢复监控。若已断开或正在退出，后续状态由重连或退出流程决定。

流量转发由内核执行。界面请求快照、下载订阅、测速和接收日志都不占用写入队列。下载结束后，配置库重新核对会话、地址和原文，再提交变更。界面切到后台时停止轮询，保留已发出的节点切换，避免回到前台时把较早读到的结果当成最终选择。

[MihomoApi](../../lib/services/mihomo_api.dart) 为每次控制请求设置总时限。分段返回数据不会延长这个时限。一次操作可能包含多次请求。

| 请求 | 单次最长等待 |
| --- | --- |
| 版本检查 | 3 秒 |
| 选节点 | 5 秒 |
| 运行快照、Web 配置库读取、节点和提供者列表 | 12 秒 |
| 桌面运行命令 | 20 秒 |
| Web 模式或 TUN 变更 | 30 秒 |
| Web 配置提交 | 45 秒 |

取消 HTTP 请求后，服务端可能已经写入。选节点时，界面清掉剩余的切换请求，保留上次确认的结果并重新查询，核对失败时列表保持只读。桌面命令核对回执，Web 核对配置库版本与运行快照。核对需要安装新目录时，先让当前写操作结束再等待安装。

普通偏好保存最多等待 5 秒，底层仍依次写入，避免迟到的旧设置覆盖较新的值。配置文件发布无法安全地强制取消，磁盘无响应时后续写入会等待。Android 的 VPN 授权对话框等待用户决定，原生服务调用另有时限。

## 同一个内核，三种入口

- **桌面**：[`clashx-core`](../../core/cmd/clashx-core/) 与应用一起分发。客户端通过随机回环地址和独立密钥访问 REST、流量和日志。关闭流量接管不等于关闭进程。
- **Android**：[`MainActivity`](../../android/app/src/main/kotlin/com/clashx/app/MainActivity.kt) 只发命令和征求授权。`:vpn` 中的 `ClashXVpnService` 持有 VPN 原始描述符、前台通知和恢复策略；`:engine` 中的 `EngineService` 接收描述符副本并通过 JNI 运行 Go。`RuntimeClient` 通过私有绑定服务访问当前会话，大配置走管道而不是内联 Binder 数据。三个进程可分别退出，不能把 UI 重建当作隧道重建。
- **Web**：[`clashx-web`](../../core/cmd/clashx-web/) 内嵌 Flutter 构建目录。[`webhost`](../../core/internal/webhost/) 提供静态资源、登录和同源 `/api/` 反向代理。浏览器断开不会停止服务，也不能调用 `/api/cx/shutdown`。

三个入口共享 [`cxcore`](../../core/internal/cxcore/) 的监听器、地理数据和扩展路由。`/cx/info` 返回版本和端口，`/cx/exit-ip` 执行出口探测，`/cx/mode` 处理嵌入模式切换，`/cx/shutdown` 用于受控退出。

首页按实际接管状态选择出口检测路径。桌面以系统代理或 TUN 为准，Android 以 VPN 为准，Web 以服务端确认的 TUN 状态为准。未接管时发送 `direct=1`，检测请求绕过 Mihomo 监听端口。接管时请求经过 Mihomo，最终出口由模式和规则决定。Docker 中显示的是容器发起请求的出口。Web 在运行状态尚未同步或同步失败时暂停检测，恢复后重新确认出口。

内核启动和网络变化会触发检测。开关操作按实际接管状态的变化触发检测，切换节点、模式或生效配置只在已接管时重测。手动检测会取消排队中的自动检测。切换节点时，旧请求的结果会被丢弃，连续切换只补测最后确认的线路。Web 应用配置后，出口检测只等待运行状态确认，节点列表独立加载。

界面订阅 `/cx/network`、`/cx/traffic` 和 `/cx/logs`，共用 WebSocket 控制帧处理。即使没有新日志，也要响应关闭帧并及时取消订阅。

## 控制协议与故障恢复

Flutter 和内核随同一构建分发。三个平台通过已认证的 `GET /cx/v1/snapshot` 读取运行快照，Web 在路径前加 `/api`。快照仅包含协议版本、宿主、引擎会话、版本信息、最近命令结果、模式、端口、TUN、统一延迟、LAN 地址及恢复标志。完整配置和认证信息不进快照。旧版内核缺少此接口，更新时需同时更换客户端与内核。

| 作用范围 | 版本和写入者 | 发生冲突或失联时 |
| --- | --- | --- |
| 桌面运行配置与模式 | [`ControlClient`](../../lib/client/control_client.dart) 通过 `PUT /cx/v1/runtime` 提交一份 YAML 或一种模式，携带会话 ID、预期序号和随机操作 ID。Go 在写锁内校验版本，已受理的命令即使被拒绝也消耗一个序号 | 响应丢失后只读一次快照。会话、下一序号和操作 ID 都匹配才采信结果。无法确认或本地补偿失败时，作废同一代排队写入，退出旧会话，按原策略从已保存的配置恢复。停止优先于重试 |
| Web 共享配置 | 配置库版本同时覆盖模式和 TUN。[`WebRuntime`](../../lib/state/features/web_runtime.dart) 检查快照与配置库版本一致后才更新页面 | 版本不一致时重新同步。读取失败时只读显示，后续轮询即使收到配置库的 204 也会补读快照。引擎恢复失败时需重启服务 |
| Android 原生会话 | VPN 工作线程持有租约和操作代次。[`RuntimeTransaction`](../../android/app/src/main/kotlin/com/clashx/app/RuntimeTransaction.kt) 处理引擎结果和配置发布 | JNI 重载仅以空引用表示成功，`rejected` 表示旧配置仍有效。无法确认时撤下就绪标记，活动 VPN 在保留原始描述符的情况下有限次重建引擎。撤权或停止使旧重试失效 |

桌面命令结果仅保留在当前进程内，后续受理的命令会覆盖前一次结果。旧接口的写入只有在生效或无法确认回滚时才会作废上次回执。启动文件和配置库仍由本机宿主负责。Web 服务在读取配置之前取得数据目录写入锁，一直持有到内核关闭。[`controller_policy.go`](../../core/internal/webhost/controller_policy.go) 限制控制台允许代理的方法和路径。桌面写入接口不能从 Web 或 Android 调用。

测试入口包括 [Go 事务故障注入](../../core/internal/application/runtime_test.go)、[客户端回复丢失测试](../../test/control_client_test.dart)、[真实 SOCKS 连接测试](../../test/core_continuity_test.dart)、[Android 事务测试](../../android/test/RuntimeTransactionTest.kt) 和 [Web 独立包测试](../../scripts/verify_web.py)。

### 桌面提交与故障隔离

```mermaid
sequenceDiagram
    participant L as 配置库
    participant S as 本机存储
    participant C as 桌面会话
    participant E as Go 内核
    L->>S: 取得写入权，核对旧内容，写入并刷盘
    S->>C: 候选文件已就绪
    C->>E: 带会话、序号和操作 ID 切换
    E-->>C: 核验后的结果，丢失时读回一次
    C->>S: 确认应用后在同卷重命名
    alt 发布成功或读回完整新版本
        S-->>L: 更新内存选择
    else 确认仍是旧版本
        C->>E: 只对刚才确认的版本执行补偿
    else 读回失败或出现第三个版本
        C->>C: 作废旧命令，解除接管，等用户重新加载
    end
```

桌面单实例锁限制同一数据目录中的应用实例。写入期间另有 Dart 进程内互斥，不能阻止外部程序私自改写文件。热切换、重启、正常退出和异常隔离都要遵守同一条顺序。先还原系统代理，再主动关闭内核。无法还原时，如果会话状态也无法确定，则撤下 API、保留进程句柄并停止自动恢复。如果只是还原操作失败且旧内核仍可用，继续转发并显示“系统代理待还原”。下次启动在加载配置库前检查残留备份。

[生命周期测试](../../test/core_lifecycle_test.dart) 覆盖代理恢复失败、丢失回执、损坏的目录和重新附着。[文件事务测试](../../test/profile_transaction_test.dart) 使用临时目录验证发布与补偿。[系统代理测试](../../test/desktop_proxy_ownership_test.dart) 使用模拟系统后端。[Web 同步测试](../../test/web_runtime_test.dart) 覆盖冲突和迟到响应。[VPN 恢复测试](../../android/test/VpnRecoveryTest.kt) 约束原生服务的重试预算。

## 网络变化如何处理

- **平台监听**：桌面和 Web 复用 Mihomo 的 `sing-tun` 监听器，再经默认接口监控只保留实际出口网卡或地址变化；Android 在 `ClashXVpnService` 中用 `NetworkChangeMonitor` 监听底层网络，过滤自身 VPN 与启动回放后经 JNI 上报。
- **核心刷新**：[`internal/netrefresh`](../../core/internal/netrefresh/) 负责非阻塞触发、去抖和最大等待，合并平台事件突发；[`cxcore/network_refresh.go`](../../core/internal/cxcore/network_refresh.go) 清接口缓存、DNS 缓存和解析器连接，Android 仅在 DNS 服务器集合变化时发布新快照。切网刷新不重新加载配置或主动关闭代理连接，底层链路失效仍可能导致原连接中断。
- **界面同步**由 [`SessionTelemetry`](../../lib/state/features/session_telemetry.dart) 管理。它通过 [`MihomoStreamClient`](../../lib/services/mihomo_stream_client.dart) 订阅 `/cx/network`，忽略重复的修订号。界面隐藏时保留上次修订号，回到前台后能识别期间发生的切网。新会话重新建立基线。确认切网后，界面刷新 LAN IP、连接列表和出口 IP。

## 从配置到内核

手动选择通过 [`liveSelector`](../../core/internal/cxcore/selector.go) 适配 Mihomo 的 `ProxyGroup` 与 `SelectAble` 接口。控制器串行处理列表和选择。转发调用读取当前选择，切换节点时先让上游验证副本，再一次发布新选择。嵌套组共用原有的提供者、过滤和缓存。升级时核对上游 `Selector` 仍可按值复制，特别留意是否新增锁或可变引用。自动测速、故障转移按上游策略执行，界面和控制器只对手动组开放选节点。单节点测速独立限流。

[`ProfileLibrary`](../../lib/state/features/profile_library.dart) 管理原文、名称、订阅地址和当前选择。导入、编辑、更新走同一提交逻辑；提交前重新检查对应的原文和地址，避免异步下载覆盖后来的修改。新配置存储在列表头，展示时按添加顺序排列，不按更新时间重排。

[`buildRuntimeConfig`](../../lib/domain/runtime_config.dart) 根据原文、路由值和当前会话生成运行配置，移除冲突监听端口及内部控制信息。无配置时使用 `MATCH,DIRECT`。预览共用生成器，不保存或切换配置。生成过程保留原文。

| 设置 | 由谁决定 |
| --- | --- |
| 代理组和规则 | 沿用配置。Dart 和 Go 检查同一组是否重复声明了大小写不同的 `empty-fallback`，保留单个键的原有拼写和值。省略时由 Mihomo 使用 `COMPATIBLE`，空组可能直连，包括首次经该组下载节点列表的请求。 |
| 日志和延迟 | 配置未指定 `log-level`、`unified-delay` 时使用 Mihomo 默认值。升级内核时由 [Go 测试](../../core/internal/cxcore/runtime_safety_test.go) 检查这些默认值及相关 TUN、DNS 默认值。 |
| 模式、端口和 IPv6 | 模式来自 `RuntimeRouting`。桌面和 Android 启动时优先用配置端口，缺省用 `7890`，冲突时临时分配，热重载保留当前端口。Android 由引擎通过 IPC 返回实际端口。Web 端口以服务器为准。顶层 `ipv6` 缺省时，生成器沿用客户端的 `false`。 |
| TUN 和 DNS | 桌面开启 TUN 时保留显式 DNS 设置，若 `dns.enable: false` 则不补 DNS 字段。Android 本地模式和 VPN 共用运行配置，必须开启 DNS 并让 Fake-IP 地址段与 VpnService 匹配。两端只在缺少相应服务器列表时补入客户端默认值。 |

**发布边界**：应用失败不等于把新文件写了再改回旧文本。先校验候选配置，确认生效后才公开新选择。订阅还要求存在可识别的规则、节点、组或提供者；错误响应不会顶替有效配置。订阅原文保留，但不接受它指定的额外入站、LAN 绑定或系统接管设置。

- Go [`runtimeState`](../../core/internal/cxcore/runtime.go) 保存已确认的运行配置。重载前预检端口，应用后核对监听器与 TUN；检查或发布失败时恢复之前的配置，包括组、规则、绑定和最后生效的模式。回滚失败或事务内同步调用发生 panic 时，内核标记运行状态待恢复，拒绝后续配置和选节点操作。模式切换不重建提供者。
- 本机配置库 `profiles-v2.json` 单次替换原文和选择，损坏时停止写入。桌面 [`ProfileTransaction`](../../lib/state/core/profile_transaction.dart) 只在内核已接受而本机提交失败时，通过原会话补偿。Android 把暂存的配置库交给 [`ProfilePublication`](../../android/app/src/main/kotlin/com/clashx/app/ProfilePublication.kt)，由 VPN 工作线程发布；启动和读取前处理上次中断的提交。如果发布回执丢失，[本机存储](../../lib/services/native_profile_file_io.dart) 等待原生工作线程完成对账，仅在暂存文件已被消费且磁盘内容从旧值变为完整候选内容时确认提交。Android 私有运行快照必须带有 VPN 服务写入的来源标记；模式变更、回滚和无人值守恢复都以它为准，不从配置库或 YAML 推断权限。
- Web 使用单一服务器版本：[`WebRuntime`](../../lib/state/features/web_runtime.dart) 对配置库 PUT 携带 `revision`，模式与 TUN 的 PATCH 携带 `If-Match`，成功读取 `ETag`。`409` 重新读取，旧页面不发补偿写入。服务器通过 [`web_commit.go`](../../core/internal/cxcore/web_commit.go) 提交 `profiles.json`。模式与 TUN 的更改会保留 YAML 锚点的其他引用，并在保存前重新解析确认。临时 `--config` 会话中修改元数据时，磁盘默认配置与临时配置分别使用独立版本，普通重启后旧页面必须刷新。Unix 上替换成功后再同步父目录。目录同步失败会告警，文件已经发布，不能据此回滚引擎。

## 节点与实时数据

[`delay.go`](../../core/internal/cxcore/delay.go) 将单节点测速与长时间持锁的 HTTP 请求分开。查找和登记受读锁保护，每个控制器最多同时执行 12 个探测。请求断开、整份配置重载或宿主停止时取消探测。重载和停止最多等待 250 毫秒让旧探测退出。未结束的探测继续占用名额，重载保留旧配置并提示稍后重试。停止仍会关闭监听器，旧探测全部退出前禁止在原进程重启内核。控制器拒绝上游整组测速和整提供者健康检查，客户端按节点分批请求。单次 JSON 快照在序列化后、写网络响应前释放锁。提供者初始化仍由 Mihomo 同步完成，耗时可能影响重载。

`ProxyStore` 合并 `/proxies` 和 `/providers/proxies`，按配置中的组顺序展示，只有全局模式显示置顶的 `GLOBAL`。测速按节点返回结果；Provider 节点走对应的健康检查。同一节点出现在多组时共享本轮结果。切换成功后重新探测出口。配置切换时清空上个配置的分组和待发操作。同配置重连保留原列表供查看，新会话确认成员后才能选择。Web 的 `PUT /api/proxies/{group}` 需要携带当前配置库版本的 `If-Match`。内核在同一把读锁内检查版本并执行选择，缺少版本或版本过期返回 `409`，客户端同步后由用户重新选择。

连接根据实际出站及其 Provider 的类型归类，不能仅靠名称中包含某段文字判断。被拒绝的请求不作为活跃连接展示；内核规则和原始日志不因此改变。日志按内核等级筛选，最多保留 800 条。[`SessionTelemetry`](../../lib/state/features/session_telemetry.dart) 在隐藏时停止界面轮询和数据流，恢复时重新取快照；旧回调不可跨会话更新界面。桌面和 Android 的内核健康检查、原生网络监听与 VPN 通知不依赖页面可见性。Web 标签页隐藏时暂停健康检查和自动重试，恢复可见后立即检查。已登录的控制台在断线时只读展示最近一次同步的内容，不卸载当前页面；首次连接和登录失效才显示连接页。浏览器会话存储只记录当前页签，不保存配置或草稿。
