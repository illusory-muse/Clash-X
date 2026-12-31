# 构建与测试

[文档首页](../README.md) · [平台注意事项](platforms.md) · [发布流程](release.md)

发布使用 Flutter **3.35.7**（Dart 3.9.2）、Go **1.26.x**（模块最低版本见 [`go.mod`](../../core/go.mod)）和仓库锁文件。发行附件 `*-source.tar.gz` 包含 `core/vendor`；使用 GitHub 自动生成的源码归档时，Go 按 `go.mod`/`go.sum` 下载依赖。

Linux ARM64 的 Flutter 预打包 SDK 只有 x64，可先用源码启动工具链：

```bash
sdk="$HOME/flutter-3.35.7"
git clone --depth 1 --branch 3.35.7 https://github.com/flutter/flutter.git "$sdk"
test "$(git -C "$sdk" rev-parse HEAD)" = adc901062556672b4138e18a4dc62a4be8f4b3c2 || exit 1
export PATH="$sdk/bin:$PATH"
flutter precache --linux
```

检查工具链并解析依赖：

```bash
flutter doctor -v
flutter pub get --enforce-lockfile
```

锁文件与 Flutter 内置依赖不匹配时先核对 SDK，不要直接升级依赖。脚本使用 Bash 和 Python 3.11+；Web 在临时目录准备嵌入资源。[候选构建](../../.github/workflows/build.yml)默认选 `stable`，可选 `prerelease`，两个渠道构建相同的[全平台文件集](release.md)。

## Linux 桌面

Ubuntu 22.04 x64 / ARM64 原生构建；Flutter 目录名使用 `x64`，Go 与发行文件使用 `amd64`，ARM64 均用 `arm64`。本地调试：

```bash
sudo apt-get update
sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libayatana-appindicator3-dev
bash scripts/build_core.sh desktop linux "$(go env GOHOSTARCH)" core/bin/clashx-core
flutter run -d linux --no-pub
```

正式包从安装位置查找内核；调试可用 `CLASHX_CORE_BIN` 指定构建产物。构建发行目录：

```bash
arch=$(go env GOHOSTARCH)
flutter_arch=${arch/amd64/x64}
flutter build linux --release --no-pub --target-platform="linux-$flutter_arch"
stage="build/linux/$flutter_arch/release/bundle"
bash scripts/build_core.sh desktop linux "$arch" "$stage/clashx-core"
cp -R LICENSE THIRD_PARTY_NOTICES.md licenses "$stage/"
```

CI 检查主程序、内核和共享库的 ELF 架构、动态依赖，并用随包内核运行连接、系统代理和托盘测试。

### 回归与竞态测试

Ubuntu 24.04 x64 的 `source` 任务执行完整回归和源码打包（需要 C 编译器和真实内核）：

```bash
python3 -I -B scripts/test_release.py
bash scripts/test_android_runtime.sh
(cd core && go mod verify && go vet ./...)
bash scripts/build_core.sh test
bash scripts/build_core.sh test-android
flutter analyze --no-pub
CLASHX_CORE_BIN="$PWD/core/bin/clashx-core" flutter test --no-pub --concurrency=2
```

`test` 运行默认与 `with_gvisor` 两组测试并检测竞态；`test-android` 覆盖 CMFA 配置、套接字保护、DNS 去重和切网；`test_android_runtime.sh` 在 JVM 上验证 Android 配置事务与恢复预算（CI 使用 JDK 21、Kotlin 2.1.0）。

`bash scripts/build_core.sh test-race` 对三组配置执行完整竞态检测。原版 Mihomo v1.19.36 已复现的日志、认证和入站访问列表竞态由 [`check_race_reports.py`](../../scripts/check_race_reports.py) 保留为警告；其他失败会阻止发布，升级内核后需重新核对。

## Windows x64

需要 Flutter、Go、Git Bash 和 Visual Studio 2022「使用 C++ 的桌面开发」工作负载（MSVC、Windows SDK、CMake），并启用符号链接支持：

```bash
flutter build windows --release --no-pub
stage=build/windows/x64/runner/Release
bash scripts/build_core.sh desktop windows amd64 "$stage/clashx-core.exe"
CLASHX_CORE_BIN="$(cygpath -aw "$stage/clashx-core.exe")" flutter test --no-pub test/windows_core_process_test.dart
```

从 `Release` 目录运行 `clashx.exe`。原生测试检查中文/空格路径、启动、鉴权、退出与错误配置，不批准 UAC。

## macOS Intel / Apple Silicon

最低 macOS 12，使用 Xcode、CocoaPods 与对应架构 Flutter 工具链（CI 使用 `macos-15-intel`、`macos-26`）：

```bash
cpu=$(uname -m)
case "$cpu" in x86_64) arch=amd64 ;; arm64) arch=arm64 ;; *) exit 1 ;; esac
FLUTTER_XCODE_ARCHS="$cpu" flutter build macos --release --no-pub
app=build/macos/Build/Products/Release/Clash-X.app
bash scripts/build_core.sh desktop darwin "$arch" "$app/Contents/MacOS/clashx-core"
lipo "$app/Contents/MacOS/Clash-X" -verify_arch "$cpu"
lipo "$app/Contents/MacOS/clashx-core" -verify_arch "$cpu"
lipo "$app/Contents/Frameworks/App.framework/App" -verify_arch "$cpu"
lipo "$app/Contents/Frameworks/FlutterMacOS.framework/FlutterMacOS" -verify_arch "$cpu"
cp -R LICENSE THIRD_PARTY_NOTICES.md licenses "$app/Contents/Resources/"
codesign --force --sign - "$app/Contents/MacOS/clashx-core"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
```

CI 从签名后的应用生成 ZIP，再制作并挂载检查 DMG。应用使用 ad-hoc 签名，未使用 Apple Developer ID 或公证；签名后修改内容会破坏签名。

## Android ARM64（Android 7.0+，API 24）

CI 使用 Ubuntu 24.04 x64、JDK 21 和 Android SDK，Go 交叉编译与 Gradle 使用不同 NDK：

```bash
"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --install \
  'ndk;27.1.12297006' 'ndk;27.0.12077973' 'build-tools;36.0.0'
bash scripts/build_core.sh android "$ANDROID_HOME/ndk/27.1.12297006"
flutter build apk --release --split-per-abi --target-platform=android-arm64 --no-pub
```

保留 `--split-per-abi`（`versionCode` 为构建号加 2000）。[`build_core.sh`](../../scripts/build_core.sh) 生成 `android/app/src/main/jniLibs/arm64-v8a/libclashx_core.so`；修改 Go/JNI 后重新生成。`build/app/outputs/flutter-apk/` 下的 APK 未签名，分发请使用自己的证书，见[发布流程](release.md)。

Android 故障注入只用于专用模拟器（AVD 名称以 `CXCheck` 开头、测试证书安装、启用测试 VPN）：

```bash
python3 -I scripts/verify_android_runtime.py --serial emulator-5584 --avd CXCheck --port 7890 --crash-test-process ui
```

## Web 单文件（Linux amd64 / arm64）

在 Linux x64 主机生成两个归档，各包含一个 `clashx-web`。验证工具使用 Python 3.11+，x64 上用 QEMU 运行 ARM64：

```bash
sudo apt-get install -y qemu-user
flutter build web --release --no-pub --no-web-resources-cdn --pwa-strategy=none
bash scripts/package_web.sh
version=$(awk '/^version:/{print $2}' pubspec.yaml)
prefix="dist/Clash-X-${version%+*}-web-linux"
python3 -I scripts/verify_web.py "$prefix-amd64.tar.gz" build/web
python3 -I scripts/verify_web.py "$prefix-arm64.tar.gz" build/web --arch arm64 --emulator qemu-aarch64
```

只需可执行文件时用 `bash scripts/build_core.sh web build/web core/bin/clashx-web arm64`。脚本把静态构建复制到临时 Go 模块，将 `assets/fonts/web/` 字体写入字体清单，再用 `with_gvisor cx_web` 和 `go:embed` 编译。打包脚本检查 `viewport.js` 与 `console.html`，请勿沿用旧的 `build/web` 目录。实际部署见 [Web 指南](../guide/web.md)。

### Docker 镜像

[`Dockerfile`](../../Dockerfile) 将已验证的 `clashx-web` 封装到固定摘要的 `alpine:3.22`，包含 CA 证书、时区数据和许可证，数据目录 `/data`，默认 `root` 运行以便 `cap_add: NET_ADMIN` 与 `/dev/net/tun` 启用 TUN。构建示例：

```bash
arch=$(go env GOHOSTARCH)
version=$(awk '/^version:/{print $2}' pubspec.yaml)
version=${version%+*}
context="$(mktemp -d)"
tar -xzf "dist/Clash-X-$version-web-linux-$arch.tar.gz" -C "$context"
cp Dockerfile LICENSE THIRD_PARTY_NOTICES.md "$context/"
cp -R licenses "$context/"
docker buildx build --load --platform "linux/$arch" -t "clash-x:$version-$arch" "$context"
```

[发布工作流](../../.github/workflows/publish.yml)分别构建并启动 `linux/amd64`、`linux/arm64` 镜像，检查首页、UID 0、许可证和 `/data/config.yaml`，再合并到 `ghcr.io/myflv/clash-x:X.Y.Z` 和 `:latest`。

## 图标和分发文件

[`assets/icon/clash-x-logo.svg`](../../assets/icon/clash-x-logo.svg) 是图标源文件；安装 `rsvg-convert` 和 ImageMagick 的 `convert` 后运行 `python3 -I scripts/generate_icons.py`。分发时保留 [LICENSE](../../LICENSE)、[第三方声明](../../THIRD_PARTY_NOTICES.md) 和 [`licenses/`](../../licenses/)。
