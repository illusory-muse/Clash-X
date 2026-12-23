# Clash-X

基于 [Mihomo](https://github.com/MetaCubeX/mihomo) 的开源代理客户端，支持 Windows、macOS、Linux、Android 和 Web / Docker。

**[下载最新版](https://github.com/myflv/Clash-X/releases/tag/v0.6.3)** · [文档](docs/README.md) · [常见问题](docs/guide/faq.md) · [Web / Docker 部署](docs/guide/web.md)

![Clash-X 桌面端首页](docs/screenshots/v0.2.0/windows-control-light.png)

## 下载

> **Android 官方 v0.6.0 至 v0.6.2 可直接覆盖升级到 v0.6.3。** v0.5.5 及更早版本签名不同，请先备份订阅地址和原始 YAML，再卸载重装。卸载会清空本地数据。请先[核对证书和升级步骤](docs/guide/faq.md#如何安全升级)。

[v0.6.3](docs/releases/v0.6.3.md) 修复 Web / Docker 关闭 TUN 后仍通过代理检测出口 IP 的问题，减少切换节点时的重复检测。请留意[空代理组可能直连的情况](docs/guide/profiles.md#代理组没有节点时会怎样)。

| 平台 | 选择 |
| --- | --- |
| Windows x64 | [下载 ZIP](https://github.com/myflv/Clash-X/releases/download/v0.6.3/Clash-X-0.6.3-windows-amd64.zip) |
| Android 7.0+ | [下载 ARM64 APK](https://github.com/myflv/Clash-X/releases/download/v0.6.3/Clash-X-0.6.3-android-arm64-v8a.apk)（多数手机） |
| Linux 服务器 | [下载 Web 版](https://github.com/myflv/Clash-X/releases/download/v0.6.3/Clash-X-0.6.3-web-linux-amd64.tar.gz)，或 Docker 镜像 `ghcr.io/myflv/clash-x:0.6.3` |

macOS、Linux 桌面及其他 Android 架构请用 [v0.5.1](https://github.com/myflv/Clash-X/releases/tag/v0.5.1)，正式版仍会提供全平台包。

## 快速开始

1. 打开「配置」→「添加」，导入订阅链接或本地 YAML。
2. 在「节点」选择分组和节点，日常保持「规则」模式。
3. 需要接管流量时开启「系统代理」或「虚拟网卡」；Android 点首页电源键并授权 VPN。

桌面端关闭窗口通常隐藏到托盘，完全退出请用托盘菜单。只测速或查看连接时不必开启代理。

[配置指南](docs/guide/profiles.md) · [反馈问题](https://github.com/myflv/Clash-X/issues) · [GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
