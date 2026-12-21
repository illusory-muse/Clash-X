# Clash-X

Clash-X 是基于 [Mihomo](https://github.com/MetaCubeX/mihomo) 的开源代理客户端。可以在电脑和 Android 手机上管理订阅、切换节点、查看流量，也可以用浏览器管理自己服务器上的内核。

**[下载 v0.3.5 预发布版](https://github.com/myflv/Clash-X/releases/tag/v0.3.5)** · [更新说明](docs/releases/v0.3.5.md) · [常见问题](docs/guide/faq.md) · [Web 部署](docs/guide/web.md)

![桌面端控制页：实时网速、系统代理、虚拟网卡和出站模式](docs/screenshots/v0.2.0/windows-control-light.png)

## 下载哪个文件？

在发布页的 **Assets** 里按文件名末尾选择。客户端不提供订阅或节点，请准备自己的 Mihomo 订阅链接或 YAML 文件。

| 设备 | 选择 | 打开方式 |
| --- | --- | --- |
| Android 7.0 及以上 | 大多数手机选 `android-arm64-v8a.apk` | 安装 APK。旧款 32 位 ARM 设备选 `armeabi-v7a`，x86_64 模拟器选 `x86_64`。 |
| Windows x64 | `windows-amd64.zip` | 完整解压，双击 `clashx.exe`。 |
| macOS · Apple 芯片 | `macos-arm64.dmg` | 打开 DMG，把 Clash-X 拖到「应用程序」。 |
| macOS · Intel | `macos-x64.dmg` | 也可以选择同架构的 ZIP。 |
| Linux x64 桌面 | `linux-amd64.tar.gz`（不带 `web`） | 解压后运行 `./clashx`。 |
| Linux x64 服务器 | `web-linux-amd64.tar.gz` | 解压后只有 `clashx-web`，见 [Web 部署](docs/guide/web.md)。 |
| Linux x64 服务器 · 容器 | `ghcr.io/myflv/clash-x:0.3.5` | 自带 `clashx-web`，需要 Docker，支持 TUN，见 [Web 部署](docs/guide/web.md#docker)。 |

> **从 v0.1 升级**：v0.2 已移除「覆写」，不会迁移旧内容。需要保留的规则，请在升级前整理为完整的本地 YAML。[安装、备份与校验](docs/guide/faq.md)

## 第一次使用

- **导入配置**：打开「配置」，点右上角「添加」（Android 点右下角 **＋**）。在「添加配置」里粘贴订阅链接或选择本地文件，点「导入」。
- **选择节点**：打开「节点」，点分组切换列表。点闪电按钮测速，结果会逐个显示。日常使用保留「规则」模式即可。
- **开启代理**：桌面端可先打开「系统代理」；应用不遵循系统代理时，可改用「虚拟网卡」。Android 点首页电源键，首次使用需同意系统 VPN 请求。只想代理部分应用，可在「工具 → 分应用代理」里选择。

电源键控制是否接管流量。关掉后仍能查看节点和测速。桌面端关闭窗口通常会隐藏到托盘，完全退出请用托盘菜单。

| Android · 节点测速 | Android · 只读预览 |
| :---: | :---: |
| <img src="docs/screenshots/v0.2.0/android-proxies-dark.png" width="260" alt="按分组查看协议和延迟"> | <img src="docs/screenshots/v0.2.0/android-preview-light.png" width="260" alt="预览生成的 YAML"> |

以上为 Flutter 界面渲染示例，使用模拟配置、延迟和流量数据。

## 常用操作

- **配置 → ⋯ → 预览**：查看这份配置按当前设置生成的 YAML，不会切换配置。要修改原文，选「编辑 → 配置文件 → 编辑」。[配置与更新](docs/guide/profiles.md)
- **连接**：按「全部 / 代理 / 直连」筛选，搜索域名、进程或节点。「清空」会断开全部活动连接。
- **日志**：查看最近 800 条信息、警告和错误。Android 的连接和日志都在「工具」里。
- **快捷操作**：桌面和 Web 按 `Ctrl+K`（Mac 用 `⌘K`）可打开命令面板。

[文档与开发指南](docs/README.md) · [反馈问题](https://github.com/myflv/Clash-X/issues) · [GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
