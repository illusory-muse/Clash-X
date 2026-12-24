# 构建与测试

[文档首页](../README.md) · [平台注意事项](platforms.md) · [发布流程](release.md)

下面的命令从项目根目录执行。发布使用 Flutter **3.35.7**（Dart 3.9.2）、Go **1.26.x**（模块最低版本见 [`go.mod`](../../core/go.mod)）以及提交的锁文件。Go 依赖由 `go.mod` / `go.sum` 固定，发行附件 `*-source.tar.gz` 还包含 `core/vendor`；GitHub 自动生成的源码归档不含该目录。Flutter、Android 和系统构建依赖需要单独安装。

```bash
flutter doctor -v
flutter pub get --enforce-lockfile
```

若锁文件与 Flutter 内置依赖不匹配，先核对 SDK，不要在发布构建中直接升级依赖。下列脚本使用 Bash 和 Python 3.11+。所有平台直接使用 `go.mod` 锁定的原版 Mihomo 或发行源码包中的 `vendor`。Web 在临时目录准备嵌入资源。可用 `go version -m <内核文件>` 检查模块版本。候选构建默认选 `prerelease`（Android ARM64、Windows x64、Web 和源码），只有显式选 `stable` 才打全平台包。两者的验证要求相同，见[发布流程](release.md)和 [`build.yml`](../../.github/workflows/build.yml)。

## Linux 桌面与回归测试

两个渠道都在 Ubuntu 24.04 上单独执行回归测试和源码打包。测试使用临时 Linux 内核，不依赖 Linux 桌面包。只有正式版在 Ubuntu 22.04 x64 构建 Linux 桌面。要在本地运行桌面端，安装 Flutter 和 Go 后准备 GTK、托盘依赖和编译工具：

```bash
sudo apt-get update
sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libayatana-appindicator3-dev
bash scripts/build_core.sh desktop linux amd64 core/bin/clashx-core
flutter run -d linux --no-pub
```

正式包只从安装位置查找内核；调试和测试可用 `CLASHX_CORE_BIN` 指定构建产物，或从项目根目录使用 `core/bin`。调试前退出旧版，避免只唤起单实例窗口。回归测试需要可用的 C 编译器和真实内核，否则部分集成测试将跳过。

```bash
python3 -I -B scripts/test_release.py
bash scripts/test_android_runtime.sh
(cd core && go mod verify && go vet ./...)
bash scripts/build_core.sh test
bash scripts/build_core.sh test-android
flutter analyze --no-pub
CLASHX_CORE_BIN="$PWD/core/bin/clashx-core" flutter test --no-pub --concurrency=2
flutter build linux --release --no-pub
install -m 755 core/bin/clashx-core build/linux/x64/release/bundle/clashx-core
```

[`test_android_runtime.sh`](../../scripts/test_android_runtime.sh) 在普通 JVM 上验证 Android 配置事务、调用超时、策略持久化和自动恢复预算。CI 使用 JDK 21 和 Kotlin 2.1.0，并在解压编译器前校验 SHA-256。设备上的授权、隧道、通知和进程回收仍需另测。

`test` 运行默认和 `with_gvisor` 两组完整功能测试，并对宿主包、手动选择、控制器快照和测速执行竞态检测。关键的引擎场景分进程运行，避免上个测试的代理回收与下个测试的初始化交叠。`test-android` 在 Linux 主机测试 `cmfa` 配置、套接字保护回调、DNS 地址去重和切网时的连接保持。它不覆盖 Android 系统服务和真实 TUN。

`bash scripts/build_core.sh test-race` 对默认、`with_gvisor` 和 Android 主机配置执行完整竞态检测，检测到冲突时返回非零。原版 v1.19.35 在配置热重载期间可能报告认证、入站访问列表读写冲突，跨会话测试还可能报告代理回收日志与日志等级更新冲突。独立复现日志问题可在 `core/` 运行 `go test -race -tags upstream_diagnostics -run '^TestRuntimeConcurrentLogLevel$' ./internal/cxcore`。

发布流程中的 `test-race-ci` 运行相同的三组测试，保留完整失败日志。[检查脚本](../../scripts/check_race_reports.py)只把上述 v1.19.35 已复现的读写函数对列为警告。出现新竞态、其他测试失败或无法识别的报告会阻止构建。升级内核后要重新核对报告。前面的 `test` 和 `test-android` 不使用该例外。

完整应用在 `build/linux/x64/release/bundle/`。保留 `data/` 和 `lib/`，不要只复制启动程序。

## Windows x64

使用 Windows 上的 Flutter、Go、Git Bash 和 Visual Studio 2022「使用 C++ 的桌面开发」工作负载（含 MSVC、Windows SDK、CMake）。Flutter 插件需要符号链接支持。以下命令在 Git Bash 执行：

```bash
flutter build windows --release --no-pub
stage=build/windows/x64/runner/Release
bash scripts/build_core.sh desktop windows amd64 "$stage/clashx-core.exe"
CLASHX_CORE_BIN="$(cygpath -aw "$stage/clashx-core.exe")" flutter test --no-pub test/windows_core_process_test.dart
```

从 `Release` 目录运行 `clashx.exe`。原生测试检查中文和空格路径、启动、鉴权、退出与错误配置，不会批准 UAC 或修改系统代理。

## macOS Intel / Apple Silicon

使用 Xcode、CocoaPods 和对应架构的 Flutter 工具链。CI 分别在 `macos-15-intel`、`macos-15` 打包。在原生架构终端中执行：

```bash
flutter build macos --release --no-pub
app=build/macos/Build/Products/Release/Clash-X.app
case "$(uname -m)" in x86_64) arch=amd64 ;; arm64) arch=arm64 ;; *) exit 1 ;; esac
bash scripts/build_core.sh desktop darwin "$arch" "$app/Contents/MacOS/clashx-core"
lipo "$app/Contents/MacOS/Clash-X" -verify_arch "$(uname -m)"
lipo "$app/Contents/MacOS/clashx-core" -verify_arch "$(uname -m)"
cp -R LICENSE THIRD_PARTY_NOTICES.md licenses "$app/Contents/Resources/"
codesign --force --sign - "$app/Contents/MacOS/clashx-core"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
```

这是 ad-hoc 签名，不是 Apple Developer ID 签名或公证。在签名后再修改应用内容会破坏签名。

## Android 7.0+（API 24）

CI 使用 Ubuntu 24.04 x64、JDK 21 和 Android SDK。Go 交叉编译与 Gradle 分别使用不同 NDK。先配置 `ANDROID_HOME`、接受 SDK 许可，再执行：

```bash
"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --install \
  'ndk;27.1.12297006' 'ndk;27.0.12077973' 'build-tools;36.0.0'
```

预发布版只构建 ARM64 手机和平板通用包。**保留 `--split-per-abi`**，确保 `arm64-v8a` 的 `versionCode` 仍为构建号加 2000：

```bash
bash scripts/build_core.sh android "$ANDROID_HOME/ndk/27.1.12297006" prerelease
flutter build apk --release --split-per-abi --target-platform=android-arm64 --no-pub
```

正式版构建全部三个 ABI（`arm64-v8a`、`armeabi-v7a`、`x86_64`）：

```bash
bash scripts/build_core.sh android "$ANDROID_HOME/ndk/27.1.12297006" stable
flutter build apk --release --split-per-abi --target-platform=android-arm,android-arm64,android-x64 --no-pub
```

[`build_core.sh`](../../scripts/build_core.sh) 编译[Android 桥接层](../../core/cmd/clashx-mobile/)，输出到 `android/app/src/main/jniLibs/<ABI>/libclashx_core.so`。第三个参数必须明确指定 `prerelease` 或 `stable`。修改 Go、JNI 或依赖后需要重新生成；切换渠道时使用干净的构建和 JNI 输出目录，不要混入旧包。

`build/app/outputs/flutter-apk/` 下的发布 APK **未签名**。调试可用 `flutter run -d <设备ID> --no-pub`；测试设备不要和使用不同证书的正式安装共用包名及数据。需要分发时请使用自己的证书，见[发布流程](release.md)。

### Android 故障注入（仅限专用模拟器）

用测试证书安装到名称以 `CXCheck` 开头的独立 AVD，启用测试 VPN，选择 `MATCH,DIRECT` 且不需要认证的配置。脚本只访问模拟器回环地址，**会主动让指定的测试进程崩溃**。测试 `ui` 时打开界面，测试 `engine` 和 `vpn` 前先划掉最近任务；每次确认设备序列号、AVD 名和混合端口。不要用于日常设备。

```bash
python3 -I scripts/verify_android_runtime.py --serial emulator-5584 --avd CXCheck --port 7890 --crash-test-process ui
```

`ui` 要求原连接继续收发；`engine` 要求同一 VPN 网络上重新建立 SOCKS 连接；`vpn` 允许系统重建网络但必须在 30 秒内恢复转发。另验系统撤权、主动关闭、长时待机和离线恢复，见[平台注意事项](platforms.md)。

## Web 单文件（Linux amd64）

在干净的构建目录中生成页面，避免夹带无关文件。以下命令在 Linux x64 上构建并运行完整验证，使用 Python 3.11+：

```bash
flutter build web --release --no-pub --no-web-resources-cdn --pwa-strategy=none
bash scripts/package_web.sh
python3 -I scripts/verify_web.py dist/Clash-X-0.7.4-web-linux-amd64.tar.gz build/web
```

只需要可执行文件时，第二条命令可换成 `bash scripts/build_core.sh web build/web core/bin/clashx-web`。脚本将静态构建复制到临时 Go 模块，使用 Python 3 将 [`assets/fonts/web/`](../../assets/fonts/web/) 中的 Roboto 和 Droid Sans Fallback 写入这份副本的字体清单，再用 `with_gvisor cx_web` 和 `go:embed` 编译。这样中文界面不依赖字体 CDN，也不增加桌面和手机端的字体负担。桌面内核不包含 Web 资源，直接跑 `flutter run -d web-server` 也不会提供同源 API。

从 v0.7.2 起，打包脚本还会检查 `viewport.js` 和 `console.html`。这两个文件与 `index.html` 共同提供[手机浏览器缩放](../guide/web.md#手机浏览器)，请勿沿用旧版的 `build/web` 目录。

验证脚本只用于自己的构建：从压缩包取出唯一的程序，在空工作目录和临时数据目录启动它，核对嵌入文件、登录、鉴权、API 和 WebSocket。实际部署见 [Web 指南](../guide/web.md)。

修改 Web 布局或缩放时，可在装有 Python Playwright 和 Chromium 的环境中给上面的验证命令追加 `--browser`。它会模拟 400 × 701 的 3 倍屏，在竖屏、横屏、再转回竖屏时检查 1024 CSS 像素的桌面布局、画布覆盖范围和实际像素数。部分手机浏览器会裁掉超过 4096 像素的画布顶部，即使页面本身没有滚动。

### Docker 镜像

根目录的 [`Dockerfile`](../../Dockerfile) 只封装已验证的 `clashx-web` 发布程序，不在镜像构建中重新编译 Flutter/Go。基础镜像固定为 `alpine:3.22` 的多架构索引摘要和 `linux/amd64`，运行时安装 CA 证书、时区数据，包含许可证。镜像默认直接以 `root` 运行，使 Compose 的 `cap_add: NET_ADMIN` 与 `/dev/net/tun` 可以启用 TUN；数据目录 `/data`。构建上下文需要把提取出的 `clashx-web` 与仓库中的许可证、Dockerfile 放在一起：

```bash
context="$(mktemp -d)"
tar -xzf dist/Clash-X-0.7.4-web-linux-amd64.tar.gz -C "$context"
cp Dockerfile LICENSE THIRD_PARTY_NOTICES.md "$context/"
cp -R licenses "$context/"
docker build --platform linux/amd64 -t clash-x:0.7.4 "$context"
```

两个渠道的发布工作流都会从已核验的 Web 候选包取出程序，使用相同 Dockerfile 构建，先以临时数据目录启动镜像、用健康检查请求确认首页并核对 UID 0 与 `/data/config.yaml`，再推送 `ghcr.io/myflv/clash-x:X.Y.Z` 与 `:latest`。镜像内不写入 `CLASHX_SECRET`、订阅、用户配置或签名材料。运行与持久化见 [Web 指南](../guide/web.md#docker)。

## 图标和分发文件

[`assets/icon/clash-x-logo.svg`](../../assets/icon/clash-x-logo.svg) 是图标源文件。安装 `rsvg-convert` 和 ImageMagick 的 `convert` 后执行 `python3 -I scripts/generate_icons.py`，检查各平台图标及托盘资源的差异。对外分发时保留 [LICENSE](../../LICENSE)、[第三方声明](../../THIRD_PARTY_NOTICES.md) 和 [`licenses/`](../../licenses/)；Android 和 Web 通过 Flutter assets 随包携带这些文件。
