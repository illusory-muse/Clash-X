# Clash-X

Clash-X 是基于 Flutter 和 [Mihomo v1.19.35](https://github.com/MetaCubeX/mihomo/tree/v1.19.35) 的跨平台代理客户端。支持 Android、Windows、Linux 和 macOS（Intel / Apple Silicon），也可以在 Linux 服务器上启动自带 Web 控制台的内核。

**[下载 v0.1.0 预发布版](https://github.com/myflv/Clash-X/releases/tag/v0.1.0)** · [安装和更新说明](docs/releases/v0.1.0.md) · [GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)

Android 手机通常选择 `arm64-v8a`，Windows x64 解压后打开 `clashx.exe`，不要单独运行内核或移走 `data` 目录。客户端不提供订阅或节点，首次使用请导入自己的配置。

> 预发布版用于先行体验。Android 官方发布包使用独立的长期签名，无法覆盖早期使用调试签名的测试包。请先备份订阅地址、原始 YAML 和覆写内容；卸载会清除应用数据。

![控制台](docs/screenshots/control-light.jpg)

| 深色配置页 | YAML 编辑器 |
| --- | --- |
| ![配置页](docs/screenshots/profiles-dark.jpg) | ![编辑器](docs/screenshots/yaml-editor.jpg) |
| **连接** | **日志** |
| ![连接](docs/screenshots/connections.jpg) | ![日志](docs/screenshots/logs.jpg) |
| **添加订阅** | **命令面板** |
| ![添加订阅](docs/screenshots/add-profile.jpg) | ![命令面板](docs/screenshots/command-palette.jpg) |
| **Web 托管模式（无需配置后端）** | **未登录时的引导页** |
| ![Web 托管模式](docs/screenshots/web-hosted.jpg) | ![登录引导](docs/screenshots/web-login-gate.jpg) |
| **Android · 节点** | **Android · 编辑配置** |
| <img src="docs/screenshots/nodes-mobile-dark.png" alt="Android 节点列表" width="265"> | <img src="docs/screenshots/android-subscription-light.png" alt="Android 编辑配置" width="265"> |

## 功能

- **控制台**：实时上下行速度曲线、出口 IP 检测、TUN / 系统代理开关、出站模式（规则 / 全局 / 直连）、当前配置、本次流量、活跃连接数、内网 IP；右下角电源键是**代理总开关**（桌面端守护内核，Android 端切换 VPN）
- **节点**：按代理组分页、搜索、按延迟排序、手动切换节点、一键批量测速（结果逐个刷新）。桌面端和 Web 使用多列卡片，Android 采用独立的单列卡片；搜索框和分组栏固定，列表按需加载
- **配置**：订阅链接 / 本地 YAML 导入、在线更新（单个 / 全部）、切换生效配置、删除、**编辑原始配置** 与 **覆写配置（`rules+` 等，更新订阅自动保留）**、保存后校验并热重载
- **连接**：实时连接列表，全部 / 代理 / 直连过滤，按域名、进程、节点搜索，单条断开与一键清空
- **日志**：实时日志流，全部 / 分流 / 信息 / 警告过滤，暂停 / 继续、清空
- **Android 专属**：`VpnService` 真实 VPN 接管、分应用代理（全部 / 白名单 / 黑名单）、应用列表读取
- **桌面专属**：各系统独立窗口外观（macOS 红绿灯、Windows 11 标题按钮、Linux GNOME 圆形按钮）、系统代理设置（Windows 注册表 / macOS networksetup / Linux GNOME gsettings）、TUN 管理员提权
- **命令面板**：`Ctrl+K` / `⌘K` 快速切换 TUN、系统代理、模式、主题、页面与配置编辑
- **Web 控制台（托管模式）**：`clashx-core web` 把内核、Flutter Web 界面和反向代理打包在同一个服务里；启动日志直接输出带密钥的登录链接，浏览器点开即可登录（HttpOnly Cookie），界面里**不需要填写后端地址或密钥**；所有 `/api/*` REST 与 WebSocket 请求都由服务端同源反向代理到内部 Mihomo 控制器

## 架构

```
┌──────────────────────────── Flutter UI (lib/) ────────────────────────────┐
│  界面 / 状态管理 / 配置仓库 / Mihomo REST + WebSocket 客户端               │
└───────────────┬───────────────────────────────┬──────────────────────────┘
                │ 桌面：子进程 + HTTP/WS         │ Android：MethodChannel
                ▼                               ▼
┌─────────────────────────────┐   ┌────────────────────────────────────────┐
│ core/cmd/clashx-core        │   │ core/cmd/clashx-mobile (c-shared .so)  │
│ 引用 mihomo，启动内核与 API  │   │ 引用 mihomo，JNI 启动 TUN(fd) + protect │
└─────────────────────────────┘   └────────────────────────────────────────┘
                ▲
                │ Web：浏览器 → clashx-core web（同源 /api 反向代理 + Cookie 鉴权）
                │        └─ 内部 127.0.0.1:<随机端口> external-controller（随机密钥）
```

- `lib/`：Flutter 界面和业务逻辑；所有平台共用一份代码。
- `core/`：Go 模块，引用 `github.com/metacubex/mihomo`。
  - `core/cmd/clashx-core`：桌面端内核进程（Linux / Windows / macOS），通过 `cxcore` 注册 `/cx/info`、`/cx/exit-ip`、`/cx/shutdown` 和 `/cx/mode`。
  - `core/cmd/clashx-mobile`：Android 动态库 `libclashx_core.so`，通过 JNI 被 Kotlin 的 `VpnService` 调用，负责 `VpnService.protect(fd)` 防回环、TUN fd 注入。
  - `core/internal/cxcore`：桌面和移动端共享的扩展接口与停止/重启逻辑。
- `android/`：Kotlin `ClashXVpnService`、`NativeCore` JNI 声明与 `MainActivity` 通道。
- `scripts/build_core.sh`：一键编译各平台内核。
- `.github/workflows/`：构建各平台候选包；本地签名后由单独的发布任务校验并公开预发布版。

### 各平台运行方式

| 平台 | 内核形态 | 说明 |
| --- | --- | --- |
| Linux / Windows / macOS | 随应用分发的 `clashx-core` 子进程 | Flutter 通过 `127.0.0.1:<随机端口>` + 随机密钥连接它 |
| Android | `VpnService` 内嵌 `libclashx_core.so` | 打开 App 启动本地内核，无 VPN 也可查看节点和测速；启用 VPN 时才进入前台服务模式 |
| Web | `clashx-core web` 同源托管 | 服务端启动内核并打印登录链接；浏览器只访问本服务，`/api/*` 由服务端反向代理，无需配置后端地址 |

桌面和 Android 没有导入配置时使用 `MATCH,DIRECT` 空配置。**总开关控制流量接管，不负责退出应用**。关闭接管后仍可查看节点、测速和看日志。桌面端开启 TUN 需要系统授权（Windows UAC / macOS 管理员密码 / Linux pkexec），授权失败后回退到非 TUN 模式。

`AppController` 向界面提供状态和操作，`CoreLifecycle` 管理启动、重配置、停止和退出。每次连接由独立的 `CoreSession` 持有 API 客户端和对应平台的资源。`CoreSupervisor` 只接受当前会话的健康检查结果，只有桌面端会自动重启进程；浏览器断开不会关闭共享的 Web 后端。

## 目录结构

```
android/                 Android 工程、Kotlin VpnService、jniLibs
core/                    Go 内核封装（mihomo 依赖）
  cmd/clashx-core/       桌面端内核可执行文件
  cmd/clashx-mobile/     Android c-shared 库（JNI）
  internal/cxcore/       扩展 HTTP 接口、停止/重启
  internal/webhost/      Web 托管：登录链接换 Cookie、/api 反向代理、静态资源
lib/
  main.dart / app.dart   入口、主题、命令面板快捷键、窗口行为
  models/                数据模型
  domain/                运行时配置、节点和连接解析、重试策略
  state/app_controller.dart  面向 UI 的状态和操作入口
  state/core/            各平台会话、生命周期、健康检查与系统代理
  state/features/        配置库、节点、连接、日志、流量、出口检测、设置
  services/              Mihomo API / WebSocket、平台适配、订阅抓取和存储
  theme/                 配色与毛玻璃组件
  ui/shells/             桌面 / 移动 / Web 三套外壳
  ui/views/              控制、节点、配置、连接、日志、工具、分应用
  ui/widgets/            通用组件、速度曲线、命令面板
assets/fonts/            内置 Inter / JetBrains Mono 字体
scripts/build_core.sh    编译内核脚本
scripts/package_web.sh   打包 Web 托管服务端（clashx-core + web 静态资源 + start.sh）
test/                    分层约束、生命周期、配置、节点和界面回归测试
```

## 本地调试

需要先安装 Flutter **3.35.7**、Go **1.24+**、Node 不需要。Linux 桌面还需要 `clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libayatana-appindicator3-dev`（含托盘依赖）。

```bash
cd Clash-X

# 1. 拉取 Flutter 依赖
flutter pub get

# 2. 编译当前平台桌面内核（Linux 示例）
./scripts/build_core.sh desktop linux amd64 core/bin/clashx-core

# 3. 运行 Linux 桌面版
flutter run -d linux
# 或运行已构建版
flutter build linux --release
cp core/bin/clashx-core build/linux/x64/release/bundle/clashx-core
./build/linux/x64/release/bundle/clashx
```

桌面版启动时会自动寻找内核：优先 `CLASHX_CORE_BIN` 环境变量，其次可执行文件同目录的 `clashx-core`，最后向上查找 `core/bin/clashx-core`（源码目录调试时可直接找到）。

### Web 调试 / 部署

Web 端由 `clashx-core web` 同源托管，核心、静态资源和反向代理都在同一个进程里：

```bash
# 1. 构建 Flutter Web 静态资源
flutter build web --release --no-web-resources-cdn

# 2. 编译内核（含 web 子命令）
./scripts/build_core.sh desktop linux amd64 core/bin/clashx-core

# 3. 启动 Web 服务（不设置 CLASHX_SECRET 时，每次启动生成随机密钥）
./core/bin/clashx-core web --listen 127.0.0.1:8080 --web-dir build/web
# 或者直接用打包脚本生成可分发的压缩包
./scripts/package_web.sh
```

启动后终端会打印类似内容：

```text
 Clash-X Web 控制台已启动
 监听地址   : 127.0.0.1:8080
 登录链接 (Login URL): http://127.0.0.1:8080/?token=<随机密钥>
 本机链接   : http://127.0.0.1:8080/?token=<随机密钥>
```

在浏览器打开 **登录链接**：服务端校验 `token` 后写入 `HttpOnly` 登录 Cookie 并 302 跳转到干净的 `/`。之后直接访问 `http://127.0.0.1:8080/` 即可。未登录时页面只显示「需要登录」引导页，不提供任何后端配置入口。登录链接等同于密钥，请勿公开日志。浏览器中的配置是本地保存的，登录页不是本地存储加密机制。

常用环境变量 / 参数：

| 环境变量 | 命令行参数 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `CLASHX_SECRET` | — | 自动生成随机密钥 | 登录密钥，出现在登录链接的 `token` 中 |
| `CLASHX_WEB_LISTEN` | `--listen` | `:8080` | Web 监听地址 |
| `CLASHX_CONFIG` | `--config` | `<数据目录>/config.yaml` | Mihomo 配置文件；不存在时自动生成直连示例配置 |
| `CLASHX_HOME` | `--home` | 系统配置目录下的 `ClashX` | 数据 / 缓存目录 |
| `CLASHX_WEB_DIR` | `--web-dir` | 自动查找可执行文件旁的 `web/` | Flutter Web 构建产物目录 |
| `CLASHX_PUBLIC_URL` | `--public-url` | 自动使用局域网 IP + 端口 | 反向代理 / 公网访问时用于拼接登录链接 |

- `clashx-core web` 内部会把 Mihomo 外部控制器绑定在 `127.0.0.1:<随机端口>` + 随机内部密钥；对外暴露的 `/api/*` 会校验登录 Cookie / `Authorization: Bearer <CLASHX_SECRET>` / `?token=`，再注入内部密钥转发到控制器，并屏蔽 `/api/cx/shutdown`。
- 界面预览：登录后的地址可加 `?shell=mobile` / `?shell=macos` / `?shell=windows` / `?shell=linux` 在浏览器里预览对应平台的布局（例如 `http://<主机>:8080/?shell=mobile`）。
- 开发时如果只想改界面，也可以 `flutter run -d web-server`，但它没有 `/api` 反向代理，完整功能请用上面的 `clashx-core web`。Web 端页面内直接拉取第三方订阅链接仍会受浏览器 CORS 限制。

### 测试与静态检查

```bash
(cd core && go vet ./... && go test ./...)
# Linux：以实际 Android 拨号适配和 CMFA 标签执行竞态检测（需要 patch、C 编译器）
./scripts/build_core.sh test-android
# Linux 示例：先构建真实内核，否则 core_restart_test.dart 会跳过
./scripts/build_core.sh desktop linux amd64 core/bin/clashx-core
flutter analyze
flutter test
```

## Windows 本地构建 / 测试

Windows 构建需要：

1. Flutter SDK（3.35.7 或更新稳定版均可，已验证 Windows + Flutter 3.41.7）
2. Go 1.24+（用于编译 `clashx-core.exe`）
3. **Visual Studio 2022 生成工具**，安装「使用 C++ 的桌面开发」工作负载（包含 MSVC、Windows SDK、CMake、Ninja）
4. 开启 Windows「开发者模式」（设置 → 系统 → 开发者选项），Flutter 插件需要创建符号链接

```powershell
# 在 PowerShell 中进入仓库根目录
cd .\Clash-X
flutter pub get
flutter build windows --release
# 编译 Windows 内核并放到 exe 同目录
$env:CGO_ENABLED="0"; $env:GOOS="windows"; $env:GOARCH="amd64"
cd core; go build -tags with_gvisor -trimpath `
  -ldflags "-s -w -X github.com/metacubex/mihomo/constant.Version=v1.19.35" `
  -o ..\build\windows\x64\runner\Release\clashx-core.exe ./cmd/clashx-core
# 启动
..\build\windows\x64\runner\Release\clashx.exe
```

- 如果默认的 `7890` 代理端口已被其它程序占用（例如同时装了 FlClash），Clash-X 启动时会自动改用随机空闲端口并提示，控制台里的系统代理地址和出口检测会同步使用新端口。
- 托盘可用时关闭窗口只会隐藏，代理继续运行。请从托盘选择「退出 Clash-X」以关闭代理并停止内核。测试新版前请先退出旧版，否则单实例机制只会唤起已有窗口。

## Android 编译

Android 使用 NDK 交叉编译 Go c-shared 库。请使用仓库脚本（需要 `patch` 命令），它在临时目录中对指定版本的 Mihomo 应用 `scripts/mihomo-android.patch`，不改写 Go 模块缓存。这个小补丁只在 VPN 连接期间启用保护回调，断开后保留原生网卡绑定、路由标记和 TCP Fast Open 策略。

```bash
# 1. 编译三种 ABI 的内核库到 android/app/src/main/jniLibs/
./scripts/build_core.sh android /path/to/android-ndk   # 不传路径会自动查找 $ANDROID_HOME/ndk

# 2. 构建未签名的 APK
flutter build apk --release --split-per-abi

# 3. 自行分发时，用自己的证书签名，输出目录必须不存在
CLASHX_SIGNING_DIR=/path/to/private-directory \
  ./scripts/sign_android.sh build/app/outputs/flutter-apk build/signed-apks
```

签名脚本使用 Android SDK Build Tools 36.0.0，默认从 `ANDROID_HOME` 定位。`CLASHX_SIGNING_DIR` 指向仓库外的私有目录，内有 PKCS#12 格式的 `release.p12`（别名 `release`）及仅当前用户可读的 `release.pass`。**私钥和口令不能提交、上传或写入日志**。调试可以直接用 `flutter run`；自己签名的包不能覆盖官方发布包。

- 最低 Android 版本：Android 7.0（API 24）
- 包名：`com.clashx.app`
- Android 端由 `ClashXVpnService` 创建 TUN 并把 fd 交给 Go 内核；`VpnService.protect` 通过 JNI 回调，避免流量回环。
- 分应用代理在 Android「工具 → 分应用代理」里设置，切换后自动重启 VPN 使其生效。

## 通过 GitHub Actions 构建与发布

`Build release candidate` 只读仓库并构建候选包，不持有 Android 密钥。正式签名在本地完成；`Publish prerelease` 验证签名、构建来源与所有附件摘要后才公开草稿。发布附件包括：

| 平台 | 产物 |
| --- | --- |
| Android | `Clash-X-<版本>-android-arm64-v8a.apk`、`armeabi-v7a`、`x86_64` |
| Windows x64 | `Clash-X-<版本>-windows-amd64.zip`（解压后运行 `clashx.exe`） |
| Linux x64 | `Clash-X-<版本>-linux-amd64.tar.gz`（解压后运行 `clashx`） |
| macOS Intel | `Clash-X-<版本>-macos-x64.zip` / `.dmg` |
| macOS Apple Silicon | `Clash-X-<版本>-macos-arm64.zip` / `.dmg` |
| Web | `Clash-X-<版本>-web-linux-amd64.tar.gz`（内含 Linux amd64 `clashx-core`、`web/` 静态资源、`start.sh`；解压后 `CLASHX_SECRET=密钥 ./start.sh`，按日志里的登录链接打开） |
| 源码与校验 | `Clash-X-<版本>-source.tar.gz`（含 `core/vendor` 和 Android 适配补丁）、`SHA256SUMS.txt` |

维护者在 `pubspec.yaml` 更新版本和递增的构建号，并添加 `docs/releases/v<版本>.md`。从 GitHub Actions 手动运行 `Build release candidate`，全部成功后将同一提交快进合并至 `main`，推送对应的 `v<版本>` 标签。

下载该次运行的产物，先核对来源和提交，再用 `scripts/sign_android.sh` 本地签名，并以 `python3 -I scripts/verify_android.py <未签名目录> <已签名目录>` 校验。为标签创建勾选 **Pre-release** 的草稿，上传三份已签名的 APK。大文件传输不稳定时，可改用 `zstd --patch-from=未签名.apk 已签名.apk -o 已签名.apk.zst`（保留完整的发布文件名）仅上传差异。还原和校验均在 Actions 执行，差异文件会在公开前移除。两种方式均不传输签名私钥。

将本地核验过的 11 个发布文件放在同一目录，执行 `sha256sum Clash-X-* | LC_ALL=C sort -k2 > SHA256SUMS.txt`。在 `main` 运行 `Publish prerelease`，传入构建编号 `build_run`、草稿数字 ID `draft_id` 和 `sha256sum SHA256SUMS.txt` 输出的摘要 `manifest_sha256`。工作流核对标签、原始载荷、发布证书及全部摘要后才发布。仅推送标签不会公开附件。

macOS 产物采用 ad-hoc 签名，未经 Apple 公证；Windows 产物未使用 Authenticode 签名。安装前请核实来源和文件摘要。

## 配置与「覆写配置」规则

「更多 → 编辑」可修改名称和订阅地址，本地配置不显示地址。修改地址后，下次点「更新」才会从新地址下载。只修改这些信息不会重启内核。

弹窗的「配置文件」一栏显示文件大小和更新时间。点「编辑」会保存名称和地址，再进入原始 YAML 编辑器；点「上传」可选择 `.yaml`、`.yml` 或 `.txt` 文件替换原文。选中的文件在保存前仅为草稿，取消不会覆盖原文。「更多 → 覆写」仍直接进入覆写编辑器。

- 每个配置由 **原始配置** 与 **覆写配置** 组成；覆写配置非空时始终在生成运行时 YAML 前合并（不再提供开关，更新订阅也始终保留覆写内容），所有覆写项 **排在前面**，与原配置冲突时 **覆写优先**：
  - `rules+`：覆写规则放在原始规则之前（优先匹配）；与原始规则完全相同的条目只保留覆写中的一份
  - `proxies+` / `proxy-groups+`：覆写条目放在列表前面；与原配置 **同名** 的节点 / 分组会被覆写版本替换并移除原位置，避免重复定义
  - 其他以 `+` 结尾的列表：同样覆写项靠前、重复项去重并以覆写为准
  - 以 `+` 结尾的映射（如 `proxy-providers+`）：递归合并，覆写中的键排在前面并覆盖同名键
  - 普通键（如 `dns`、`tun` 的子项）：递归合并，覆写键排在前面，相同子键以覆写为准；普通列表直接整体替换为覆写列表
- 运行时配置由客户端设置 `mixed-port`（默认 7890）、`mode`、`log-level` 与 `tun`。和混合端口冲突的 `port`、`socks-port`、`redir-port`、`tproxy-port` 仅在运行时移除，原文件不变。Android 使用临时文件写入后替换运行时配置，文件描述符只用于当次原生启动。
- 桌面和 Web 使用 `PUT /configs?force=true`；Android 在服务中重载原生内核。仅修改名称或地址不触发重载。应用失败会恢复本地记录；Web 不会把浏览器缓存当成服务器原配置回写。为适应共享服务，Web 上主动选择、更新或保存当前 YAML 时，即使文本未变，也会重新下发配置。
- 内核控制器使用 Mihomo 的认证路由，由 Clash-X 同步管理监听端口，启动失败时释放端口再回退。升级 Mihomo 时需核对 `core/internal/cxcore/controller.go` 中的路由函数签名，并运行控制器重启及 Web 登录、WebSocket 测试。
- 同一配置不会并发更新。下载期间修改的覆写会保留；如果原始配置也被手动编辑，客户端会拒绝用旧请求的响应覆盖新内容。

## 运行与排障

### 桌面端

- 端口冲突时先选择备用端口，确认内核启动后才保存。内核启动日志位于应用数据目录的 `core/core.log`；Linux / macOS 提权模式使用 `core-elevated`，并从普通目录复制已有缓存与 Geo 文件。`GeoSite.dat` 与 `geoip.metadb` 由内核内嵌提供。
- 普通进程通过退出回调和健康检查监控；没有进程句柄的提权实例通过健康检查监控。重试间隔从 0.8 秒开始倍增，最长 12.8 秒。旧会话停止完成前不会启动替代实例，异常重启时保留节点快照。
- 通过托盘退出时，Windows 先写注册表，异步刷新 WinINet；macOS 会为 `networksetup` 授权预留时间，在尝试关闭系统代理后再停止内核。若取消授权或清理超时，请检查系统网络设置中的代理状态。

### Android

- 编译必须使用 `with_gvisor cmfa`。不带 `cmfa` 时，Mihomo 会尝试读取受系统保护的 `/data/system/packages.xml`，导致 TUN 监听器启动失败。原生启动后还要检查监听器状态，不能仅以配置解析成功作为 VPN 已连接的依据。
- `ClashXVpnService` 串行处理命令，通过 `ResultReceiver` 通知 Flutter 实际执行结果。按钮显示服务的实际状态，不用保存的偏好推断。VPN 启动失败会尝试退回本地模式；仅 VPN 接管时保留前台通知。非 VPN 模式下，Android 可能回收后台服务。
- `VpnService.Builder` 使用 `198.18.0.1/30` 与 DNS `198.18.0.2`，对应 `fake-ip-range: 198.18.0.1/16`。本地模式也准备 DNS 配置。`detachFd()` 将 TUN 描述符交给原生内核；正常停止由 sing-tun 关闭，启动失败时由原生层处理尚未接管的描述符。
- `cmfa` 嵌入模式下不能依赖 `PATCH/PUT /configs`，切换模式使用 `POST /cx/mode`。`protect`、`resolveUid`、`resolvePackage` 和 `systemDns` 通过 JNI 调用，修改类名或混淆规则时应重新检查 Release 产物。Android 10 及以上支持通过系统 API 查询连接所属 UID。

### 节点与出口检测

- 合并 `/proxies` 和 `/providers/proxies`，排除内置策略后统计叶子节点。Provider 节点使用专属 `healthcheck` 接口；`DIRECT` 可测速，分组、拒绝和占位策略不参与测速。同一节点出现在多个分组时共享本轮测速结果。
- `GLOBAL` 仅在全局模式显示并排在首位。切换节点会重新检测出口；本地接管关闭时通过 `/cx/exit-ip?direct=1` 直连探测。Web 只显示服务器侧的出口。

## 已知限制

- **Web**：页面内直接按 URL 拉取第三方订阅仍受浏览器 CORS 限制（本地上传 YAML、切换节点、编辑配置、连接/日志等全部可用）；Web 端不能设置服务器本机系统代理，TUN 开关会调用服务端内核的 `PATCH /configs`，权限不足时会提示失败。暴露到公网时请在前面加 HTTPS 反向代理并设置 `CLASHX_PUBLIC_URL`。
- **Windows**：已在 Windows 11 本机完成 Flutter 3.41.7 构建 + 原生 `clashx-core.exe` 启动验证（界面、出口 IP 检测、provider 节点合并与测速、停止后重新启动、端口冲突自动避让、窗口缩放边框）。TUN 需要管理员权限（UAC 提权）；启动时会弹出系统 UAC 确认框，请点「是」；自动化测试环境无法点击安全桌面，因此提权 TUN 请在真实桌面手动确认一次。
- **macOS**：安装包由 GitHub Actions 构建（ad-hoc 签名，首次打开需右键「打开」）；本机没有 macOS 环境做运行时测试。
- **Linux 系统代理**：使用 GNOME `gsettings`，KDE 等桌面环境暂不自动配置。
- **Linux 原生窗口在 WSLg 下**：需要软件渲染（`LIBGL_ALWAYS_SOFTWARE=1`）；真实桌面环境使用 GPU 渲染即可。
- 暂未实现：开机自启、规则集可视化编辑、订阅流量统计展示（标签页/流量统计字段后续可扩展）。

## 开发约定

- 不是把 FlClash 源码改个名字：界面、状态管理、内核桥接、配置合并均独立实现。
- 修改界面后请运行 `flutter analyze` 与 `flutter test`。
- 修改 `core/` 后请运行 `go vet ./... && go test ./...`（包含 web 登录 / 反向代理测试）。
- 发布 Web 包：`flutter build web --release --no-web-resources-cdn && ./scripts/package_web.sh`。
