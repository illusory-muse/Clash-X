# 架构与源码导航

[文档首页](../README.md) · [构建与测试](build.md) · [平台注意事项](platforms.md)

Clash-X 用 Flutter 展示和操作配置，本 fork 的 Go host 接入 [concord](https://github.com/concord-net/concord)（Rust）替代上游 Mihomo，差异见 [upstream-divergence.md](../upstream-divergence.md)；下文 Mihomo 字样指上游设计。桌面应用拥有独立子进程，Android VPN 服务拥有隧道和独立转发进程，Web 浏览器连接共享服务。

## 状态归属

- 下次启动使用的配置与偏好保存在本地配置库；Android 自动恢复还依据原生计划，Web 由服务端保存。配置库无法读取时阻止启动与写入，禁止用空库替代。
- 当前模式、端口和 TUN 以会话核验的运行快照为准；旧响应不能跨越一次变更或换代，观察结果不回写偏好。
- 系统接管以系统代理写入/读回结果、TUN 状态或 Android VPN 服务状态为准；进程就绪不代表接管成功。
- 切换失败后仅在确认磁盘仍为旧版本时补偿；无法确认时停止自动重启，等待手动重新加载。
- 桌面关闭窗口只隐藏到托盘；Android 服务与 Web 服务的生命周期独立于页面或浏览器连接。

`RuntimeRouting` 只含模式和 TUN 开关，预览、切换和补偿共用同一输入。Web 轮询、恢复前台、命令确认和刷新统一经过 [WebRuntime](../../lib/state/features/web_runtime.dart)。

## 源码导航

| 内容 | 入口与职责 |
| --- | --- |
| 启动与布局 | [`lib/main.dart`](../../lib/main.dart)、[`lib/app.dart`](../../lib/app.dart)、[`ui/shells`](../../lib/ui/shells/)、[`ui/views`](../../lib/ui/views/)、[`ui/widgets`](../../lib/ui/widgets/)、[`theme`](../../lib/theme/) |
| 状态与操作 | [`AppController`](../../lib/state/app_controller.dart) 装配功能；[`ControlActions`](../../lib/state/features/control_actions.dart) 提供共用可用性判断；[`state/features`](../../lib/state/features/) 管理草稿、快照、更新与筛选 |
| 平台会话 | [`state/core`](../../lib/state/core/)：`CoreLauncher` 创建会话，`CoreOperationQueue` 串行执行写入，`CoreLifecycle` 管理生命周期，`RecoveryPolicy` 决定恢复策略 |
| 数据与协议 | [`models`](../../lib/models/)、[`domain`](../../lib/domain/)、[`client`](../../lib/client/)、[`MihomoApi`](../../lib/services/mihomo_api.dart)；`domain` 不访问 Flutter 或平台插件 |
| Go 核心 | [`application`](../../core/internal/application/) 负责事务编排；[`cxcore`](../../core/internal/cxcore/) 持有 Mihomo 运行时与锁；[`profiles`](../../core/internal/profiles/) 与 [`policy`](../../core/internal/policy/) 负责配置规则 |
| 存储与遥测 | [`storage`](../../core/internal/storage/) 提供受限读取、原子替换和写入锁；[`telemetry`](../../core/internal/telemetry/) 负责 WebSocket 推送；[`services`](../../lib/services/) 封装平台适配 |

[`architecture_layers_test.dart`](../../test/architecture_layers_test.dart) 与 [`layers_test.go`](../../core/internal/architecture/layers_test.go) 检查依赖方向：公共控件不依赖功能页面，界面不直接调用服务。

## 操作顺序与超时

所有客户端共用一条 [CoreOperationQueue](../../lib/state/core/operation_queue.dart)。启动、停止、接管、模式、配置提交和选节点按提交顺序执行；停止请求立即作废此前排队的启动与修改。运行中的会话提交配置、切换模式或切换 VPN 时暂停健康检查并作废旧探测结果。

流量转发由内核执行；快照、订阅下载、测速和日志不占写入队列。`MihomoApi` 为每次请求设置总时限：

| 请求 | 最长等待 |
| --- | --- |
| 版本检查 | 3 秒 |
| 选节点 | 5 秒 |
| 运行快照、配置库、节点和提供者列表 | 12 秒 |
| 桌面运行命令 | 20 秒 |
| Web 模式/TUN 变更 | 30 秒 |
| Web 配置提交 | 45 秒 |

取消 HTTP 不代表服务端未写入：桌面命令核对回执，Web 核对配置库版本与运行快照，Android 使用 VPN 工作线程的操作代次。偏向保存最多等待 5 秒，底层依次写入。

## 三种入口

- **桌面**：[`clashx-core`](../../core/cmd/clashx-core/) 随应用分发，经随机回环地址和独立密钥访问 REST、流量和日志。
- **Android**：[`MainActivity`](../../android/app/src/main/kotlin/com/clashx/app/MainActivity.kt) 只发命令和征求授权；`:vpn` 中的 `ClashXVpnService` 持有 VPN 描述符、前台通知和恢复策略；`:engine` 中的 `EngineService` 经 JNI 运行 Go。大配置走管道。
- **Web**：[`clashx-web`](../../core/cmd/clashx-web/) 内嵌 Flutter 构建目录；[`webhost`](../../core/internal/webhost/) 提供静态资源、登录与同源 `/api/` 代理。浏览器断开不会停止服务。

三个入口共享 [`cxcore`](../../core/internal/cxcore/) 的监听器、地理数据和扩展路由：`/cx/info`、`/cx/exit-ip`、`/cx/mode`、`/cx/shutdown`。首页按实际接管状态选择出口检测路径。

Flutter 通过已认证的 `GET /cx/v1/snapshot` 读取运行快照（Web 前缀 `/api`），其中只含协议版本、会话、版本、最近命令结果、模式、端口、TUN、统一延迟、LAN 地址及恢复标志，不含完整配置与凭据。桌面命令经 `PUT /cx/v1/runtime` 提交并携带会话、序号与操作 ID；Web 使用配置库 revision 和 `If-Match`；Android 由 VPN 工作线程持有租约。

## 配置发布与恢复

- **校验与发布**：先校验候选，确认内核接受后才公开新选择；订阅还要求存在可识别的规则、节点、组或提供者。失败时恢复之前的配置、组、规则、绑定和模式；回滚失败时标记待恢复并拒绝后续写入。
- **桌面**：[`ProfileTransaction`](../../lib/state/core/profile_transaction.dart) 在配置库提交失败时仅对刚确认的版本补偿；[`native_profile_file_io.dart`](../../lib/services/native_profile_file_io.dart) 通过同卷原子替换发布文件。
- **Android**：`ProfilePublication` 由 VPN 工作线程发布配置库，启动前处理上次中断的提交；私有运行快照必须带 VPN 服务写入的来源标记。
- **Web**：[`web_commit.go`](../../core/internal/cxcore/web_commit.go) 提交 `profiles.json`；模式/TUN 的实时修改保留 YAML 锚点并在保存前重新解析确认。

## 网络、配置与实时数据

平台适配器只上报网络变化；Go 的 `netrefresh` 合并事件、刷新 Mihomo 缓存与 DNS 并通过 `/cx/network` 推送，Flutter 同步界面状态。配置到内核由 [`buildRuntimeConfig`](../../lib/domain/runtime_config.dart) 生成，预览共用生成器；端口、TUN、DNS 和 IPv6 的规则见[平台注意事项](platforms.md)。

测速与长请求分开；单节点测速独立限流，重载和停止最多等待 250ms 让旧探测退出。`ProxyStore` 合并 `/proxies` 与 `/providers/proxies`，节点测速按轮次共享，切换成功后重测出口。连接按实际出站类型归类，日志最多保留 800 条。Web 隐藏时暂停健康检查和自动重试，恢复可见后立即重新检查。

关键测试：Go 事务 [`runtime_test.go`](../../core/internal/application/runtime_test.go)、桌面生命周期 [`core_lifecycle_test.dart`](../../test/core_lifecycle_test.dart)、Web 同步 [`web_runtime_test.dart`](../../test/web_runtime_test.dart)、Android 事务 [`RuntimeTransactionTest.kt`](../../android/test/RuntimeTransactionTest.kt)、Web 独立包 [`verify_web.py`](../../scripts/verify_web.py)。
