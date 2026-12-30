# 发布流程

[文档首页](../README.md) · [构建与测试](build.md) · [构建工作流](../../.github/workflows/build.yml) · [发布工作流](../../.github/workflows/publish.yml)

构建和发布分开，并拆成两个阶段：**先构建、发布非 macOS 版本**，避免等待 macOS runner；非 macOS 版本测试通过后，**再构建、发布 macOS 版本**到同一个 GitHub 发布。Android 私钥只在维护者本地使用。两个手动工作流都默认选 **`stable` 正式版**。需要预发布时，候选构建、发布工作流都选 `prerelease`；两个阶段必须匹配同一渠道和同一提交。

| `channel` | GitHub 草稿/发布 | 公开后的 GitHub 标记 |
| --- | --- | --- |
| `stable`（默认） | 不勾选 Pre-release | 正式版，设为 Latest |
| `prerelease` | 勾选 Pre-release | 预发布版，不设为 Latest |

两个工作流的 `scope` 默认都是 `non-macos`：

| `scope` | 候选任务 `target` | 说明 |
| --- | --- | --- |
| `non-macos` | `android`、`source`、`windows`、`web`、`linux-amd64`、`linux-arm64` | 第一阶段，生成并发布非 macOS 文件 |
| `macos` | `macos-x64`、`macos-arm64` | 第二阶段，在已公开的同一版本发布上补充 macOS 文件 |

从 v0.8.0 起，两个阶段合并后的最终发布包含 **11 个分发文件**，每个文件对应一行 SHA-256，加上 `SHA256SUMS.txt` 共 **12 个公开附件**。第一阶段发布时只包含非 macOS 文件（7 个分发文件 + 临时清单），发布说明会注明 macOS 待补充；第二阶段补充 macOS 文件并把 `SHA256SUMS.txt` 替换为最终完整清单。下面列出各目录对应的发行文件，省略共同前缀 `Clash-X-X.Y.Z-`。

| 阶段 | 候选任务 `target` | 发行文件 |
| --- | --- | --- |
| 非 macOS | `android` | `android-arm64-v8a.apk`（本地签名） |
| 非 macOS | `windows` | `windows-amd64.zip` |
| 非 macOS | `linux-amd64` | `linux-amd64.tar.gz` |
| 非 macOS | `linux-arm64` | `linux-arm64.tar.gz` |
| 非 macOS | `web` | `web-linux-amd64.tar.gz`、`web-linux-arm64.tar.gz` |
| 非 macOS | `source` | `source.tar.gz`（含 `core/vendor`） |
| macOS | `macos-x64` | `macos-x64.zip`、`macos-x64.dmg` |
| macOS | `macos-arm64` | `macos-arm64.zip`、`macos-arm64.dmg` |

GHCR 多架构镜像由非 macOS 阶段独立分发，不计入附件。两个渠道都更新镜像版本标签和 **`latest`**，因此 GHCR 的 `latest` 可能指向预发布版。需要固定版本时请使用版本标签或镜像摘要。

## 候选提交

- 在 `pubspec.yaml` 递增 `X.Y.Z+构建号`。检查 Android `arm64-v8a` 的 `versionCode` 高于旧包。始终保留 `--split-per-abi`（ARM64 偏移 +2000）。准备 `docs/releases/vX.Y.Z.md`、下载链接、升级说明、许可证和第三方声明。使用模拟数据制作截图，删除个人路径、凭据、日志和预览专用代码。
- 审查完整变更，在干净工作树执行[本地检查](build.md)。提交后记录完整 SHA。第一阶段从该分支手动运行 **Build release candidate**，`scope` 选 **`non-macos`**，确认渠道、全部任务成功、`head_sha`、仓库、工作流路径、事件类型和运行编号正确。只接受首次运行（`run_attempt == 1`）。需要重试时重新手动发起新运行，代码修复后用新提交。不要混用不同运行的附件。
- 两个阶段的 `source` 任务都会运行 `go mod verify`、`go vet`、完整功能测试、宿主竞态测试、Android 回调和切网测试、Flutter 分析和带真实临时内核的完整测试，核对锁文件。随后 [`package_source.sh`](../../scripts/package_source.sh) 使用 `git archive HEAD`，在临时目录生成 `core/vendor` 并核对 Go 依赖许可清单。未提交的变更不会出现在源码包中。更新依赖时应重新审核许可证并更新校验值。
- 上传候选包前还会执行三组[完整竞态检测](build.md#linux-桌面与回归测试)。仅对 Mihomo v1.19.36 已复现的日志、认证和入站访问列表竞态保留警告，其他失败会阻止发布。
- 在七天保留期内下载同次运行的全部 `artifact-<channel>-<run>-<target>`。逐个核对 Actions 提供的 SHA-256。每个下载及解压使用独立空目录，解压前检查成员名、类型、大小与重复项。不要在解压目录执行脚本。将解压目录按产物原名放在同一空目录下，不要混入下载的 ZIP。按上表核验各目录。检查桌面程序和内核的架构、macOS 12+ 的 DMG 与 ZIP、两份 Web 归档各自只含对应架构的一个可执行文件、源码包中的原版 `core/vendor` 和构建脚本，以及各包的许可文件。
- 第一阶段发布并完成测试后，在**同一候选提交**上再次手动运行 **Build release candidate**，`scope` 选 **`macos`**，确认运行编号、提交和 `run_attempt == 1`。macOS 候选产物保留期同样是七天，请在发布前下载核对。

## 本地签名与清单

确认未签名 Android 包的包名、版本号、ABI、原生库及对齐。官方签名材料保存在仓库外仅维护者可读的私有目录，`release.p12` 为 PKCS#12，别名 `release`，`release.pass` 为口令文件。不要把它们放进仓库、构建目录、命令行参数值、日志、Actions 或发布附件。不要开启 Shell 跟踪。自建版本使用自己的密钥，不能冒用官方证书或覆盖官方包。

在已审查的候选提交根目录使用 Bash 和 Python 3.11+。`ANDROID_HOME` 指向安装了 Build Tools 36.0.0 的 SDK，`CLASHX_SIGNING_DIR` 指向私有目录。替换以下运行编号和目录，`signed` 和 `dist` 必须是尚不存在的新目录，且不在 `artifacts` 下。

第一阶段（非 macOS）：

```bash
set -euo pipefail
channel=stable  # 预发布版改成 prerelease
run=123456789   # non-macos 候选运行编号
artifacts=/path/to/artifacts
signed=/path/to/signed
dist=/path/to/verified
unsigned="$artifacts/artifact-$channel-$run-android"
env -u GH_TOKEN -u GITHUB_TOKEN bash scripts/sign_android.sh "$channel" "$unsigned" "$signed"
env -u GH_TOKEN -u GITHUB_TOKEN python3 -I scripts/verify_android.py "$channel" "$unsigned" "$signed"
python3 -I scripts/release.py "$channel" manifest "$run" "$artifacts" "$signed" "$dist" --scope non-macos
(cd "$dist" && sha256sum --check SHA256SUMS.txt && sha256sum SHA256SUMS.txt)
```

第二阶段（macOS 候选下载到独立空目录 `artifacts-macos` 后，与第一阶段已验证的 `dist` 合并，生成最终完整清单）：

```bash
set -euo pipefail
channel=stable
macos_run=123456790  # macos 候选运行编号
artifacts_macos=/path/to/artifacts-macos
base_dist=/path/to/verified        # 第一阶段生成的已验证目录
final_dist=/path/to/verified-all   # 尚不存在
python3 -I scripts/release.py "$channel" manifest-macos "$macos_run" "$artifacts_macos" "$base_dist" "$final_dist"
(cd "$final_dist" && sha256sum --check SHA256SUMS.txt && sha256sum SHA256SUMS.txt)
```

[`verify_android.py`](../../scripts/verify_android.py) 严格校验 APK 集合、发布证书、包名、版本、ABI、16 KB 对齐及逐项载荷，排除签名文件后必须与候选包一致。证书指纹见[常见问题](../guide/faq.md)。[`release.py`](../../scripts/release.py) 按阶段、渠道、运行编号和版本核对目录和文件名，复制分发文件并按文件名排序生成清单；`manifest-macos` 还会拒绝缺少非 macOS 文件、出现多余文件或已有 macOS 文件与候选不一致的情况。记录最后一行清单本身的 SHA-256。生成清单不能替代签名验证。

## 草稿与发布

检查远端没有同名标签或发布，`main` 可快进到候选 SHA。把 `main` 快进到该提交，创建指向同一提交的附注标签 `vX.Y.Z`，推送并重新核对远端。不要移动旧标签。按渠道设置该标签的 **Draft**，记录草稿数字 ID。

向草稿上传签名后的 ARM64 APK，或仅上传以相同候选 APK 为基准的 zstd 差异。选择差异方式时，`src` 指向候选 APK，`apk` 指向签名 APK 的独立副本，`check` 指向空目录，先验证能无损还原。

```bash
zstd --patch-from="$src" "$apk" -o "$apk.zst"
zstd -d --patch-from="$src" "$apk.zst" -o "$check/$(basename "$apk")"
cmp "$apk" "$check/$(basename "$apk")"
```

在 `main` 手动运行 **Publish release**，`scope` 选 **`non-macos`**，传入相同 `channel`、非 macOS 候选运行编号 `build_run`、草稿 ID `draft_id` 和第一阶段清单本身的 64 位小写十六进制摘要 `manifest_sha256`。工作流核对标签、提交、运行及草稿渠道，重新下载候选、恢复 APK、检查证书与原始载荷、重建非 macOS 清单和核对摘要。渠道不符、附件多余或缺失、摘要不符都不能发布。

工作流从标签提交读取 Dockerfile，分别用已验证的两份 Web 归档构建 `linux/amd64` 和 `linux/arm64` 镜像。每份镜像都要核对 ELF 与镜像架构、启动容器、检查首页响应、UID 0、许可证和 `/data/config.yaml`。ARM64 在 x64 发布主机上通过 QEMU 运行。

检查通过后，工作流补齐草稿附件，移除传输用差异文件，核对 GitHub 全部附件的名称和摘要，再公开草稿，并在发布说明末尾追加“macOS 版本将在非 macOS 版本验证通过后补充发布”的提示。确认原 ID 对应的版本已公开、渠道、标签提交及非 macOS 附件仍匹配，且没有更新的公开版本（含预发布版）后，再发布镜像。

工作流先推送 `ghcr.io/myflv/clash-x:X.Y.Z-amd64` 和 `:X.Y.Z-arm64`，按两份镜像的摘要创建多架构索引 `:X.Y.Z`。验证索引恰好包含预期的两个平台和摘要后，把 `:latest` 指向同一索引并核对摘要。推送使用 `GITHUB_TOKEN` 的 `packages: write` 权限，不在镜像或标签中写入密钥。首次创建包后需确认 GHCR 包可见性为公开。

若 GitHub 已公开但 GHCR 推送失败，在候选产物七天保留期内**重跑原 Publish release 运行**，不要新建发布运行或重跑候选构建。重跑要求公开时间晚于原运行创建时间，且发布说明末尾的隐藏运行编号与原发布运行匹配，请保留该标记。工作流重新核验同一候选、签名和清单，只读检查公开附件，不上传、删除或编辑。若已有更晚或同时公开的版本，或已有更高或相同版本号的其他公开版本，停止推送，避免回退 `latest`。重跑会重新构建、测试和推送两种架构的镜像，并更新多架构索引。若上次仅 `latest` 失败，版本标签的镜像摘要可能变化。请先完成 GHCR 重试，再进行 macOS 阶段。

非 macOS 版本下载并测试通过后，使用 `scope=macos` 的候选运行编号、已公开版本的发布 ID（作为 `draft_id`）和第二阶段最终完整清单的 `manifest_sha256`，在 `main` 再次手动运行 **Publish release**，`scope` 选 **`macos`**。工作流核对发布已公开、渠道、标签提交、非 macOS 发布运行留下的隐藏标记及 macOS 候选运行，从已公开版本下载现有非 macOS 附件，与 macOS 候选合并重建完整清单并核对摘要；随后上传缺失的 macOS 附件，替换 `SHA256SUMS.txt`，移除发布说明中的待补充提示并保留原发布运行标记，最后核对全部 12 个附件摘要及版本新鲜度。该阶段不重建镜像，也不修改 GHCR。若中途失败，可在七天保留期内重跑原 macOS 发布运行，已完成且摘要一致的附件会跳过。

完成后独立核对公开标签解析出的提交、发布说明、发布标记、文件名及全部 12 个附件的摘要。失败时先检查 GitHub 和 GHCR 状态，不要跳过校验或直接覆盖同名附件。Windows 包未使用 Authenticode 签名，macOS 包仅做 ad-hoc 签名，均需如实说明。

镜像发布后使用未登录的 Docker 客户端，核对 `:latest` 与版本标签的索引摘要一致。分别拉取 `linux/amd64` 和 `linux/arm64`，检查平台摘要、OCI 来源、版本、修订标签、默认 UID 0、`/data` 数据目录、`CLASHX_WEB_LISTEN` 与 `/usr/share/licenses/Clash-X/` 许可文件。启动两种架构的容器，访问首页、登录控制台并确认 `/data` 中生成配置。记录版本标签、索引摘要和各平台摘要。
