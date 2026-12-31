# 发布流程

[文档首页](../README.md) · [构建与测试](build.md) · [构建工作流](../../.github/workflows/build.yml) · [发布工作流](../../.github/workflows/publish.yml)

构建和发布分离：先发布非 macOS 版本，再按需构建/补充 macOS 版本。两个手动工作流默认 `stable`、`scope=non-macos`；预发布时两阶段都选 `prerelease`，且必须匹配同一渠道和提交。

| `channel` | GitHub 草稿/发布 | 公开标记 |
| --- | --- | --- |
| `stable` | 不勾选 Pre-release | 正式版（Latest） |
| `prerelease` | 勾选 Pre-release | 预发布版 |

`scope=non-macos` 构建 `android`、`source`、`windows`、`web`、`linux-amd64`、`linux-arm64`；`scope=macos` 构建 `macos-x64`、`macos-arm64`。非 macOS 阶段包含 7 个分发文件 + 临时 `SHA256SUMS.txt`；补充 macOS 后共 11 个分发文件 + 最终清单。GHCR 多架构镜像由非 macOS 阶段独立分发。

**发布说明要求**：只描述当前版本的功能/修复与安装步骤，不得描述旧版本到新版本的配置变更、行为变更或迁移说明。

## 候选提交

- 在 `pubspec.yaml` 递增 `X.Y.Z+构建号`，确认 Android `arm64-v8a` 的 `versionCode` 增加（始终保留 `--split-per-abi`，ARM64 偏移 +2000）。准备 `docs/releases/vX.Y.Z.md`、下载说明、许可证和第三方声明。
- 审查完整变更，在干净工作树执行[本地检查](build.md)后提交。第一阶段从目标分支手动运行 **Build release candidate**（`scope=non-macos`），核对渠道、全部任务成功、`head_sha`、仓库、工作流路径、事件和运行编号；只接受 `run_attempt == 1`，重试需重新发起新运行。
- `source` 任务运行 `go mod verify`、`go vet`、完整功能测试、竞态测试、Android 回调和切网测试、Flutter 分析及真实临时内核测试，并用 [`package_source.sh`](../../scripts/package_source.sh) 生成带 `core/vendor` 的源码包（未提交修改不会进入源码包）。
- 七天内下载同次运行的全部 `artifact-<channel>-<run>-<target>`，核对 Actions SHA-256；在独立空目录解压并检查成员名、类型、大小、重复项、架构、许可文件和 `core/vendor`。不要混用不同运行的附件。
- 如需 macOS 版本，在同一候选提交运行 `scope=macos` 候选构建，下载并核验 DMG/ZIP。

## 本地签名与清单

确认未签名 Android 包的包名、版本号、ABI、原生库及 16 KB 对齐。签名材料保存在仓库外私有目录（`release.p12`、`release.pass`），不得进入仓库、构建目录、日志、Actions 或发布附件；自建版本使用自己的密钥。在候选提交根目录执行（替换路径及运行编号）：

```bash
set -euo pipefail
channel=stable
run=123456789
artifacts=/path/to/artifacts
signed=/path/to/signed
dist=/path/to/verified
unsigned="$artifacts/artifact-$channel-$run-android"
env -u GH_TOKEN -u GITHUB_TOKEN bash scripts/sign_android.sh "$channel" "$unsigned" "$signed"
env -u GH_TOKEN -u GITHUB_TOKEN python3 -I scripts/verify_android.py "$channel" "$unsigned" "$signed"
python3 -I scripts/release.py "$channel" manifest "$run" "$artifacts" "$signed" "$dist" --scope non-macos
(cd "$dist" && sha256sum --check SHA256SUMS.txt && sha256sum SHA256SUMS.txt)
```

`verify_android.py` 校验证书、包名、版本、ABI、对齐和载荷；`release.py` 按阶段/渠道/运行编号核对目录并生成排序清单。记录 `SHA256SUMS.txt` 的 SHA-256，生成清单不能替代签名验证。macOS 阶段使用 `release.py "$channel" manifest-macos "$macos_run" "$artifacts_macos" "$base_dist" "$final_dist"` 合并为完整清单。

## 草稿与发布

确认远端没有同名标签/发布且 `main` 可快进；创建指向候选提交的附注标签 `vX.Y.Z`，推送并核对。创建 Draft Release，记录数字 ID。向草稿上传签名后的 ARM64 APK，或上传以相同候选 APK 为基准的 zstd 差异（先验证可无损还原）：

```bash
zstd --patch-from="$src" "$apk" -o "$apk.zst"
zstd -d --patch-from="$src" "$apk.zst" -o "$check/$(basename "$apk")"
cmp "$apk" "$check/$(basename "$apk")"
```

在 `main` 手动运行 **Publish release**（`scope=non-macos`），传入相同 `channel`、候选 `build_run`、草稿 `draft_id` 和清单 SHA-256。工作流核对标签/提交/候选/草稿渠道，恢复 APK、校验证书与载荷、重建清单并核对摘要；随后构建并冒烟测试双架构 Web 镜像、核对全部附件摘要、公开草稿并追加 macOS 待补充提示，再推送 `ghcr.io/myflv/clash-x:X.Y.Z-amd64`、`:X.Y.Z-arm64`、合并索引 `:X.Y.Z` 并更新 `:latest`。

若 GitHub 已公开但 GHCR 失败，在候选产物保留期内重跑原 Publish release 运行，不要新建发布运行或重跑候选构建；若只推送镜像失败可重试，已有更晚或同版本发布时停止。非 macOS 发布并验证后，可用已公开版本的发布 ID 和新 macOS 候选运行 `scope=macos` 运行 Publish release，补充附件并替换为完整清单。

完成后独立核对公开标签提交、发布说明、发布标记、附件名称与摘要，以及 `:latest` 与版本标签的 GHCR 索引摘要一致。Windows 包未使用 Authenticode 签名，macOS 包仅做 ad-hoc 签名，均需如实说明。
