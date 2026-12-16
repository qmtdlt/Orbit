# Orbit 进度与交接

[文档索引](README.md) · [验证记录](#验证范围) · [里程碑](#近期里程碑)

## 当前交接

2026-12-15 首次整理，代码基准为 `main` · `d8f5580bcf`。以下按话题列出已有证据和仍需核对的部分。接手时先确认当前版本，按用户指定的功能看对应一项。

### 对话进度动画尺寸

2026-12-16 · `main` 的 `0070164` 将三端[对话状态动画](../packages/orbit-motion/README.md#播放)宽高增大 50%。手机操作动画由 15 × 12 调为 22.5 × 18，静态图标共用同宽列，保留原有最小行高。[离线示例](design/codex-progress.html)已同步。Android 已随 v0.6.2 发布并核对官网下载包。iOS 和桌面端仅静态核对，未构建或发布。未运行测试或装机，真机显示比例待确认。

### 手机端 Codex 工作进度

2026-12-16 · `main` 基于 `069c48d`。Android 和 iOS 已改为在本轮回复之间逐条显示公开操作，点按展开长标题，结束后折叠显示操作数和可用耗时。查看运行中的命令或计划时暂停跟随，点「回到最新消息」收起详情并恢复跟随。沿用 Core 的 `activity` 和 `beforeMessageId`，未改桌面端和传输协议。已静态核对客户端代码，用户认可 Chrome 渲染的安卓效果图。手机打开[离线 HTML 示例](design/codex-progress.html)曾显示空白，已补静态正文并在 Chrome 禁用脚本时确认可见，手机端原因及恢复情况未确认。Android 已随 v0.6.1 发布，iOS 未构建，两端未运行测试或装机。真机待核对短命令连续执行、查看长命令后返回底部、流式回复转历史及结束折叠。

### 视频附件

- [iOS 上传实现](../apps/orbit-mobile/ios/Orbit/ChatVideo.swift)和 [Core 接收逻辑](../services/orbit-core/internal/core/video.go)已存在。此版本的 Core 只接受发给 Codex 的视频。
- 其他客户端和 Antigravity 的支持程度不能由这条链路推断。遇到不可用时，先确认发起端、当前助手和主机实际运行的 Core 版本，再查上传环节。当前记录不含端到端实测。

### 聊天命令与进度

- 桌面端、iOS、Android 都有命令入口。输入框的候选项和接手后的可用命令可能不同，后者以实际会话能力为准。先查 [Core 的命令约定](development/orbit-core-mobile-reader.md#聊天命令)，再查对应客户端。
- 定位入口差异时对照[桌面端](../apps/orbit-desktop/src/slashCommands.ts)、[iOS](../apps/orbit-mobile/ios/Orbit/ChatCommands.swift)和 [Android](../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatCommands.kt)。接手时标明是命令展示、发送，还是运行中进度显示的问题。未据此确认各平台运行一致。

### 共享剪贴板

- 当前约定是每台接收设备对同一通知最多自动提示一次，有效期 30 秒。超时后仍可按条件手动取用。来源是否在线、授权方向和移动端是否在前台会影响结果。
- 从[人工验证清单](architecture/orbit-clipboard.md#人工验证清单)中选对应场景。保留发送端与接收端、方向、版本及观察结果。清单本身不证明某一设备组合已经通过。

### 排队消息的设置

- [12 月 14 日审查](validation/orbit-backend-review-2026-12-14.md)的 B02、B10 记录了修改和静态核对。报告后半段是修改前的现象，不能直接当作当前缺陷。
- 续做时先查这条链路有无新证据。重点是取回或取消一条消息后，另一条仍保留自己入队时的配置。分别核对客户端保存和 Core 投递。未经明确要求不运行回归。

## 验证范围

| 已有依据 | 可确认的范围 | 不能由此得出的结论 |
| --- | --- | --- |
| [12 月 11 日 ACP 记录](validation/orbit-acp-compatibility.md) | 在当时的 Windows 主机上，两种助手分别重开了自己的历史样本 | 另一种助手能读取原对话，或新版在其他主机上也已通过 |
| [移动端对照和修复记录](validation/orbit-backend-review-2026-12-14.md) | 记录中明确写出的代码修改和静态核对 | 最新版本已构建、安装、回归或完成性能实测 |
| [Android 差异](development/orbit-android.md#与-ios-的差异)与[移动端函数对照](development/orbit-android-functions.md) | 查实现位置和平台差异 | 两个移动端的权限、后台行为或设备表现完全一致 |

## 近期里程碑

- 2026-12-14 · `908350b` 实现工作空间共享剪贴板，见[直连与授权决定](decisions/0004-workspace-clipboard.md)。`7c54341` 补充快捷提示词拉取和会话配置记忆。
- 2026-12-15 · `d8f5580` 加入视频上传与聊天命令相关改动，并调整进度、剪贴板和终端。以上是代码节点，发布情况按[发布手册](development/release.md)另行核对。
- 2026-12-16 · `296e805` [部署官网](https://github.com/qmtdlt/Orbit/actions/runs/49736444050)，17 个线上文件与提交一致。`8224849` [单独发布 Android](https://github.com/qmtdlt/Orbit/actions/runs/49737640514) [v0.6.1](https://github.com/qmtdlt/Orbit/releases/tag/v0.6.1)。从 [官网下载区](https://qmtdlt.github.io/Orbit/#downloads) 实际链接下载并验证 APK，版本 0.6.1，构建号 1005，签名证书与 v0.6.0 相同。公开清单与发布快照一致，其他八个包和 GitHub Latest 保留 v0.6.0。
- 2026-12-16 · `0070164` [单独发布 Android](https://github.com/qmtdlt/Orbit/actions/runs/49740879725) [v0.6.2](https://github.com/qmtdlt/Orbit/releases/tag/v0.6.2)。首次构建遇到 Maven 限流，重试成功。从[官网下载区](https://qmtdlt.github.io/Orbit/#downloads)的安卓按钮链接下载 APK，核实版本 0.6.2、构建号 1006、签名证书与 v0.6.1 一致，SHA-256 与发布附件和公开清单一致。其他八个包和 GitHub Latest 保留 v0.6.0。

## 如何维护

每个在办事项只留一段，放在「当前交接」最上方。换端或暂停时填入实际情况，缺证据就写未知。更新前重读原文，保留其他会话的改动。分支分歧时并列标明版本。

> - **任务与日期**　要解决什么，涉及哪一端。
> - **代码位置**　设备角色、助手、分支、基准提交、哪些工作尚未同步。
> - **进度与下一步**　已改什么、验证了什么、还缺什么、接下来的一步。

验证结果注明客户端平台及版本、目标主机与 Core 版本、助手、动作和结果。构建、装机、服务运行和实际操作是不同的证据。完成的事项移出当前交接，重要结论留在里程碑或对应验证记录。
