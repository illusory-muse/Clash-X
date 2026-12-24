# Clash-X

开源代理客户端，支持 Windows、macOS、Linux、Android 和 Web / Docker。本 fork 跟随上游 [myflv/Clash-X](https://github.com/myflv/Clash-X)，仅把内核换成 [concord](https://github.com/concord-net/concord)（Rust，固定 v0.1.1+3），差异见 [docs/upstream-divergence.md](docs/upstream-divergence.md)。

**[上游下载](https://github.com/myflv/Clash-X/releases/tag/v0.7.9)** · [文档](docs/README.md) · [常见问题](docs/guide/faq.md) · [Web / Docker 部署](docs/guide/web.md)

![Clash-X Android 平板首页，使用模拟数据](docs/screenshots/v0.7.2/android-tablet.png)

## 下载

> **Android 升级前请先断开 VPN。** 官方 v0.6.0 至 v0.7.8 可覆盖安装。v0.7.5 至 v0.7.8 已保存的两份分应用名单会保留。使用 v0.7.4 或更早版本的用户请先记录旧名单，升级后重新勾选并保存。v0.5.5 及更早版本须先备份再卸载重装。详见[升级步骤](docs/guide/faq.md#如何安全升级)。

[v0.7.9 预发布版](docs/releases/v0.7.9.md) 修复 Android 键盘弹出时日志内容上移的问题。编辑订阅时，即使没改内容，点击「保存」也会重新获取订阅，成功后刷新更新时间。

| 平台 | 选择 |
| --- | --- |
| Windows x64 | [下载 ZIP](https://github.com/myflv/Clash-X/releases/download/v0.7.9/Clash-X-0.7.9-windows-amd64.zip)（未签名） |
| Android 7.0+ | [下载 ARM64 APK](https://github.com/myflv/Clash-X/releases/download/v0.7.9/Clash-X-0.7.9-android-arm64-v8a.apk)（手机和平板通用） |
| Linux 服务器 | [下载 Web 版](https://github.com/myflv/Clash-X/releases/download/v0.7.9/Clash-X-0.7.9-web-linux-amd64.tar.gz)，或 Docker 镜像 `ghcr.io/myflv/clash-x:0.7.9` |

本次预发布未提供 macOS、Linux 桌面及其他 Android 架构的安装包。如有需要，可按[构建指南](docs/development/build.md)从源码构建。

## 快速开始

1. 打开「配置」→「添加」，导入订阅链接或本地 YAML。
2. 在「节点」选择分组和节点，日常保持「规则」模式。请留意[空代理组可能直连的情况](docs/guide/profiles.md#代理组没有节点时会怎样)。
3. 桌面端按需开启「系统代理」或「虚拟网卡」。Android 点首页电源键或「控制」页的 VPN 卡片，首次连接时授权 VPN。

桌面端关闭窗口通常隐藏到托盘，完全退出请用托盘菜单。只测速或查看连接时不必开启代理。

[配置指南](docs/guide/profiles.md) · [反馈问题](https://github.com/myflv/Clash-X/issues) · [GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
