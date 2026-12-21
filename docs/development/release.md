# 发布预发布版

[文档首页](../README.md) · [构建与测试](build.md) · [构建工作流](../../.github/workflows/build.yml) · [发布工作流](../../.github/workflows/publish.yml)

构建和发布分开。候选构建只读仓库，Android 私钥只在维护者本地使用。只有发布工作流能把已校验的草稿改成公开预发布版。以下路径、版本、分支名和运行编号需替换成实际值。

## 候选提交

- 在 `pubspec.yaml` 递增 `X.Y.Z+构建号`；检查三个 ABI 的 Android 版本号均高于各自旧包。准备 `docs/releases/vX.Y.Z.md`、下载链接、升级说明、许可证和第三方声明。使用模拟数据制作截图，删除个人路径、凭据、日志和预览专用代码。
- 审查完整变更，在干净工作树执行[本地检查](build.md)。提交后记录完整 SHA。手动从该分支运行 **Build release candidate**，检查所有任务成功且 `head_sha`、仓库、工作流路径、事件类型和运行编号正确。修复后必须使用新提交重新构建，不能混用不同运行的附件。
- 在七天保留期内下载六份 `artifact-*`。逐个核对 Actions 提供的 SHA-256；每个下载及解压使用独立空目录，解压前检查成员名、类型、大小与重复项。不要在解压目录执行其中的脚本。核验桌面程序及内核架构、macOS 的 DMG 和 ZIP、Web 归档只有一个可执行文件、源码包包含 `core/vendor` 及补丁，并检查许可证。
- [`package_source.sh`](../../scripts/package_source.sh) 使用 `git archive HEAD`，然后在临时目录生成 `core/vendor` 并核对 Go 依赖许可清单。未提交的变更不会出现在源码包中。更新依赖时应重新审核许可证，而非仅更新校验值。

## 本地签名

确认未签名 Android 包的包名、版本号、ABI、原生库及对齐。官方签名材料保存在仓库外仅维护者可读的私有目录，`release.p12` 为 PKCS#12，别名 `release`，`release.pass` 为口令文件。不要把它们放进仓库、构建目录、命令行参数值、日志、Actions 或发布附件。不要开启 Shell 跟踪。自建版本使用自己的密钥，不能冒用官方证书或覆盖官方包。

在已审查的仓库根目录操作。`ANDROID_HOME` 指向安装了 Build Tools 36.0.0 的 SDK，`CLASHX_SIGNING_DIR` 指向私有目录。`unsigned` 是本次验证后的 `artifact-android` 解压目录，`signed` 必须是尚不存在的新目录。

```bash
env -u GH_TOKEN -u GITHUB_TOKEN bash scripts/sign_android.sh "$unsigned" "$signed"
env -u GH_TOKEN -u GITHUB_TOKEN python3 -I scripts/verify_android.py "$unsigned" "$signed"
```

[`verify_android.py`](../../scripts/verify_android.py) 校验发布证书、包名、版本、ABI、16 KB 对齐及逐项载荷，排除签名文件后必须与未签名包一致。证书指纹见[常见问题](../guide/faq.md)。

## 草稿与发布

检查远端没有同名标签或发布，`main` 可快进到候选 SHA；把 `main` 快进到该提交，创建指向同一提交的附注标签 `vX.Y.Z`，推送并重新核对远端。不要移动旧标签。创建该标签的 **Draft + Pre-release** 草稿，记录草稿数字 ID。

在本地将以下 **11 个文件** 放到单独空目录：3 个已签名 APK、Windows ZIP、Linux 桌面 tar.gz、两个架构各自的 macOS ZIP 和 DMG、Web tar.gz、对应源码 tar.gz。文件名全部以 `Clash-X-X.Y.Z-` 开头。在该目录生成清单：

```bash
sha256sum Clash-X-* | LC_ALL=C sort -k2 > SHA256SUMS.txt
sha256sum --check SHA256SUMS.txt
sha256sum SHA256SUMS.txt
```

向草稿上传三个签名 APK，或仅上传以相同候选 APK 为基准的 zstd 差异。选择差异方式时，`src` 指向候选 APK，`apk` 指向签名 APK，`check` 指向空目录，先验证能无损还原：

```bash
zstd --patch-from="$src" "$apk" -o "$apk.zst"
zstd -d --patch-from="$src" "$apk.zst" -o "$check/$(basename "$apk")"
cmp "$apk" "$check/$(basename "$apk")"
```

在 `main` 手动运行 **Publish prerelease**，传入候选运行编号 `build_run`、草稿 ID `draft_id` 和清单本身的 64 位十六进制摘要 `manifest_sha256`。该工作流重新下载候选、恢复 APK、检查证书与原始载荷，核对清单和附件摘要，移除传输用差异文件，再公开草稿。

同一工作流还会用已验证的 `artifact-web` 构建 Linux amd64 Docker 镜像，检查容器以 root 启动、健康请求可用且 `/data` 生成配置，然后推送 `ghcr.io/myflv/clash-x:X.Y.Z` 与 `latest`。它使用 `GITHUB_TOKEN` 的 `packages: write` 权限，不在镜像或标签中写入任何密钥。首次创建包后需确认 GHCR 包可见性为公开；后续发布沿用该设置。如在候选步骤之后 `main` 有变更，工作流会先验证标签并检出标签提交，再使用该提交的 Dockerfile 打包候选程序。

完成后独立核对公开标签解析出的提交、发布说明、预发布标记、文件名及全部 **12 份**附件的摘要（含 `SHA256SUMS.txt`）。失败时保持草稿，先查明原因，不要跳过校验或直接覆盖同名文件。Windows 包未使用 Authenticode 签名，macOS 包仅做 ad-hoc 签名，均需如实说明。


镜像发布后另用未登录的 Docker 客户端拉取对应版本标签，核对 amd64 摘要、`latest` 与版本标签指向同一镜像、OCI 来源/版本/修订标签、默认 UID 0、`/data` 数据目录、`CLASHX_WEB_LISTEN` 与 `/usr/share/licenses/Clash-X/` 许可文件。实际启动镜像，访问首页、登录控制台并确认 `/data` 中生成配置；记录版本标签与镜像摘要。若工作流末尾的 GitHub 发布已经成功而镜像失败，发布保持草稿，修复工作流后重新执行，不要手工绕过校验。
