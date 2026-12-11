# Orbit

**One workspace. Every device.**

Orbit 意为「轨道」。在 Orbit 里，主力电脑保存代码、运行 AI Agent，并维持开发会话。你可以在桌面发起任务，再用手机或平板接着查看结果。

## 产品规划

| 组件 | 职责 |
| --- | --- |
| Orbit Core | 运行在主力电脑上的 Go 后台，负责工作空间、Agent 进程和会话事件。 |
| Orbit Desktop | 基于 Tauri 2、Vue 3 和 TypeScript 的桌面客户端。 |
| Orbit Mobile | 面向 iPhone 和 iPad 的 SwiftUI 客户端。 |
| Orbit Relay | 规划中的网络中继服务。 |

项目处于架构设计阶段。[初版架构方案](docs/AcpGateway_Architecture.html) 保留了早期工程名 AcpGateway，可用浏览器打开阅读。

## 云端开发

[在 GitHub Codespaces 中打开 Orbit](https://codespaces.new/qmtdlt/Orbit?quickstart=1)。选择 `main` 分支后创建工作区。云端 Linux 容器用于开发 Orbit 本身，可以从 Orbit Core 和共享前端代码开始。iOS 模拟器和签名构建需要 macOS 与 Xcode。

提交后将改动推送到 GitHub。下次换设备时，从[我的 Codespaces](https://github.com/codespaces) 打开已有工作区，即可接着开发。
