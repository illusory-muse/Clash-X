# Clash-X

开源代理客户端，支持 Windows、macOS、Linux、Android 和 Web / Docker。本 fork 跟随上游 [myflv/Clash-X](https://github.com/myflv/Clash-X)，仅把内核换成 [concord](https://github.com/concord-net/concord)（Rust，固定 rev 7372071），差异见 [docs/upstream-divergence.md](docs/upstream-divergence.md)。

**[下载最新版](https://github.com/myflv/Clash-X/releases/latest)** · [文档](docs/README.md) · [常见问题](docs/guide/faq.md) · [Web / Docker 部署](docs/guide/web.md)

## 下载

当前版本 [v0.8.16](docs/releases/v0.8.16.md) 提供以下安装包：

| 平台 | 下载 |
| --- | --- |
| macOS 12+ · Apple Silicon | [DMG](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-macos-arm64.dmg) · [ZIP](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-macos-arm64.zip) |
| macOS 12+ · Intel | [DMG](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-macos-x64.dmg) · [ZIP](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-macos-x64.zip) |
| Linux 桌面 | [x64](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-linux-amd64.tar.gz) · [ARM64](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-linux-arm64.tar.gz) |
| Windows x64 | [ZIP](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-windows-amd64.zip) |
| Android 7.0+ 手机和平板 | [ARM64 APK](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-android-arm64-v8a.apk) |
| Web · Linux 服务器和 NAS | [x64](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-web-linux-amd64.tar.gz) · [ARM64](https://github.com/myflv/Clash-X/releases/download/v0.8.16/Clash-X-0.8.16-web-linux-arm64.tar.gz) |
| Docker · Linux x64 / ARM64 | `ghcr.io/myflv/clash-x:0.8.16` |

macOS 应用使用临时签名，未经 Apple 公证；Windows 应用未签名。安装前请核对 [SHA256SUMS.txt](https://github.com/myflv/Clash-X/releases/download/v0.8.16/SHA256SUMS.txt)。

## 快速开始

1. 打开「配置」→「添加」，导入订阅链接或本地 YAML。
2. 在「节点」选择分组和节点，日常保持「规则」模式。请留意[空代理组可能直连的情况](docs/guide/profiles.md#代理组没有节点时会怎样)。
3. 桌面端按需开启「系统代理」或「虚拟网卡」。Android 点首页电源键或「控制」页的 VPN 卡片，首次连接时授权 VPN。

桌面端关闭窗口通常隐藏到托盘，完全退出请用托盘菜单。只测速或查看连接时不必开启代理。

[配置指南](docs/guide/profiles.md) · [反馈问题](https://github.com/myflv/Clash-X/issues) · [GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
