# 手动发布 Orbit

[工作流](../../.github/workflows/release.yml) 只接受手动触发。一次运行从远端 main 的同一提交构建桌面端、Android 和 Core，全部成功后生成一个正式 Release 并设为 Latest。推送分支、标签、合并 PR 都不会启动它。单独说“发布安卓”仍按 AGENTS.md 走 Google Drive。

## macOS 签名与 Apple 公证

在 [Actions 配置](https://github.com/qmtdlt/Orbit/settings/secrets/actions) 中维护以下仓库级配置。初始配置已写入，日常发布不需要开发者在本机登录 Apple。能看到名称只表示已保存，首次正式运行仍需确认 Apple 接受凭据和提交。

| 类型 | 名称 | 用途 |
| --- | --- | --- |
| Secret | `ORBIT_APPLE_CERTIFICATES_P12` | 仅包含所选 Developer ID Application 证书和对应私钥的加密 PKCS12，使用单行 Base64 |
| Secret | `ORBIT_APPLE_CERTIFICATES_PASSWORD` | 上述 PKCS12 的随机保护密码 |
| Secret | `ORBIT_APPLE_ID` | 有权限访问签名团队的 Apple 账户 |
| Secret | `ORBIT_APPLE_APP_PASSWORD` | 为 Orbit Notarization 生成的 App 专用密码 |
| Variable | `ORBIT_APPLE_TEAM_ID` | 开发者团队编号 `34LDC3VBP2` |
| Variable | `ORBIT_CODESIGN_IDENTITY` | Developer ID Application 身份的 40 位大写 SHA-1 指纹 |

签名身份可以供同一团队的多个应用使用。更换证书时只导出目标身份，同步更新 Orbit 的两个证书 Secret 和指纹。Apple 专用密码失效时仅更新对应 Secret。禁止把密码、私钥或编码后的证书包写入仓库、日志或聊天。只对已审核的 main 提交触发发布。

1. 构建任务不接收 Apple 凭据。Intel 和 Apple 芯片分别使用独立的签名任务。以 `intermediate-` 开头的中间产物保留一天，不能作为正式下载包。
2. [钥匙串脚本](../../.github/scripts/macos-keychain.py) 在临时钥匙串中导入证书，匹配指纹、Team ID 和证书类型，并用 notarytool 校验 Apple 凭据。任务结束时恢复钥匙串搜索列表并删除临时钥匙串。
3. [签名脚本](../../.github/scripts/sign-macos.py) 检查应用标识、版本与架构，使用 Hardened Runtime 和安全时间戳签名。Desktop 保留相机和音频输入权限。Core 先签名内置的 Node.js（仅它开启 JIT）和 orbit-core，再签名菜单栏应用。新增嵌套可执行文件时须先配置签名。
4. 签名 DMG 后向 Apple 提交整个镜像，等待 Accepted，再附加并验证票据，检查镜像完整性、挂载后的应用签名与架构，并通过 Gatekeeper 检查。Desktop 和 Core 各自生成一个 DMG，两个镜像均需附加票据。
5. 每种架构应有 DMG 和 Core 两条 Accepted 记录。任一步失败都会阻止发布，不降级为临时签名。拒绝时根据日志中的提交 ID，在有授权的环境用 notarytool log 查看原因。仅凭 Secret 名称或静态检查无法确认公证已通过。

参考 [Apple 公证流程](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)。

## Android 签名

1. Orbit 已配置正式签名。后续发布沿用现有密钥，勿重复执行初始化脚本。
2. 仅当确认从未发布过正式 APK、且没有旧签名时，在已登录 GitHub CLI 的 Mac 上执行一次下面的脚本。需要仓库管理员权限、Xcode 命令行工具和 JDK。脚本会检查旧配置，生成长期密钥，保存密码，再配置并核对两个 Actions Secret 的名称。日常发布无需执行。

```bash
bash .github/scripts/setup-android-signing.sh
```

3. 将 `~/.config/orbit/android-release.p12` 和钥匙串中服务名为 `qmtdlt.Orbit.android-release`、账户为 `orbit` 的密码分别安全备份。私钥文件和密码均不得提交。如果配置中断，保留现有密钥，检查 `gh secret list -R qmtdlt/Orbit` 并仅补齐缺项。不要重新生成密钥。

已有签名时沿用原密钥。工作流要求别名 `orbit`，库和私钥使用同一密码。Actions Secrets 中 `ANDROID_KEYSTORE_BASE64` 存放 PKCS12 的 Base64，`ANDROID_KEYSTORE_PASSWORD` 存放密码。签名配置缺失会在构建前停止。仓库公开后仍应限制工作流修改权限，审核发布提交后再触发。

正式 APK 和网盘 Debug 包共用应用 ID，但签名不同。已有 Debug 包不能直接覆盖安装，卸载前注意本地数据和配对信息。后续正式版必须沿用同一密钥。

## Core 安装包

[Windows 打包脚本](../../services/orbit-core/packaging/windows.sh) 在 Ubuntu 上通过 MinGW 和 NSIS 生成当前用户安装程序。[Mac 打包脚本](../../services/orbit-core/packaging/mac.sh) 在 macOS 上构建两个架构的菜单栏应用，再由独立签名任务分别生成 DMG。[运行环境打包脚本](../../services/orbit-core/packaging/runtime.py) 校验固定版本的 Node.js 与 codex-acp 下载摘要，只提取运行文件和许可证。升级时同步更新摘要，并检查 Node 运行权限及适配器对本机 Codex 的要求。

发布后手工验收两个系统的首次启动、左键打开管理页、右键查看状态和重启、退出、重新登录后的自启开关、旧版端口冲突、Tailscale 未连接和已连接两种情况。确认关闭浏览器或 Desktop 不影响 Core，并核对 Windows 卸载保留配对数据。Mac 请在 Intel 与 Apple 芯片电脑分别核对安装、首次运行及登录项。

## 交给 Codex 或其他 Agent

可直接说「触发 Orbit CI/CD，发布 0.5.2，完成后给我 Release 和各端下载链接」。下文版本号仅作示例。缺少版本号时先确认。使用有 Actions 写权限的 GitHub CLI 账号。

1. 核对远端提交、最新版本和运行队列。本地未推送的改动不会进入构建。用户要求包含这些改动时先按其授权范围同步。只用三段数字，每段 0 到 999，不带前导零，必须高于 Latest。已有同名标签、草稿或正在发布时先核对，避免重复触发。

```bash
export GH_REPO=qmtdlt/Orbit
version=0.5.2
sha=$(gh api "repos/$GH_REPO/commits/main" --jq .sha)
echo "$sha"
gh release list --limit 10
gh run list --workflow release.yml --limit 5
```

2. 确认后只触发一次。也可以在 [Actions 页面](https://github.com/qmtdlt/Orbit/actions/workflows/release.yml) 选择 Run workflow、main 并填写 version。两种方式选一种。

```bash
gh workflow run release.yml --ref main -f version="$version"
gh run list --workflow release.yml --event workflow_dispatch --branch main \
  --json databaseId,displayTitle,headSha,status,url --limit 5
```

3. 等待列表出现对应版本和提交的运行记录，取其 databaseId。若 main 在触发间发生变化，立即核对实际 headSha。以下命令沿用上面的终端变量，替换运行编号。逐条执行，任一步失败就停止并报告。

```bash
run=123456789
gh run watch "$run" --exit-status
gh release view "v$version" --json url,tagName,isDraft,assets \
  --jq '.url, .tagName, .isDraft, (.assets[] | [.name,.size,.url] | @tsv)'
gh api "repos/$GH_REPO/releases/latest" --jq .tag_name
gh api "repos/$GH_REPO/commits/v$version" --jq .sha
```

4. 先核对两个 sign-macos 任务中的四条 Accepted 记录及票据验证结果，再核对 Latest 为本次标签、标签提交等于 headSha、10 个附件齐全且大小非零。回报运行及 Release 链接、提交、下载地址和签名限制。失败时用 `gh run view "$run" --log-failed` 定位。临时故障且没有同名标签或草稿时可用 `gh run rerun "$run" --failed`。上传或校验中断可能留下草稿，先检查其提交和附件，未经授权不要删除、覆盖或直接发布。修复代码后重新触发才会使用新提交。

## 产物和官网

| 平台 | Release 文件名 |
| --- | --- |
| Windows x64 客户端 | `Orbit-Windows-amd64.exe` |
| Mac 客户端（Apple 芯片） | `Orbit-macOS-arm64.dmg` |
| Mac 客户端（Intel） | `Orbit-macOS-amd64.dmg` |
| Android 手机和平板 | `Orbit-Android.apk` |
| Windows x64 主机 | `Orbit-Core-windows-amd64.exe` |
| Mac 主机 | `Orbit-Core-macos-arm64.dmg`、`Orbit-Core-macos-amd64.dmg` |
| Linux 主机 | `Orbit-Core-linux-arm64.tar.gz`、`Orbit-Core-linux-amd64.tar.gz` |
| 上述 9 个文件的 SHA-256 | `SHA256SUMS.txt` |

客户端需要另外连接 Core。Windows 和 Mac 的 [Core 安装包](orbit-core-mobile-reader.md#安装版-orbit-core) 独立于 Desktop，只有 Linux 仍分发命令行压缩包。Windows 包尚未配置代码签名。两种架构的 Mac 客户端和 Core 必须通过上面的签名与公证流程。

iPhone 和 iPad 不参与此次工作流，也不上传 IPA 或归档。用户可按 [iOS 说明](orbit-ios.md) 在 Xcode 中选择自己的开发团队构建安装。后续可单独接入 TestFlight 或 App Store。

桌面和 Android 客户端在构建时注入 version，Android 构建号为 1000 加工作流运行序号。保留工作流文件名以保持序号连续。发布前在草稿中逐项比对 GitHub 返回的 SHA-256，校验通过才更新 Latest。

官网和源码共用 qmtdlt/Orbit 的 Release。仓库已公开，官网不要嵌入 Token。发布首版后直接使用以下地址，其他附件替换末尾文件名即可。

```text
https://github.com/qmtdlt/Orbit/releases/latest/download/Orbit-macOS-arm64.dmg
https://github.com/qmtdlt/Orbit/releases/latest/download/Orbit-macOS-amd64.dmg
https://github.com/qmtdlt/Orbit/releases/latest/download/Orbit-Windows-amd64.exe
https://github.com/qmtdlt/Orbit/releases/latest/download/Orbit-Android.apk
https://github.com/qmtdlt/Orbit/releases/latest/download/Orbit-Core-windows-amd64.exe
https://github.com/qmtdlt/Orbit/releases/latest/download/Orbit-Core-macos-arm64.dmg
https://github.com/qmtdlt/Orbit/releases/latest/download/Orbit-Core-macos-amd64.dmg
https://api.github.com/repos/qmtdlt/Orbit/releases/latest
```

只下载时用固定链接。显示版本号时读取最后一个接口的 tag_name，并按 assets[].name 匹配 browser_download_url。没有正式版时隐藏下载按钮。当前官网仍保留配对指南。

参考 [GitHub 手动运行工作流](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow) 和 [GitHub 托管构建环境](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)。
