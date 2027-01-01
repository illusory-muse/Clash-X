# 上游差异清单（concord 换核）

基底：myflv/Clash-X `main` fbfa591（v0.8.16）。姿态：follow upstream
closely，仅把内核 Go Mihomo 换成 concord Rust（固定 7372071，
v0.1.1+3 之后的主线，无新 release）。上游 UI/布局/行为/版本号
原样；不带旧 fork 的 sanitizer/覆写/内存卡等增量。唯一用户批准
的增量是 Android 快捷设置磁贴（见下）。

## 架构：最小 host/shim 层

Dart 与 Kotlin 契约不变（`/cx/v1` snapshot/runtime 事务协议、Web
登录、exit-ip、streams、Android `NativeCore` JNI 签名）。上游 Go
host 保留协议层（`application`/`profiles`/`policy`/`storage`/
`telemetry`/`netrefresh`/`webhost` 原样），`cxcore` 的引擎层由
内嵌 Mihomo 改为驱动 concord：

| 平台 | concord 形态 | host 驱动方式 |
|---|---|---|
| Linux/macOS/Windows | `concord` 子进程（随包，EasyTier 内置） | 写 runtime YAML（注入内部 controller/secret）启动；换配置走 concord REST `PUT /configs` payload，模式/TUN/端口走 `PATCH /configs`；标准 REST/WS 由 host 反代 concord 内部 controller |
| Web/Docker | 同上，`concord` 与 `clashx-web` 同目录 | 同上；Docker 基底改 Debian bookworm-slim（glibc concord 在 Alpine 跑不了） |
| Android | `libconcord.so`（jniLibs，EasyTier 内置） | Go host 仍是 `libclashx_core.so`，cgo 调 concord C ABI + JSON-RPC（config.apply/engine/tun/network.update）；protect/resolveUid/resolvePackage/systemDns 回调经既有 JNI helpers；标准 REST/WS 反代 concord externalController |

`/cx/*` 等价实现都在 host：`/cx/v1/snapshot`、`/cx/v1/runtime`
（事务：apply→verify 监听→失败回滚旧配置→回滚失败标记
recoveryRequired）、`/cx/profiles`（Web，`webhost`+`profiles`
原样）、`/cx/exit-ip`（经 mixed 端口探测，原样移植）、
`/cx/network`（host 网络变化事件）、`/cx/traffic`、`/cx/logs`
（反代 concord `/traffic`、`/logs?level=info`，帧形状一致）、
`/cx/mode`、`/cx/shutdown`（仅桌面）、`/cx/info`、Web
`/api/cx/subscription`（原样）。

concord 以 host home 下的 `.cx-concord/` 为自己的 home（它会把含内部 secret 的已应用配置持久化为 `<home>/config.yaml`，不能与 host 的用户初始配置同目录）；相对 provider 路径由 host 改写为绝对路径。

换核必需的 host 翻译只有一处：`dns.append-system` concord 不再
读，host 在下发 YAML 时翻译为 `dns.nameserver` 末尾追加
`system://` 并删键（与旧 concord 分支客户端翻译一致）。

Android 注册 VpnService 回调（protect 等）前必须先
`concord_start`：`concord_set_platform_host` 在 core 未运行时丢弃
host 并返回 -1，冷启动自动恢复 VPN 时注册发生在引擎启动之前，
曾导致出站 socket 全部未 protect、全节点超时（手动重启才恢复）。
`registerPlatformHost` 保证顺序并检查返回值，有回归测试。

## 必需差异（逐条）

1. **内核与打包**：每端多带 `concord` 二进制（EasyTier 自
   concord 7305c41 起内置于核心，无插件、无 protoc，见
   `scripts/build_concord.sh`）；Android 多带 `libconcord.so`，
   `NativeCore.kt` 先加载 `concord` 再加载 `clashx_core`。
   Tailscale 自 concord 7372071 起为 Rust 节点内置于核心
   （`mesh.tailscale`，默认关闭，需 profile 里 enable+auth-key
   或 mesh.login；fork 无登录 UI），不再需要 Go 1.27.3。
   代价是体积：arm64 `libconcord.so` 涨过 46MB（上游预算
   提到 55MB），桌面二进制同理。
2. **Go 依赖**：`core/go.mod` 删除 Mihomo 及其全部传递依赖；
   host 只剩 ws/yaml/logrus/x-net/x-sys。`go_notices.py` 与
   race 报告检查随 Mihomo 删除。
3. **Android 签名**：上游 CI 出未签名 APK、本地签名发布；本 fork
   沿用旧分支固定签名，CI 在 Secrets 存在时直接签名（打印证书指纹），
   保证覆盖安装。publish.yml 的本地签名流程与此不兼容，未适配
   （发布走 CI artifact 时需另行处理）。
4. **构建矩阵**：上游 v0.8.16 起 scope 输入默认 `non-macos`
   （可选 `macos`）。本 fork 的矩阵（`scripts/release.py`）：
   Linux amd64/arm64 与上游一致；Web 拆成 web-amd64/web-arm64
   两个原生 runner job（concord 不交叉编译，上游单 job 双
   归档）；macOS 两 job 在 scope=macos 时才出，push concord
   只编 non-macos（CI 容量，用户决定），代码已适配 concord。
5. **桌面网络事件**：上游用 sing-tun 路由监听；host 改为轮询
   接口地址变化发 `/cx/network` 事件，concord 子进程自理网络
   变化。Android 仍由 ConnectivityManager 经 JNI 通知，
   host 转 `network.update`（含 systemDns）。
6. **引擎行为差异**（concord 本身，非 host）：跑不了的节点留
   在组里标 `unavailable` 并给原因（流量进去直接失败，不再
   悄悄走 DIRECT）；mihomo 加载期拒绝的 node/listener/tun 值
   （未知 `tun.stack` 等）整份 profile 拒绝，host 错误上浮；
   reload 改 listener 设置会切断旧连接；`tun.stack` 等接受但
   无效果；external-controller-tls/unix/pipe、
   external-doh-server 不打开；GEOIP 只读 mmdb。详见 concord
   `docs/compatibility.md`。
7. **CI 触发**：push `concord` 分支自动构建 prerelease 候选
   （上游仅手动 dispatch，且 dispatch 要求 workflow 在默认分支，
   本 fork 默认分支保持上游 main）。
8. **版本字符串**：`/version` 与 `/cx/info` 返回 concord 版本
   （`v0.1.1+7372071`）；应用版本为上游 0.8.16。
9. **Android 快捷设置磁贴**（用户批准的 fork 增量，2026-12-25
   加回）：`ClashXTileService` 在 `:vpn` 进程读 `CoreRuntime`
   快照，副标题已连接/未连接；点按关闭走与 UI 开关相同的
   durable disable + 本地回退（disable 保留 last plan 字段、
   仅 enabled=false，自动恢复仍不触发）；点按开启在已授权且
   有已保存 plan 时直接启动内核/VPN，不打开 app，仅未授权或
   无已保存 plan/配置时才拉起 app；长按进 app。图标为当前
   logo（`assets/icon/clash-x-logo.svg` 双斜杠+圆点）的单色
   矢量 `ic_stat_clashx`，系统按磁贴状态染色。

## 未验证（交付时同步报告）

真机 TUN/VPN 流量、Android 磁贴添加/点按与状态同步、:vpn
进程被杀恢复、Windows TUN 提权、macOS 打包与 CI、Docker
双架构镜像与 TUN 真流量、Web 前端浏览器实机、真实订阅
连通性。

10. **上游 v0.8.2–v0.8.16 新功能的 concord 等价实现**（host 层，
    响应形状与上游一致）：组测速 `/cx/v1/probes`（计划来自
    concord `GET /proxies`，叶子走 `GET /proxies/{name}/delay`）；
    provider 刷新 `/cx/v1/providers/refresh`（只刷 HTTP provider，
    走 concord `PUT /providers/proxies|rules/{name}`）；切换
    配置/模式/组选择后关旧连接（concord `DELETE /connections`
    与按 chains 过滤逐个关）。上游 Mihomo provider cache
    migration 不带（concord 自理缓存）。
11. **订阅特权字段**：Dart/Web 客户端已按上游 sanitize 剥离
    （allow-lan 强制 false、mixed-port 由 Clash-X 接管、
    fake-ip-range/TUN 地址固定）；host 对订阅 runtime 保留
    拒绝校验（geox-url、额外入站、provider 私网 URL 等），
    Web commit 对 controller/UI/secret 等 host 字段按上游
    语义忽略而非拒绝，mixed-port/TUN enable/allow-lan 保留
    live 值。用户不可见差异。
12. **ipv6 边界**：profile 缺 `ipv6` 时 host 下发注入
    `ipv6: false`（Dart 本已显式写）；concord 默认 IPv6 开，
    与上游 Mihomo 原生语义（v0.8.11 撤包装后）对齐靠客户端
    显式字段。
13. **concord 子进程随 host 死亡**（Linux `Pdeathsig`）：内嵌
    内核随 host 进程消失，子进程 concord 若不绑定，host 被杀
    后孤儿会占住 mixed 端口，supervisor 重启落到别的端口。
    Windows/macOS 无等价机制，靠 host 正常停止路径杀子进程。
14. **外部评审修复批（2027-01-01）**：桌面换配置走
    `PUT /configs?force=true`（不带 force 时 concord 保留旧
    profile 的 listener 设置，mixed-port 变更会被 verify
    回滚）；concord 子进程有 watcher，非预期退出时 host 随之
    关闭走 supervisor 重启（Web 宿主以非零码退出供容器重启），
    启动子进程的 goroutine 锁定 OS 线程保 `Pdeathsig` 语义；
    Android `tun.start` 按 runtime `ipv6` 带 v6 地址/DNS 对，
    启动后立即发初始 `network.update`（system DNS +
    defaultInterface/gateway），platform host 注册失败改为
    启动失败；磁贴无服务时同步尝试 FGS 启动，被 Android
    14/15 后台限制拒绝则经透明 `TileStartActivity` 中转
    （可见 Activity 豁免），仍不打开 app UI；Web 订阅 TUN
    键放宽到常见 Mihomo 集合（stack system/mtu/strict-route
    等，file-descriptor 仍拒）。本地 profile 不做 host
    sanitize 是信任边界取舍：本地配置是用户自己的，订阅
    （不可信）才做 host 拒绝校验，Dart 对两者都已 sanitize，
    enginePayload 对所有 profile 覆写 controller/secret 并
    剥离 external-controller-tls/unix/pipe。CI source job
    新增 Android cgo/JNI 编译门禁（`test-android-cgo`）。
15. **第二轮评审修复（2027-01-01）**：磁贴 launch ticket 改按
    id 索引的 map（单槽时两个重叠 begin 会互相顶掉、await
    超时 8s）；桌面 Patch 把变更同步进 lastCfg payload 并
    落盘（自愈重启/进程重启不再跑 patch 前的
    mode/tun/mixed-port）；`host_smoke.py` 新增 mixed-port
    切换与 kill concord 子进程后 host 退出两项回归断言；
    `networkInfo()` 优先系统默认网络、VPN 期间优先已验证
    的底层网络。controller 不设 `ReadTimeout` 与上游一致
    （上游 controller 只有 `ReadHeaderTimeout`；请求体在
    拿锁前以 `MaxBytesReader` 限长，全请求读期限会切断
    大 runtime PUT 的慢上传，websocket 流 hijack 后本不
    受其约束）。
