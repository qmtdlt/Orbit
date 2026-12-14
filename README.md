# Orbit

**One workspace. Every device.**

Orbit 意为「轨道」。在 Orbit 里，主力电脑保存代码、运行 AI Agent，并维持开发会话。你可以在桌面发起任务，再用手机或平板接着查看结果。

## 在电脑上使用

在运行助手的主机安装 [Orbit Core](docs/development/orbit-core-mobile-reader.md#安装版-orbit-core)。单击 Windows 系统托盘或 Mac 菜单栏的 Orbit 图标，即可在浏览器中配对和授权设备。右键可管理登录启动、重启和退出。远程操作用的 [Orbit Desktop](apps/orbit-desktop/README.md) 与 Core 分开安装。

## 架构与文档

Orbit Core 运行在家里的主机上。手机通过 Tailscale 配对后，可以自动跟读 Codex 会话，锁屏或断网后回到页面会补齐新问答。配对时勾选「允许提问和执行任务」即可在已有对话中直接发送消息。查看历史和编辑草稿不会占用对话。关闭对话时，Core 会在当前任务和队列处理完后自动释放写入权。[手机验收与 Windows 启动方法](docs/development/orbit-core-mobile-reader.md)

- [文档索引与工程目录](docs/README.md)列出组件、源码位置和各类文档的归档规则。
- [OpenAI 语音转写配置](docs/development/orbit-voice-transcription.md)说明如何在电脑上配置 Key，并在 iPhone 或 iPad 上验证转写。
- [Orbit 架构方案](docs/architecture/orbit-architecture.html)包含架构图、Core 模块职责、协议、恢复策略、验收目标和开发阶段。可从本地或 Codespaces 下载后用浏览器阅读。

原生 iPhone 和 iPad 客户端默认优先直连同一局域网的电脑，外出时使用已连接的 Tailscale。可在「设置 → 通讯方式」为每台电脑指定连接方式。客户端支持附图提问、前台流式回复和会话设置。Codex 工作时可以立即插队，也可以把下一项任务留在电脑上排队。[安装与配对](docs/development/orbit-ios.md)

## 跨设备复制

在同一工作空间打开「共享剪贴板」。桌面端点顶栏的剪贴板图标，手机和平板从「设备管理」进入。双方各自选中对方，桌面端还要开启共享并保存。只勾选可信设备，它们能读取你最新复制的内容，包括未标记的密码。

复制后在另一端点进对话输入框，查看文字或缩略图，确认后加入草稿。只想取文件时，直接在「共享剪贴板」中另存。移动端需保持 Orbit 在前台。只保留最新一条，双方直接传输，无需部署中继服务。[设置、传输限制与离线行为](docs/architecture/orbit-clipboard.md)

## 云端开发

[在 GitHub Codespaces 中打开 Orbit](https://codespaces.new/qmtdlt/Orbit?quickstart=1)。选择 `main` 分支后创建工作区。进入 `services/orbit-core/` 可运行 `go test ./...`。Orbit ACP Probe 已在 Windows 主机验证 Codex 与 Antigravity 的历史会话发现和恢复。[实测结果与复现命令](docs/validation/orbit-acp-compatibility.md)

云端 Linux 容器适合开发 Go 后台、渲染包及契约测试。带已有登录和会话的验证在对应主机执行。iOS 模拟器和签名构建需要 macOS 与 Xcode。

提交后将改动推送到 GitHub。下次换设备时，从[我的 Codespaces](https://github.com/codespaces) 打开已有工作区，即可接着开发。

## 开源许可

Orbit 的原创代码采用 [0BSD（零条款 BSD）](LICENSE)。允许商用、修改和再分发，无需署名或公开修改后的源码。第三方依赖、图标和其他素材仍遵循各自的许可。
