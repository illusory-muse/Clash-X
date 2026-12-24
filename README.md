# Clash-X

基于 [Mihomo](https://github.com/MetaCubeX/mihomo) 的开源代理客户端，支持 Windows、macOS、Linux、Android 和 Web / Docker。

**[下载最新版](https://github.com/myflv/Clash-X/releases/tag/v0.7.5)** · [文档](docs/README.md) · [常见问题](docs/guide/faq.md) · [Web / Docker 部署](docs/guide/web.md)

![Clash-X Android 平板首页，使用模拟数据](docs/screenshots/v0.7.2/android-tablet.png)

## 下载

> **Android 升级前请记录旧名单并断开 VPN。** v0.7.5 默认使用「全部应用」，旧版分应用名单不会迁移。如需限制范围，请在连接 VPN 前重新勾选并保存。官方 v0.6.0 至 v0.7.4 可覆盖安装，v0.5.5 及更早版本须先备份再卸载重装。详见[升级步骤](docs/guide/faq.md#如何安全升级)。

[v0.7.5 预发布版](docs/releases/v0.7.5.md) 为 Android 手机和平板增加了分应用代理「保存」按钮。白名单和黑名单独立记录，切换模式或勾选应用后，点「保存」才会生效。

| 平台 | 选择 |
| --- | --- |
| Windows x64 | [下载 ZIP](https://github.com/myflv/Clash-X/releases/download/v0.7.5/Clash-X-0.7.5-windows-amd64.zip)（未签名） |
| Android 7.0+ | [下载 ARM64 APK](https://github.com/myflv/Clash-X/releases/download/v0.7.5/Clash-X-0.7.5-android-arm64-v8a.apk)（手机和平板通用） |
| Linux 服务器 | [下载 Web 版](https://github.com/myflv/Clash-X/releases/download/v0.7.5/Clash-X-0.7.5-web-linux-amd64.tar.gz)，或 Docker 镜像 `ghcr.io/myflv/clash-x:0.7.5` |

本次预发布未提供 macOS、Linux 桌面及其他 Android 架构的安装包。如有需要，可按[构建指南](docs/development/build.md)从源码构建。

## 快速开始

1. 打开「配置」→「添加」，导入订阅链接或本地 YAML。
2. 在「节点」选择分组和节点，日常保持「规则」模式。请留意[空代理组可能直连的情况](docs/guide/profiles.md#代理组没有节点时会怎样)。
3. 桌面端按需开启「系统代理」或「虚拟网卡」。Android 点首页电源键或「控制」页的 VPN 卡片，首次连接时授权 VPN。

桌面端关闭窗口通常隐藏到托盘，完全退出请用托盘菜单。只测速或查看连接时不必开启代理。

[配置指南](docs/guide/profiles.md) · [反馈问题](https://github.com/myflv/Clash-X/issues) · [GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
