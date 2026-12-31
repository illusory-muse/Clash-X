# Clash-X 文档

[返回项目首页](../README.md) · [下载发行包](https://github.com/myflv/Clash-X/releases)

Clash-X 文档涵盖安装、配置、部署和开发维护。当前版本为 [v0.8.16](releases/v0.8.16.md)。

## 使用指南

- [配置与更新](guide/profiles.md)：订阅与本地配置的导入、切换、预览、编辑、更新与冲突处理。
- [Web 部署](guide/web.md)：独立二进制与 Docker 部署、登录与 Cookie、数据持久化、反向代理和安全注意事项。
- [常见问题](guide/faq.md)：升级备份、下载校验、Android 平板与分应用代理、托盘行为和排障。

## 开发与维护

- [架构与源码导航](development/architecture.md)：Flutter、Go 内核、Android VPN 和 Web 服务的职责划分、状态归属、操作超时与故障恢复。
- [构建与测试](development/build.md)：各平台工具链、构建命令、回归与竞态测试、Web 与 Docker 打包。
- [平台注意事项](development/platforms.md)：共用控制器、TUN IPv4/IPv6 固定地址、桌面/Android/Web 平台约束。
- [发布流程](development/release.md)：候选构建、分阶段发布、Android 签名与清单校验、Release 与 GHCR 发布。

## 发行记录

- [v0.8.16](releases/v0.8.16.md)：代码清理与注释精简。
