# Clash-X

Clash-X 是一个基于 **Flutter + Mihomo 内核** 的跨平台代理客户端，界面按 `clash_x_mihomo_ui.html` 的设计稿实现：Apple HIG 毛玻璃风格、亮/暗双主题、桌面（macOS / Windows / Linux）与 Android 各自的原生化布局，以及可直接在浏览器打开的 Web 控制台。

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

## 功能

- **控制台**：实时上下行速度曲线、出口 IP 检测、TUN / 系统代理开关、出站模式（规则 / 全局 / 直连）、当前配置、本次流量、活跃连接数、内网 IP、内核启停
- **节点**：按代理组分页、搜索、按延迟排序、手动切换节点、一键批量测速（真实调用内核延迟测试）、信号条与延迟着色
- **配置**：订阅链接 / 本地 YAML 导入、在线更新（单个 / 全部）、切换生效配置、删除、**编辑原始配置** 与 **追加配置（`rules+` 等，更新订阅自动保留）**、保存后校验并热重载
- **连接**：实时连接列表，全部 / 代理 / 直连过滤，按域名、进程、节点搜索，单条断开与一键清空
- **日志**：实时日志流，全部 / 分流 / 信息 / 警告过滤，暂停 / 继续、清空
- **Android 专属**：`VpnService` 真实 VPN 接管、分应用代理（全部 / 白名单 / 黑名单）、应用列表读取
- **桌面专属**：各系统独立窗口外观（macOS 红绿灯、Windows 11 标题按钮、Linux GNOME 圆形按钮）、系统代理设置（Windows 注册表 / macOS networksetup / Linux GNOME gsettings）、TUN 管理员提权
- **命令面板**：`Ctrl+K` / `⌘K` 快速切换 TUN、系统代理、模式、主题、页面与配置编辑
- **Web 控制台**：连接任意 Mihomo 外部控制器（`external-controller` + `secret`），支持多后端管理与切换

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
                │ Web / 远程：直接连接 external-controller（HTTP + WS）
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
| Android | 应用内 `libclashx_core.so` + `VpnService` | 点电源按钮申请 VPN 权限后启动 |
| Web | 无内置内核 | 连接远程 `external-controller`；在顶部「后端」菜单里添加地址和密钥 |

> 桌面端开启 **TUN** 时会重启内核并请求管理员权限（Windows UAC / macOS 管理员密码 / Linux pkexec）；取消授权会自动回退为普通模式（不启用 TUN），其余代理功能不受影响。

## 目录结构

```
android/                 Android 工程、Kotlin VpnService、jniLibs
core/                    Go 内核封装（mihomo 依赖）
  cmd/clashx-core/       桌面端内核可执行文件
  cmd/clashx-mobile/     Android c-shared 库（JNI）
  internal/cxcore/       扩展 HTTP 接口、停止/重启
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

### Web 调试

Web 端不能自带内核，需要先启动一个 Mihomo 外部控制器（可以是另一台机器上的 Clash-X / Mihomo）：

```bash
# 在本机启动调试内核（示例：监听 0.0.0.0 仅用于局域网调试）
./build/linux/x64/release/bundle/clashx-core \
  --home /tmp/clashx-home --config /tmp/clashx-home/runtime.yaml \
  --controller 0.0.0.0:19090 --secret testsecret

# 启动 Flutter Web
flutter run -d web-server --web-port 8080 --web-hostname 0.0.0.0
```

浏览器打开：

```
http://127.0.0.1:8080/?backend=http%3A%2F%2F127.0.0.1%3A19090&secret=testsecret&name=我的后端
```

也可以直接打开页面后在右上角「后端」菜单里添加 / 编辑控制器地址与密钥（顶层 `Secret`）。

### 测试与静态检查

```bash
cd core && go test ./...          # 内核封装的单元测试（含同进程停止/重启）
cd .. && flutter analyze && flutter test
```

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
| Web | `Clash-X-<版本>-web.zip` |

使用步骤（拿到 GitHub 小号后）：

```bash
# 在 GitHub 新建空仓库后
git remote add origin https://github.com/<你的账号>/<仓库名>.git
git push -u origin main

# 发版：打一个 v 开头的标签并推送，Actions 会自动构建并创建 Release
git tag v1.0.0
git push origin v1.0.0
```

也可以在 GitHub 仓库的 **Actions → build → Run workflow** 手动触发（只上传构建产物，不创建 Release）。

> 说明：当前 APK 使用 Flutter 模板的 debug 签名配置发布，可直接侧载安装；正式上架或长期分发时，请在 `android/app/build.gradle.kts` 配置自己的 keystore。macOS 产物为 ad-hoc 签名（未公证），首次打开需右键「打开」或在终端执行 `xattr -dr com.apple.quarantine /Applications/Clash-X.app`。

## 配置与「追加配置」规则

- 每个配置由 **原始配置** 与 **追加配置** 组成；追加配置开启时，在生成运行时 YAML 前合并：
  - `rules+`：追加规则并 **放在原始规则之前**（优先匹配）
  - `proxies+` / `proxy-groups+`：追加到列表末尾
  - 其他以 `+` 结尾的映射 / 列表：合并或追加
  - 普通键（如 `dns`、`tun` 的子项）会递归合并，追加配置优先
- Clash-X 在最终运行时配置里强制写入自己的运行参数：`mixed-port`（默认 7890）、`mode`（界面选择）、`log-level: info`、`tun`（桌面由 TUN 开关控制；Android 注入 VPN fd）。
- 保存原始配置 / 追加配置时会先做 YAML 校验，再通过 `PUT /configs?force=true` 热重载；内核解析失败会回滚并提示具体错误。
- 编辑订阅的原始配置不会自动覆盖「追加配置」，更新订阅时追加配置始终保留。

## 已知限制

- **Web**：由于浏览器 CORS 限制，在 Web 页面直接拉取第三方订阅链接可能失败（原生桌面 / Android 不受影响）；Web 下也不能设置本机系统代理与自动提权 TUN（TUN 开关会尝试调用远端内核的 `PATCH /configs`，权限不足时会提示失败）。
- **Windows / macOS**：我在本机（Linux/WSL）完整跑通了 Linux 桌面版和 Web 版以及 Android 的交叉编译；Windows 和 macOS 的安装包由 GitHub Actions 构建，没有在本机实机点测。TUN 需要管理员权限，Windows 的 Wintun 驱动已内嵌在 sing-tun 依赖中无需额外安装。
- **Linux 系统代理**：使用 GNOME `gsettings`，KDE 等桌面环境暂不自动配置。
- **Linux 原生窗口在 WSLg 下**：需要软件渲染（`LIBGL_ALWAYS_SOFTWARE=1`）；真实桌面环境使用 GPU 渲染即可。
- 暂未实现：开机自启、托盘菜单、规则集可视化编辑、订阅流量统计展示（标签页/流量统计字段后续可扩展）。

## 开发约定

- 不是把 FlClash 源码改个名字：界面、状态管理、内核桥接、配置合并均独立实现。
- 修改界面后请运行 `flutter analyze` 与 `flutter test`。
- 修改 `core/` 后请运行 `go vet ./... && go test ./...`。
