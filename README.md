# Clash-X

基于 [Mihomo](https://github.com/MetaCubeX/mihomo) 的开源代理客户端，支持 Windows、macOS、Linux、Android 和 Web / Docker。

**[下载最新版](https://github.com/myflv/Clash-X/releases/tag/v0.7.2)** · [文档](docs/README.md) · [常见问题](docs/guide/faq.md) · [Web / Docker 部署](docs/guide/web.md)

![Clash-X Android 平板首页，使用模拟数据](docs/screenshots/v0.7.2/android-tablet.png)

## 下载

> **Android 官方 v0.6.0 至 v0.7.1 可直接覆盖升级到 v0.7.2。** v0.5.5 及更早版本签名不同，请先备份订阅地址、原始 YAML 和分应用设置，再卸载重装。卸载会清空本地数据。请先[核对证书和升级步骤](docs/guide/faq.md#如何安全升级)。

[v0.7.2 预发布版](docs/releases/v0.7.2.md) 让 Android 平板沿用桌面字号和布局。在「控制 → [分应用代理](docs/screenshots/v0.7.2/android-per-app.png)」中，可按应用名或包名搜索，点按卡片勾选应用。[手机](docs/screenshots/v0.7.0/android-phone.png)继续使用底部导航。[手机浏览器](docs/guide/web.md#手机浏览器)支持双指缩放 Web 控制台。

| 平台 | 选择 |
| --- | --- |
| Windows x64 | [下载 ZIP](https://github.com/myflv/Clash-X/releases/download/v0.7.2/Clash-X-0.7.2-windows-amd64.zip)（未签名） |
| Android 7.0+ | [下载 ARM64 APK](https://github.com/myflv/Clash-X/releases/download/v0.7.2/Clash-X-0.7.2-android-arm64-v8a.apk)（手机和平板通用） |
| Linux 服务器 | [下载 Web 版](https://github.com/myflv/Clash-X/releases/download/v0.7.2/Clash-X-0.7.2-web-linux-amd64.tar.gz)，或 Docker 镜像 `ghcr.io/myflv/clash-x:0.7.2` |

本次预发布未提供 macOS、Linux 桌面及其他 Android 架构的安装包。如有需要，可按[构建指南](docs/development/build.md)从源码构建。

## 快速开始

1. 打开「配置」→「添加」，导入订阅链接或本地 YAML。
2. 在「节点」选择分组和节点，日常保持「规则」模式。请留意[空代理组可能直连的情况](docs/guide/profiles.md#代理组没有节点时会怎样)。
3. 桌面端按需开启「系统代理」或「虚拟网卡」。Android 点首页电源键或「控制」页的 VPN 卡片，首次连接时授权 VPN。

桌面端关闭窗口通常隐藏到托盘，完全退出请用托盘菜单。只测速或查看连接时不必开启代理。

[配置指南](docs/guide/profiles.md) · [反馈问题](https://github.com/myflv/Clash-X/issues) · [GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
