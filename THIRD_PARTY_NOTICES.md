# Third-party notices / 第三方声明

Clash-X 的原创代码采用 GNU GPL 3.0（见 `LICENSE`）。各第三方组件、数据、图标、字体的著作权与许可归各自权利人所有。应用及内核均按现状提供，不提供任何担保。

## 源码与构建

[项目源码](https://github.com/myflv/Clash-X) · [构建说明](https://github.com/myflv/Clash-X/blob/main/docs/development/build.md) · [各版本下载与对应源码](https://github.com/myflv/Clash-X/releases)。请选取与二进制包版本相符的 `vX.Y.Z` 标签。`source` 压缩包附带 Go 模块依赖源码；应用的版本、依赖和构建流程分别见 `pubspec.yaml`、`pubspec.lock`、`core/go.mod`、`core/go.sum`、`scripts/` 和 `.github/workflows/`。发行签名私钥不属于源码，自行构建时请使用自己的密钥。

## 内核与数据

- [MetaCubeX/Mihomo v1.19.35](https://github.com/MetaCubeX/mihomo/tree/v1.19.35)：[GNU GPL v3](https://github.com/MetaCubeX/mihomo/blob/v1.19.35/LICENSE)。Clash-X 独立实现控制器生命周期及平台桥接。Clash-X contributors 的构建补丁：`scripts/mihomo-android.patch`（2026-12-20 至 21 日）调整 Android VPN 套接字保护和系统 DNS 同步；`scripts/mihomo-runtime.patch`（2026-12-22 至 23 日）同步入站过滤、认证、监听器关闭、日志等级和代理组节点选择的并发读写，并修正多端口监听失败后的资源清理。对应源码包包含原始文件和修改补丁。
- Go 运行库的许可见 `licenses/Go-BSD.txt`。Go 模块的版本、许可及通知汇总见 `licenses/Go-dependencies.txt` 和 `licenses/MetaCubeX-chacha.txt`。go-lzo 的 GPL-2.0-or-later 说明见[上游澄清](https://github.com/rasky/go-lzo/commit/ad21c35a111113348567708a4db74f998be1a4c3)。
- `GeoSite.dat` 与 `geoip.metadb` 是 [MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat) 的内置快照，原样分发，不代表最新数据。上游采用 GPL-3.0，并列有[各列表的数据来源](https://github.com/MetaCubeX/meta-rules-dat#致谢)和[构建方法](https://github.com/MetaCubeX/meta-rules-dat/blob/d5c07fe6e90ce163e73b52e74e03965cf03b9f3a/.github/workflows/run.yml)。域名列表含 [v2fly/domain-list-community](https://github.com/v2fly/domain-list-community) 的数据（MIT，见 `licenses/domain-list-community-MIT.txt`）。
- [Loyalsoldier/geoip](https://github.com/Loyalsoldier/geoip) 的数据由上游转换为 Meta 数据库格式。上游列明 CC BY-SA 4.0 及 GPL-3.0，许可见 `licenses/GeoIP-CC-BY-SA-4.0.txt` 和 `LICENSE`。This product includes GeoLite2 data created by MaxMind, available from [MaxMind](https://www.maxmind.com).

## 界面与字体

- [Flutter](https://github.com/flutter/flutter)、Dart 及应用插件的许可由 Flutter 汇总，在应用的 `flutter_assets/NOTICES.Z` 或 Web 的 `assets/NOTICES` 中随包提供。
- [Inter](https://github.com/rsms/inter)，Copyright (c) 2016 The Inter Project Authors（SIL OFL 1.1，见 `licenses/Inter-OFL.txt`）。
- [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono)，Copyright 2020 The JetBrains Mono Project Authors（SIL OFL 1.1，见 `licenses/JetBrainsMono-OFL.txt`）。
- Web 版随附未经修改的 Roboto Regular（Copyright 2011 Google Inc. All Rights Reserved.，来自 Flutter SDK `material_fonts`）和 Droid Sans Fallback Full（Digitized data copyright Google Corporation © 2006；Copyright © 2006–2010 Google Corp.；Droid is a trademark of Google Corp.，来自 `fonts-droid-fallback`）。两者均采用 Apache License 2.0，见 `licenses/Apache-2.0.txt`。
- [Lucide](https://lucide.dev/) 及源自 Feather 的图标（ISC / MIT，见 `licenses/Lucide.txt`）；`lucide_icons_flutter` 封装见 Flutter 的许可清单。
- [Material Design Icons](https://github.com/google/material-design-icons)，Google；随 Flutter SDK 分发的图标字体在打包时按使用情况裁剪，许可见 `licenses/MaterialIcons-CC-BY-4.0.txt`。
