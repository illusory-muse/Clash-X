# Clash-X

Clash-X 是一个基于 **Flutter + Mihomo 内核** 的跨平台代理客户端，界面按 `clash_x_mihomo_ui.html` 的设计稿实现：Apple HIG 毛玻璃风格、亮/暗双主题、桌面（macOS / Windows / Linux）与 Android 各自的原生化布局，以及由 `clashx-core web` 同源托管的 Web 控制台（启动即打印带密钥的登录链接，无需在界面里配置任何后端地址）。

- 支持平台：**Android / Windows / Linux / macOS（Intel x86_64 + Apple Silicon arm64）/ Web**
- 代理内核：直接引用 [`MetaCubeX/mihomo`](https://github.com/MetaCubeX/mihomo) `v1.19.35`（Go module），不是调用官方二进制
- 完全独立实现，未复制 FlClash 代码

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
| **Android 布局** | **macOS 桌面布局** |
| ![Android](docs/screenshots/mobile-home.jpg) | ![macOS](docs/screenshots/macos-desktop.jpg) |

## 功能

- **控制台**：实时上下行速度曲线、出口 IP 检测、TUN / 系统代理开关、出站模式（规则 / 全局 / 直连）、当前配置、本次流量、活跃连接数、内网 IP；右下角电源键是**代理总开关**（内核随 App 常驻并自动守护重启）
- **节点**：按代理组分页、搜索、按延迟排序、手动切换节点、一键批量测速（真实调用内核延迟测试）、信号条与延迟着色
- **配置**：订阅链接 / 本地 YAML 导入、在线更新（单个 / 全部）、切换生效配置、删除、**编辑原始配置** 与 **覆写配置（`rules+` 等，更新订阅自动保留）**、保存后校验并热重载
- **连接**：实时连接列表，全部 / 代理 / 直连过滤，按域名、进程、节点搜索，单条断开与一键清空
- **日志**：实时日志流，全部 / 分流 / 信息 / 警告过滤，暂停 / 继续、清空
- **Android 专属**：`VpnService` 真实 VPN 接管、分应用代理（全部 / 白名单 / 黑名单）、应用列表读取
- **桌面专属**：各系统独立窗口外观（macOS 红绿灯、Windows 11 标题按钮、Linux GNOME 圆形按钮）、系统代理设置（Windows 注册表 / macOS networksetup / Linux GNOME gsettings）、TUN 管理员提权
- **命令面板**：`Ctrl+K` / `⌘K` 快速切换 TUN、系统代理、模式、主题、页面与配置编辑
- **Web 控制台（托管模式）**：`clashx-core web` 把内核、Flutter Web 界面和反向代理打包在同一个服务里；启动日志直接输出带密钥的登录链接，浏览器点开即可登录（HttpOnly Cookie），界面里**不需要填写后端地址或密钥**；所有 `/api/*` REST 与 WebSocket 请求都由服务端同源反向代理到内部 Mihomo 控制器

## 架构（给不懂 Go / Flutter 的你）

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
  - `core/cmd/clashx-core`：桌面端内核进程（Linux / Windows / macOS），额外提供 `/cx/info`、`/cx/exit-ip`、`/cx/shutdown` 三个接口。
  - `core/cmd/clashx-mobile`：Android 动态库 `libclashx_core.so`，通过 JNI 被 Kotlin 的 `VpnService` 调用，负责 `VpnService.protect(fd)` 防回环、TUN fd 注入。
  - `core/internal/cxcore`：桌面和移动端共享的扩展接口与停止/重启逻辑。
- `android/`：Kotlin `ClashXVpnService`、`NativeCore` JNI 声明与 `MainActivity` 通道。
- `scripts/build_core.sh`：一键编译各平台内核。
- `.github/workflows/build.yml`：GitHub Actions 自动编译所有平台并发布 Release。

### 各平台运行方式

| 平台 | 内核形态 | 说明 |
| --- | --- | --- |
| Linux / Windows / macOS | 随应用分发的 `clashx-core` 子进程 | Flutter 通过 `127.0.0.1:<随机端口>` + 随机密钥连接它 |
| Android | 前台服务守护 `libclashx_core.so` + `VpnService` | 打开 App 自动启动本地内核（无 VPN 也能看节点/测速）；点亮总开关时申请 VPN 权限并把内核切换为 TUN 模式
| Web | `clashx-core web` 同源托管 | 服务端启动内核并打印登录链接；浏览器只访问本服务，`/api/*` 由服务端反向代理，无需配置后端地址 |

> 内核是常驻守护进程：启动 App 即自动启动（即使还没有配置也会生成内置空配置 `MATCH,DIRECT`）；主进程意外退出会被自动重启，节点列表不会清空。右下角电源键只控制代理总开关：桌面端开关 TUN / 系统代理的接管，Android 端开关 VPN；关闭总开关后内核继续运行，仍可查看节点、切换节点、测速和看日志。开启 **TUN** 时会后台请求管理员权限（Windows UAC / macOS 管理员密码 / Linux pkexec）；取消授权会自动回退为系统代理/普通模式。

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
  state/app_controller.dart  全部状态与业务逻辑
  services/              Mihomo API、运行时配置生成、平台适配、订阅抓取
  theme/                 配色与毛玻璃组件
  ui/shells/             桌面 / 移动 / Web 三套外壳
  ui/views/              控制、节点、配置、连接、日志、工具、分应用
  ui/widgets/            通用组件、速度曲线、命令面板
assets/fonts/            内置 Inter / JetBrains Mono 字体
scripts/build_core.sh    编译内核脚本
scripts/package_web.sh   打包 Web 托管服务端（clashx-core + web 静态资源 + start.sh）
test/widget_test.dart    配置生成单元测试
```

## 本地调试

需要先安装 Flutter **3.35.7**、Go **1.24+**、Node 不需要。Linux 桌面还需要 `clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev`。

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
flutter build web --release

# 2. 编译内核（含 web 子命令）
./scripts/build_core.sh desktop linux amd64 core/bin/clashx-core

# 3. 启动 Web 服务（环境变量 CLASHX_SECRET 就是登录密钥）
CLASHX_SECRET=mysecret ./core/bin/clashx-core web \
  --listen 0.0.0.0:8080 --web-dir build/web
# 或者直接用打包脚本生成可分发的压缩包
./scripts/package_web.sh 1.0.0
```

启动后终端会打印类似内容：

```text
 Clash-X Web 控制台已启动
 监听地址   : [::]:8080
 登录链接 (Login URL): http://192.168.3.12:8080/?token=mysecret
 本机链接   : http://127.0.0.1:8080/?token=mysecret
```

在浏览器打开 **登录链接**：服务端校验 `token` 后写入 `HttpOnly` 登录 Cookie 并 302 跳转到干净的 `/`。之后直接访问 `http://<主机>:8080/` 即可。未登录时页面只显示「需要登录」引导页，不提供任何后端配置入口。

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
cd core && go test ./...          # 内核封装的单元测试（含同进程停止/重启）
cd .. && flutter analyze && flutter test
```

## Windows 本地构建 / 测试

Windows 构建需要：

1. Flutter SDK（3.35.7 或更新稳定版均可，已验证 Windows + Flutter 3.41.7）
2. Go 1.24+（用于编译 `clashx-core.exe`）
3. **Visual Studio 2022 生成工具**，安装「使用 C++ 的桌面开发」工作负载（包含 MSVC、Windows SDK、CMake、Ninja）
4. 开启 Windows「开发者模式」（设置 → 系统 → 开发者选项），Flutter 插件需要创建符号链接

```powershell
# 在 PowerShell 中
cd D:\Work\Clash-X-win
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
- 退出窗口时会先关闭系统代理、通知内核 `/cx/shutdown`，再销毁窗口，不会残留 `clashx-core.exe`。

## Android 编译

Android 使用 NDK 交叉编译 Go c-shared 库：

```bash
# 1. 编译三种 ABI 的内核库到 android/app/src/main/jniLibs/
./scripts/build_core.sh android /path/to/android-ndk   # 不传路径会自动查找 $ANDROID_HOME/ndk

# 2. 构建 APK
flutter build apk --release --split-per-abi
# 产物：build/app/outputs/flutter-apk/app-*-release.apk
```

- 最低 Android 版本：Android 7.0（API 24）
- 包名：`com.clashx.app`
- Android 端由 `ClashXVpnService` 创建 TUN 并把 fd 交给 Go 内核；`VpnService.protect` 通过 JNI 回调，避免流量回环。
- 分应用代理在 Android「工具 → 分应用代理」里设置，切换后自动重启 VPN 使其生效。

## 通过 GitHub 自动构建与发布（Windows / macOS 推荐）

仓库已经配置好 `.github/workflows/build.yml`，会产出：

| 平台 | 产物 |
| --- | --- |
| Android | `Clash-X-<版本>-android-arm64-v8a.apk`、`armeabi-v7a`、`x86_64` |
| Windows x64 | `Clash-X-<版本>-windows-amd64.zip`（解压后运行 `clashx.exe`） |
| Linux x64 | `Clash-X-<版本>-linux-amd64.tar.gz`（解压后运行 `clashx`） |
| macOS Intel | `Clash-X-<版本>-macos-x64.zip` / `.dmg` |
| macOS Apple Silicon | `Clash-X-<版本>-macos-arm64.zip` / `.dmg` |
| Web | `Clash-X-<版本>-web-linux-amd64.tar.gz`（内含 Linux amd64 `clashx-core`、`web/` 静态资源、`start.sh`；解压后 `CLASHX_SECRET=密钥 ./start.sh`，按日志里的登录链接打开） |

使用步骤：

```bash
# 当前仓库已经关联远端：
#   git@github.com-myflv:myflv/Clash-X.git（SSH 别名指向 myflv 账号）
git push -u origin main

# 发版：打一个 v 开头的标签并推送，Actions 会自动构建并创建 Release
git tag v1.0.0
git push origin v1.0.0
```

也可以在 GitHub 仓库的 **Actions → build → Run workflow** 手动触发（只上传构建产物，不创建 Release）。

> 说明：当前 APK 使用 Flutter 模板的 debug 签名配置发布，可直接侧载安装；正式上架或长期分发时，请在 `android/app/build.gradle.kts` 配置自己的 keystore。macOS 产物为 ad-hoc 签名（未公证），首次打开需右键「打开」或在终端执行 `xattr -dr com.apple.quarantine /Applications/Clash-X.app`。

## 配置与「覆写配置」规则

- 每个配置由 **原始配置** 与 **覆写配置** 组成；覆写配置非空时始终在生成运行时 YAML 前合并（不再提供开关，更新订阅也始终保留覆写内容），所有覆写项 **排在前面**，与原配置冲突时 **覆写优先**：
  - `rules+`：覆写规则放在原始规则之前（优先匹配）；与原始规则完全相同的条目只保留覆写中的一份
  - `proxies+` / `proxy-groups+`：覆写条目放在列表前面；与原配置 **同名** 的节点 / 分组会被覆写版本替换并移除原位置，避免重复定义
  - 其他以 `+` 结尾的列表：同样覆写项靠前、重复项去重并以覆写为准
  - 以 `+` 结尾的映射（如 `proxy-providers+`）：递归合并，覆写中的键排在前面并覆盖同名键
  - 普通键（如 `dns`、`tun` 的子项）：递归合并，覆写键排在前面，相同子键以覆写为准；普通列表直接整体替换为覆写列表
- Clash-X 在最终运行时配置里强制写入自己的运行参数：`mixed-port`（默认 7890）、`mode`（界面选择）、`log-level: info`、`tun`（桌面由 TUN 开关控制；Android 注入 VPN fd）。
- 保存原始配置 / 覆写配置时会先做 YAML 校验，再通过 `PUT /configs?force=true` 热重载；内核解析失败会回滚并提示具体错误。
- 编辑订阅的原始配置不会自动覆盖「覆写配置」，更新订阅时覆写配置始终保留。编辑覆写配置页不再显示「更新订阅后保留这里的配置」开关与底部提示。

## 稳定性细节（已修复的常见问题）

- **核心启动慢 / 首次启动卡在 Geo 规则**：`GeoSite.dat` 与 `geoip.metadb` 已直接内嵌进内核二进制（`core/internal/cxcore/geodata/`），首次启动会释放到内核目录，不再联网下载 Geo 数据。冷启动通常几百毫秒完成。
- **TUN 提权后缺少缓存**：Linux / macOS 提权内核使用独立的 `core-elevated` 目录，启动时通过 `--seed-home` 从普通内核目录复制已有缓存与 Geo 文件；Windows 提权沿用同一用户目录。每次启动的核心日志写入 `core/core.log`（`--log-file`），排查问题先看它。
- **订阅节点数量不对 / 分组测速超时**：Mihomo 1.19 的 `/proxies` 不包含 proxy-provider 动态节点，界面现在同时读取 `/providers/proxies` 并合并节点；节点卡片记录所属 provider，测速改走 `/providers/proxies/{provider}/{proxy}/healthcheck`。首页节点数按全部叶子节点去重统计。
- **停止内核后无法再启动**：启动内核前显式切到有效工作目录，并处理原工作目录被删除/失效（`PathNotFoundException`）的情况。
- **本地端口被占用**：启动前检测 `mixed-port`，被占用时自动挑选空闲端口、持久化设置并弹出提示。
- **Windows 窗口不能拖动调整大小**：Windows 保留系统边框与标题栏行为（仅自绘标题按钮），窗口可自由缩放；Linux / macOS 仍为无边框自绘。
- **Tab 点击出现黑色阴影**：统一去掉 Material 默认的 splash / focus / hover 高亮，选中与悬停阴影对齐 HTML 设计稿的浅色轻阴影。
- **桌面端单实例与托盘**：使用本机临时目录文件锁 + 回环端口唤醒，第二实例启动时只通知已有窗口显示并立即退出，不再出现多个 Clash-X；点击窗口关闭按钮隐藏到系统托盘（保留内核/代理运行），托盘左键显示主窗口、右键菜单支持「显示主窗口 / 退出 Clash-X」，从托盘退出时才执行清理并真正结束进程。
- **桌面端测速逐节点刷新**：一键测速不再等全部节点完成才一次性渲染，每个节点的延迟返回后立刻更新到列表，测速 FAB 仍在全部完成后恢复。
- **Android 深色/浅色背景对齐设计稿**：移动端 Scaffold 使用设计稿 `glass-content` 底色叠在 Mesh 背景之上，深色模式不再直接透出大面积发光渐变背景。
- **Android 配置页添加按钮**：按新版设计稿移到右下角蓝色 `+` 悬浮按钮（FAB），标题栏不再放添加按钮。
- **Android 底部导航遮挡内容 / FAB 位置**：底部导航栏区域改为从滚动视口扣除，所有页面内容在底栏上方裁切滚动；首页电源、节点测速、配置添加三个 FAB 统一固定在内容区右下角、底栏上方。
- **Android 返回键直接退出**：接入 `PopScope`：配置编辑页返回配置列表、工具二级页（活跃连接 / 内核日志 / 分应用代理）返回工具页，搜索框打开时先关闭搜索；底层页面才交给系统处理。
- **Android VPN 通知**：**只在 VPN 开启时显示常驻通知**，每秒从内核 `/connections` 读取并显示上下行网速与活跃连接数；VPN 关闭时立即移除前台通知并降级为普通后台服务（内核在 App 前台使用期间继续运行但通知栏不显示任何常驻通知）。Android 13+ 只在开启 VPN 时请求通知权限，并使用自绘 X 状态栏小图标。
- **内核常驻与自动守护（桌面 / Android）**：桌面端进程退出通过 `exitCode` 监听（提权模式由健康检查兜底），异常退出按 0.8s / 1.6s / 3.2s … 指数退避自动重启，期间保留上次节点快照；正常停止会先标记预期退出，不会触发守护重启。Android 由服务持有本地内核，VPN 开关切换时在同一服务内重启原生内核（有 fd 走 TUN，无 fd 走本地代理/API），不会丢失核心生命周期；VPN 开启时服务为前台服务并显示通知，VPN 关闭时移除通知、改回普通后台服务。
- **代理总开关**：`proxyEnabled` 作为总闸，`tunEnabled` / `systemProxyEnabled` 为子开关；关闭总开关会记住上次选择并关闭 TUN / 系统代理（Android 关闭 VPN），重新打开时恢复上次接管方式；桌面首次打开且无历史时默认启用系统代理；单独打开 TUN 或系统代理会自动点亮总开关。
- **TUN 开关显示已关闭 / 出口检测首次失败**：Mihomo REST API 比 TUN 网卡就绪早约 0.5 秒，之前界面过早读取 `/configs` 把 `tunEnabled` 写回 false，同时立即发起出口探测导致瞬时失败。启动提权内核后会等待 `tun.enable == true` 并留出路由稳定时间；首次出口检测失败会自动退避重试多次；TUN 超时未启用会停掉提权内核并回退普通模式。
- **Windows 侧边栏悬停阴影过深**：`glassSubtle.withValues(alpha: 0.6)` 会把原本 4.5% 透明度改成 60% 深色。修正为直接使用 `glassSubtle`，与 HTML 悬停样式一致。
- **空状态与 0 配置**：允许删除最后一个配置，不再自动生成占位的 Starter。无配置时内核使用内置空配置继续运行，控制台显示「暂无配置」条、节点页显示「暂无节点」空状态卡片、配置页显示「还没有配置文件」；有配置但当前分组无节点 / 搜索无结果也会显示设计稿中的对应空状态与操作按钮；添加/删除/切换配置对运行中的内核热重载。
- **GLOBAL 分组**：`GLOBAL` 只在全局模式下显示，并排在分组标签第一位、切换全局模式时自动选中；规则 / 直连模式隐藏 `GLOBAL`，切回时自动回到首个普通分组。模式切换失败会同时回滚模式与当前分组。
- **DIRECT 测速**：`DIRECT`（Direct 类型）现在参与一键测速，通过 Mihomo `/proxies/DIRECT/delay` 实测直连延迟；仅跳过分组以及 REJECT / REJECT-DROP / PASS / Compatible / Dummy / Unknown 等不可测项。
- **分应用代理列表**：顶部「全部应用 / 白名单 / 黑名单」分段、说明文字与搜索框固定不动，只有应用列表在剩余高度内滚动；列表改为按需构建的 `ListView.builder` 并由圆角裁切，长列表底部圆角保持完整。
- **移动端配置「更多」菜单**：由底部弹层改为锚定在卡片 `⋮` 按钮右下方的浮层下拉菜单（192px 宽、圆角 16、编辑配置 / 覆写配置 / 更新配置 / 红色删除），点击空白处收起，与设计稿一致。
- **本次流量进度条**：没有流量时不再因为子项为空而缩成一个灰色小竖条；横条占满宽度并显示为灰色轨道，有流量后按上下行比例显示两种蓝色。
- **分应用代理应用图标**：Android 端从 `PackageManager` 读取真实应用图标（压缩为 96×96 PNG 经通道传给 Flutter），显示真实图标；读取失败时才回退到首字母色块。
- **页面滑动切换（仅 Android 移动端）**：按导航顺序方向做整页横向滑页（240ms easeOutCubic，新页从边缘滑入、旧页同步滑出，两页不重叠、不做透明度混合，因此没有残影）；桌面 Windows / Linux / macOS 和 Web 保持各自的直接切换样式，不做滑页。
- **分段 Tab / 胶囊 Tab 阴影**：移除 `AppleSegmented` 与 `PillTabs` 选中项的 `BoxShadow`，并把 `AppleSegmented`（分应用代理「全部应用 / 白名单 / 黑名单」等）改为无动画、无 hover 底色的静态选中块，点击瞬间只有白色选中背景变化，不再出现阴影或过渡灰影。
- **出口检测与总开关一致**：`/cx/exit-ip` 支持 `?direct=1` 直连探测。总开关打开时经内核本地代理端口检测代理出口 IP；总开关关闭时绕过核心直连探测真实本机出口 IP，切换开关后自动重新检测。
- **节点测速加载动画**：点击一键测速后，右下角测速 FAB 从闪电图标切换为白色旋转 loading 圈（与首页电源按钮处理中状态一致），测速结束恢复闪电图标。
- **首页电源 / 总开关按钮视觉（设计稿 v3）**：关闭状态用高亮蓝色悬浮按钮（白色播放图标 + 蓝色光晕）引导一键开启；开启状态改为低调的灰色半透明按钮（`glassSubtle` + 细边框 + 浅阴影、灰色电源图标），与新版设计稿一致；桌面与 Android 共用同一按钮组件。
- **配置「覆写配置」**：原「追加配置」统一更名为「覆写配置」（菜单、编辑页标题、命令面板、默认模板与文档）。合并逻辑改为所有覆写列表项排在原配置前面；同名节点 / 分组 / Provider 以及完全相同的规则去重，只保留覆写版本；映射递归合并时覆写键在前且同名键覆写优先。
- **配置更多菜单圆角**：去掉移动端下拉菜单外层浅色边框（它会叠在红色删除行底部形成白边瑕疵），改由外层裁剪保证底部圆角干净。
- **Windows 关闭窗口卡住**：`onWindowClose` 以前直接 `await shutdown(); await destroy()`，任何清理步骤抛异常或外部命令（如刷新系统代理的 PowerShell / reg）卡住都会导致窗口永远关不掉。现在清理流程每步都有超时（系统代理 3s、停止内核 3s，`_mustRun` 6s、PowerShell 刷新 3s），`disposeAll` 杀死进程加异常保护；`onWindowClose` 增加 `_closing` 防重入并用 `try/finally` 确保一定执行 `windowManager.destroy()`，最后兜底 `exit(0)`，最坏 7 秒内必定退出（正常路径仍是毫秒级）。
- **Android 开启 VPN 后仍然断网（mihomo `cmfa` 构建标签缺失）**：真机日志显示 `Start TUN listening error: build android rules: read packages list: open /data/system/packages.xml: permission denied`。mihomo 的 `listener/sing_tun/server_android.go` 带 `//go:build android && !cmfa`，未加 `cmfa` 时会尝试读取受 SELinux 保护的 `/data/system/packages.xml` 来构建 Android 进程规则，读取失败导致 sing-tun 根本没有创建 TUN 监听器——VpnService 已建立 `tun0` 接管路由，但没人读写这个 fd，于是整机断网、节点测速回环超时。`scripts/build_core.sh android` 现在使用 `-tags "with_gvisor cmfa"`，改走 `server_notandroid.go` 的空 buildAndroidRules，TUN 监听正常启动。
- **CMFA 构建的 Android 进程/包名与系统 DNS 补齐**：`cmfa` 模式下 mihomo 跳过原生 `/proc` 进程查找，改调 `process.DefaultPackageNameResolver`；之前未注册该解析器，导致 PROCESS-NAME 规则与连接列表里的进程名为空。现在 Go 侧注册 JNI 解析器：Kotlin `ClashXVpnService.resolveUid` 用 `ConnectivityManager.getConnectionOwnerUid`、`resolvePackage` 用 `PackageManager.getPackagesForUid`，并回退读取 `metadata.RawDstAddr` 以保留 fake-IP 连接被 `preHandleMetadata` 清空前的原始目标地址；同时把底层非 VPN 网络的 DNS 通过 `dns.UpdateSystemDNS` 注入 mihomo（带 `:53` 端口），`nameserver: system` 也能工作。
- **CMFA/embed 模式禁用 `PATCH/PUT /configs`**：mihomo `hub/route/configs.go` 在 embed 模式（`cmfa` 默认开启）下不注册配置更新路由。Android 上切换运行模式改走自研 `POST /cx/mode`（直接 `tunnel.SetMode`）并同步改写 `runtime.yaml`；应用配置（保存/切换/更新订阅）改为重写 `runtime.yaml` 后在服务内重启原生内核（VPN 开启时关闭并重新建立 TUN），并用内核启动代次 `generation` 等待新实例真正就绪，失败时回滚旧 YAML 与 VPN 状态。
- **Android 空状态卡片宽度 / 本次流量卡片底部空白**：移动端配置页、节点页空状态卡片外层补 `SizedBox(width: double.infinity)`，与设计稿 `w-full` 一致；`本次流量` 卡片改为 `spaceBetween` 三组布局（标题 / 数值+横条 / 下载上传图例），在固定高度内撑满，不再在底部留空白。
- **Android 开启 VPN 后仍然断网（TUN 网段与内核网段不一致）**：Kotlin `VpnService.Builder` 之前配置 `172.19.0.1/30` + DNS `172.19.0.2`，但 mihomo 根据 `dns.fake-ip-range` 推导出的 sing-tun `inet4-address` 是 `198.18.0.1/30`。TUN 子网不匹配会导致 sing-tun 丢弃入站包 / DNS 回包无法送达，表现仍是 VPN 已建立但整机无网、测速失败。现在对齐为 `198.18.0.1/30` + DNS `198.18.0.2`（与 mihomo 默认及 FlClash 当前做法一致），Android 运行时强制 `enhanced-mode: fake-ip` 与 `fake-ip-range: 198.18.0.1/16` 保证推导稳定。
- **Android 开启 VPN 后仍然断网（fd 落在标准流 / 多次 dup）**：Android 应用进程启动时标准流 fd 0/1/2 可能是关闭的，`ParcelFileDescriptor.dup()` 会分配到 0/1/2，而 mihomo/sing-tun 以 `fd <= 0` 作为“无 TUN”哨兵，导致真正 VPN fd 被当成本地模式（无 TUN 监听、无 protect 钩子，但系统 VPN 已接管路由）。服务现在启动时先用 `/dev/null` 占住标准流槽位，VPN fd 必须 `> 2` 才使用；并回归到标准 VpnService 交接方式：`builder.establish().detachFd()` 直接把原始 TUN fd 交给原生内核，由 sing-tun 全权持有并在停止时关闭；Go 仅在启动失败路径兜底关闭，不再额外多次 `dup`，也不再自行重复关闭。
- **Android 开启 VPN 后整机断网、测速全超时（fd 0 被误当 TUN）**：原生内核本地模式启动时 `ownedTunFd` 被错误写成 `0`（应表示“无 TUN”的哨兵是 `-1`）。随后开启 VPN 调用 `NativeCore.stop()` 时执行了 `syscall.Close(0)`，把进程的标准输入 fd 0 关掉；接着 `ParcelFileDescriptor.dup()` 分配到了 fd 0，Go 侧用 `fd > 0` 判断 VPN/TUN 模式，于是把真正的 VPN fd 当成“本地模式”：既没有启用 TUN 监听，也没有安装 `VpnService.protect` 防回环钩子，但 Android 系统的 VPN 接口已经建立并接管全部路由，导致整机数据包被黑洞、延迟测试流量回环超时。现在本地模式固定存 `-1`，停止时只关闭 `> 0` 的 fd，并在成功启动时明确区分本地模式与 VPN fd。
- **Android 开启 VPN 后无法上网（DNS）**：本地常驻内核使用 `tun.enable: false` 的运行时配置；之前只有 `androidFd > 0` 才注入默认 DNS，而服务切换 VPN 时只由 Go 侧补丁开启 TUN / fd，不会补 DNS。结果 TUN 的 `dns-hijack: any:53` 把 DNS 请求交给未启用的 DNS 模块，手机表现为连上 VPN 但无法解析域名、无法上网。现在 Android 运行时配置无论本地还是 VPN 模式都会始终写入并启用 `dns`（以默认 fake-ip 配置兜底，保留配置里的 nameserver 等字段并强制 `enable: true`）。
- **Android 关闭 VPN 后残留导致断网**：之前 `Builder.establish()` 返回的 `ParcelFileDescriptor` 被直接 `detachFd()`，服务持有的 PFD 已失效，`close()` 是空操作；当原生内核停止/启动失败或切换本地内核时，若原生 fd 未被关闭，Android VPN 接口会残留并吞掉流量导致手机断网。现在保留原始 PFD 所有权，用 `ParcelFileDescriptor.dup()` 复制一份 fd 交给原生内核；停止时先 `NativeCore.stop()`，再关闭原始 PFD，Go 侧停止/启动失败路径也会显式 `syscall.Close` 原生 fd，双保险确保 VPN 接口一定被取消。

## 已知限制

- **Web**：页面内直接按 URL 拉取第三方订阅仍受浏览器 CORS 限制（本地上传 YAML、切换节点、编辑配置、连接/日志等全部可用）；Web 端不能设置服务器本机系统代理，TUN 开关会调用服务端内核的 `PATCH /configs`，权限不足时会提示失败。暴露到公网时请在前面加 HTTPS 反向代理并设置 `CLASHX_PUBLIC_URL`。
- **Windows**：已在 Windows 11 本机完成 Flutter 3.41.7 构建 + 原生 `clashx-core.exe` 启动验证（界面、出口 IP 检测、provider 节点合并与测速、停止后重新启动、端口冲突自动避让、窗口缩放边框）。TUN 需要管理员权限（UAC 提权）；启动时会弹出系统 UAC 确认框，请点「是」；自动化测试环境无法点击安全桌面，因此提权 TUN 请在真实桌面手动确认一次。
- **macOS**：安装包由 GitHub Actions 构建（ad-hoc 签名，首次打开需右键「打开」）；本机没有 macOS 环境做运行时测试。
- **Linux 系统代理**：使用 GNOME `gsettings`，KDE 等桌面环境暂不自动配置。
- **Linux 原生窗口在 WSLg 下**：需要软件渲染（`LIBGL_ALWAYS_SOFTWARE=1`）；真实桌面环境使用 GPU 渲染即可。
- 暂未实现：开机自启、托盘菜单、规则集可视化编辑、订阅流量统计展示（标签页/流量统计字段后续可扩展）。

## 开发约定

- 不是把 FlClash 源码改个名字：界面、状态管理、内核桥接、配置合并均独立实现。
- 修改界面后请运行 `flutter analyze` 与 `flutter test`。
- 修改 `core/` 后请运行 `go vet ./... && go test ./...`（包含 web 登录 / 反向代理测试）。
- 发布 Web 包：`flutter build web --release && ./scripts/package_web.sh`。
