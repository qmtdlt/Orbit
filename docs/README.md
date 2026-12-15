# Orbit 文档索引

[当前交接与里程碑](STATUS.md) · 续做时先确定组件、代码基准和已验证范围。查一个功能时可直接进下表的专题文档。

[安卓真机部署与网盘发布](operations/android.md) · 区分装到指定手机和上传私有安装包。

[手动发布 GitHub Release](development/release.md) · 各端打包、签名、Agent 触发命令和官网下载地址。

[Orbit 架构方案 v1.3](architecture/orbit-architecture.html) 是当前设计基线。第 08 节说明远程连接拓扑，第 13 节列出开发阶段。[ADR 0002](decisions/0002-tailscale.md) 确定通过 Tailscale 配对和远程访问。[ADR 0003](decisions/0003-lan-routing.md) 补充原生 iOS 客户端的局域网优先策略。

[共享剪贴板](architecture/orbit-clipboard.md) 说明如何在工作空间客户端之间按需取用最新的文字、图片或文件。[ADR 0004](decisions/0004-workspace-clipboard.md) 记录直连方案和授权边界。

## 组件与源码位置

采用单仓库。Orbit ACP Probe、Core 的 Codex 只读接口、电脑配对页及手机浏览器阅读页已实现。[手机验收与接口说明](development/orbit-core-mobile-reader.md) · [P0 本机兼容性记录](validation/orbit-acp-compatibility.md)

| 名称 | 源码位置（相对仓库根） | 边界 |
| --- | --- | --- |
| Orbit Core | `services/orbit-core/` | 主机上的 Go 服务，使用本机已有的 Agent 登录状态，管理会话并写入 SQLite 事件日志。入口为 `cmd/orbit-core/`。 |
| Orbit Desktop | `apps/orbit-desktop/` | Windows、macOS 桌面客户端。Vue 负责界面，Tauri 负责系统集成。[开发、配对和终端说明](../apps/orbit-desktop/README.md) |
| Orbit Mobile | `apps/orbit-mobile/ios/`、`apps/orbit-mobile/android/` | iPhone 与 iPad 共用 SwiftUI 工程，Android 使用 Compose 工程。两端分别管理导航、凭据、输入及重连。[iOS 开发说明](development/orbit-ios.md) · [Android 开发说明](development/orbit-android.md) · [移动端函数对照](development/orbit-android-functions.md) |
| Orbit Renderer | `packages/orbit-renderer/` | 将会话内容渲染为 Markdown、代码和 Diff 等视图。桌面嵌入组件，移动端加载本地 Web 资源。 |
| Orbit Contracts | `packages/orbit-contracts/` | 跨端契约的权威定义。`openapi/` 存 Orbit API 的 HTTP 定义，`schemas/` 存 WSS 事件和渲染桥消息，`fixtures/` 存共享样例。 |
| Orbit ACP Probe | `services/orbit-core/cmd/orbit-acp-probe/` | P0 验证工具，与 Core 共用 Go 模块及 ACP 实现，记录各 Agent 的能力与恢复结果。 |

**Orbit API** 是 Core 向客户端提供的 HTTPS/WSS 接口。Core 实现接口，Contracts 保存定义。**ACP** 是 Core 与本机 Agent 之间的外部协议。API 路径沿用 `/v1/…`，协议方法、事件名和外部命令保留原拼写，如 `session/prompt`、`message.delta`、`codex-acp` 和 `agy acp`。

展示名用 `Orbit + 英文职责名`，可执行文件和组件根目录用小写连字符，如 `orbit-core`。平台差异用子目录表示。Core 内部使用简短的小写 Go 包名，如 `internal/session`。适配器归入 `internal/agent/codex`、`internal/agent/antigravity`。

## 文档放在哪里

以下位置均相对仓库根。示例文件在有对应内容时创建。

| 内容 | 归档位置 | 写入时机与示例 |
| --- | --- | --- |
| 进度与交接 | [STATUS.md](STATUS.md) | 只保留在办事项、关键节点和验证缺口。详细依据链接到专题文档。 |
| 项目入口与云端开发入口 | `README.md` | 让首次进入仓库的人能找到方案并打开开发环境。 |
| 当前设计与架构图 | `docs/architecture/` | 整体方案使用固定文件名 `orbit-architecture.html`。专题可用 `orbit-core-session-recovery.md`。 |
| 架构决策（ADR） | `docs/decisions/` | 跨组件约束或技术取舍确定时，用递增编号记录背景、选择及后果。首份为 `0001-orbit-relay.md`。 |
| 开发与调试 | `docs/development/` | 记录可复现的构建、启动、调试步骤，例如 `orbit-core-local-setup.md`。 |
| 验证记录 | `docs/validation/` | P0 首份记录为 `orbit-acp-compatibility.md`，按 Agent、版本、系统和场景填写实际结果。 |
| 发布与运维 | `docs/operations/` | 组件可发布后，记录安装、自启、升级及回滚，例如 `orbit-core-upgrade.md`。 |

改动接口时，在同一次变更中更新 Orbit Contracts 的定义、样例和架构方案中的相关说明。变更已采纳的架构决策时，新增 ADR 并链接前一份记录。总方案原位更新，历史版本由 Git 保存。
