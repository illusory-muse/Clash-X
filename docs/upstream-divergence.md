# 上游差异清单（concord 换核）

基底：myflv/Clash-X `main` 7cb25cb（v0.8.1）。姿态：follow upstream
closely，仅把内核 Go Mihomo 换成 concord Rust（固定 7305c41，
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
   Tailscale Go 库：concord 构建要求 Go 1.27.3，上游 CI 的
   Go 1.26.x 不满足，当前各端均警告跳过（tailscale 节点会被
   concord 搁置+warning）；升 CI Go 版本可带上，未做以免偏离
   上游工具链。
2. **Go 依赖**：`core/go.mod` 删除 Mihomo 及其全部传递依赖；
   host 只剩 ws/yaml/logrus/x-net/x-sys。`go_notices.py` 与
   race 报告检查随 Mihomo 删除。
3. **Android 签名**：上游 CI 出未签名 APK、本地签名发布；本 fork
   沿用旧分支固定签名，CI 在 Secrets 存在时直接签名（打印证书指纹），
   保证覆盖安装。publish.yml 的本地签名流程与此不兼容，未适配
   （发布走 CI artifact 时需另行处理）。
4. **构建矩阵**：上游 v0.8 起两渠道都打全平台（Linux/Web
   双架构、macOS 双架构、Android 仅 arm64）。本 fork 的矩阵
   （`scripts/release.py`）：Linux amd64/arm64 与上游一致；
   Web 拆成 web-amd64/web-arm64 两个原生 runner job（concord
   不交叉编译，上游单 job 双归档）；macOS 两 job 暂缓不跑
   （CI 容量，用户决定），代码已适配 concord。
5. **桌面网络事件**：上游用 sing-tun 路由监听；host 改为轮询
   接口地址变化发 `/cx/network` 事件，concord 子进程自理网络
   变化。Android 仍由 ConnectivityManager 经 JNI 通知，
   host 转 `network.update`（含 systemDns）。
6. **引擎行为差异**（concord 本身，非 host）：不支持的节点搁置
   + warning 而非整份失败；`tun.stack` 等接受但无效果；
   external-controller-tls/unix/pipe、external-doh-server 不打开；
   GEOIP 只读 mmdb。详见 concord `docs/compatibility.md`。
7. **CI 触发**：push `concord` 分支自动构建 prerelease 候选
   （上游仅手动 dispatch，且 dispatch 要求 workflow 在默认分支，
   本 fork 默认分支保持上游 main）。
8. **版本字符串**：`/version` 与 `/cx/info` 返回 concord 版本
   （`v0.1.1+7305c41`）；应用版本为上游 0.8.1。
9. **Android 快捷设置磁贴**（用户批准的 fork 增量，2026-12-25
   加回）：`ClashXTileService` 在 `:vpn` 进程读 `CoreRuntime`
   快照，副标题已连接/未连接；点按关闭走与 UI 开关相同的
   durable disable + 本地回退，点按开启拉起 app（VPN 授权与
   已保存 plan 自动恢复都在 UI 路径）；长按进 app。图标为当前
   logo（`assets/icon/clash-x-logo.svg` 双斜杠+圆点）的单色
   矢量 `ic_stat_clashx`，系统按磁贴状态染色。

## 未验证（交付时同步报告）

真机 TUN/VPN 流量、Android 磁贴添加/点按与状态同步、:vpn
进程被杀恢复、Windows TUN 提权、macOS 打包与 CI、Docker
双架构镜像与 TUN 真流量、Web 前端浏览器实机、真实订阅
连通性。
