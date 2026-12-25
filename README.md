# Clash-X

开源代理客户端，支持 Windows、macOS、Linux、Android 和 Web / Docker。本 fork 跟随上游 [myflv/Clash-X](https://github.com/myflv/Clash-X)，仅把内核换成 [concord](https://github.com/concord-net/concord)（Rust，固定 rev 7305c41），差异见 [docs/upstream-divergence.md](docs/upstream-divergence.md)。

**[上游下载](https://github.com/myflv/Clash-X/releases/tag/v0.8.0)** · [文档](docs/README.md) · [常见问题](docs/guide/faq.md) · [Web / Docker 部署](docs/guide/web.md)

![Clash-X Android 平板首页，使用模拟数据](docs/screenshots/v0.7.2/android-tablet.png)

## 下载

> **Android 升级前请先断开 VPN。** 官方 v0.6.0 至 v0.7.9 可覆盖安装。v0.7.5 至 v0.7.9 已保存的两份分应用名单会保留。使用 v0.7.4 或更早版本的用户请先记录旧名单，升级后重新勾选并保存。v0.5.5 及更早版本须先备份再卸载重装。详见[升级步骤](docs/guide/faq.md#如何安全升级)。

[v0.8.0 正式版](docs/releases/v0.8.0.md) 提供五个平台的安装包。配置弹窗中的「编辑」直接打开已保存的 YAML，未保存的名称、地址和上传文件不会带入编辑页。

| 平台 | 下载 |
| --- | --- |
| macOS 12+ · Apple Silicon | [DMG](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-macos-arm64.dmg) · [ZIP](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-macos-arm64.zip) |
| macOS 12+ · Intel | [DMG](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-macos-x64.dmg) · [ZIP](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-macos-x64.zip) |
| Linux 桌面 | [x64](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-linux-amd64.tar.gz) · [ARM64](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-linux-arm64.tar.gz) |
| Windows x64 | [ZIP](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-windows-amd64.zip) |
| Android 7.0+ 手机和平板 | [ARM64 APK](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-android-arm64-v8a.apk) |
| Web · Linux 服务器和 NAS | [x64](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-web-linux-amd64.tar.gz) · [ARM64](https://github.com/myflv/Clash-X/releases/download/v0.8.0/Clash-X-0.8.0-web-linux-arm64.tar.gz) |
| Docker · Linux x64 / ARM64 | `ghcr.io/myflv/clash-x:0.8.0` |

macOS 应用使用临时签名，未经 Apple 公证。Windows 应用未签名。安装前请核对 [SHA256SUMS.txt](https://github.com/myflv/Clash-X/releases/download/v0.8.0/SHA256SUMS.txt)。

## 快速开始

1. 打开「配置」→「添加」，导入订阅链接或本地 YAML。
2. 在「节点」选择分组和节点，日常保持「规则」模式。请留意[空代理组可能直连的情况](docs/guide/profiles.md#代理组没有节点时会怎样)。
3. 桌面端按需开启「系统代理」或「虚拟网卡」。Android 点首页电源键或「控制」页的 VPN 卡片，首次连接时授权 VPN。

桌面端关闭窗口通常隐藏到托盘，完全退出请用托盘菜单。只测速或查看连接时不必开启代理。

[配置指南](docs/guide/profiles.md) · [反馈问题](https://github.com/myflv/Clash-X/issues) · [GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
