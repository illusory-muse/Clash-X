# Clash-X

基于 [Mihomo](https://github.com/MetaCubeX/mihomo) 的开源代理客户端，支持 Windows、macOS、Linux、Android 和 Web / Docker。

**[下载最新版](https://github.com/myflv/Clash-X/releases/tag/v0.3.10)** · [文档](docs/README.md) · [常见问题](docs/guide/faq.md) · [Web / Docker 部署](docs/guide/web.md)

![Clash-X 桌面端首页](docs/screenshots/v0.2.0/windows-control-light.png)

## 下载

| 平台 | 选择 |
| --- | --- |
| Windows x64 | `windows-amd64.zip` |
| Android 7.0+ | `android-arm64-v8a.apk`（多数手机）；旧设备 `armeabi-v7a`，模拟器 `x86_64` |
| macOS | Apple 芯片 `macos-arm64.dmg`；Intel `macos-x64.dmg` |
| Linux 桌面 | `linux-amd64.tar.gz` |
| Linux 服务器 | `web-linux-amd64.tar.gz`，或 Docker 镜像 `ghcr.io/myflv/clash-x:0.3.10` |

## 快速开始

1. 打开「配置」→「添加」，导入订阅链接或本地 YAML。
2. 在「节点」选择分组和节点，日常保持「规则」模式。
3. 需要接管流量时开启「系统代理」或「虚拟网卡」；Android 点首页电源键并授权 VPN。

桌面端关闭窗口通常隐藏到托盘，完全退出请用托盘菜单。只测速或查看连接时不必开启代理。

[配置指南](docs/guide/profiles.md) · [反馈问题](https://github.com/myflv/Clash-X/issues) · [GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
