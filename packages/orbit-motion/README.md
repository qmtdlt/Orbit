# Orbit 的 Codex 和 Antigravity 状态动画

桌面端、iOS 和 Android 共用 `assets/codex-status/`。各端从已有的对话状态选择动作。手机输出回复正文时沿用隐藏主状态行的行为，`reply` 和 `approval` 仅用于桌面端。

## 播放

- `index.json` 以动作 ID 为键，`frames` 是有效帧数，`loop` 指定是否循环，`poster` 是静止帧在 `posters.png` 里的位置，从 0 开始。
- 每格 150 × 120 像素，按从左到右、从上到下排列。每个动作的 PNG 每行 10 格，静止图每行 5 格。静止图的行数由最大静止帧编号决定。各端以 24 fps 播放，用图片的透明度绘制当前主题的前景色。
- 手机端 Codex 的工具操作、思考和上下文压缩动画为 22.5 × 18，操作行高至少 36 个逻辑单位。操作结束时静态图标与动画共用 22.5 宽的图标列，文字位置不变。
- Android 和桌面端的 Codex 主状态动画为 37.5 × 30。iOS 的其他主状态动画、三端的 Antigravity 主状态和计划动画为 25 × 20。以上尺寸分别使用 Android 的 dp、iOS 的 pt 和桌面端的 CSS 像素。
- 手机端 Codex 将本轮操作逐条放入对话。正在执行的操作播放对应动作，已结束的操作和整轮结果用静态图标。「正在处理」只显示文字，输出正文时隐藏阶段提示。其他助手和桌面端保留原有主行动画。系统减少动态效果时保留静止帧。
- 结束后只保留一条结果，有明细时点按即可查看整轮工具步骤、计划和可用的摘要。展开、收起不重播动画。
- 播放器分别位于桌面端 `CodexMotion.vue`、iOS `CodexMotionView.swift` 和 Android `CodexStatusIcon.kt`。调整帧率或图集布局时需要同步修改三个播放器。

## Antigravity 动画

主进度复用 Codex 的动作，计划清单单独显示。各客户端根据主机发来的状态选择动作。

| 出现位置 | 工作状态 | 动作 ID |
| --- | --- | --- |
| 三端 | 处理、思考、运行命令或调用工具、并行执行 | `working`、`thinking`、`tools`、`parallel` |
| 三端 | 读文件、编辑、搜索、获取网页、压缩上下文 | `reading`、`editing`、`search`、`fetch`、`compact` |
| 三端 | 等工具执行、工具暂停（如收到）、请求停止 | `pending`、`paused`、`stopping` |
| 三端 | 计划清单的准备、首项、中间项、全部完成 | `plan`、`planFirst`、`planNext`、`planDone` |
| 三端 | 完成、失败、已停止、结果未知 | `done`、`failed`、`stopped`、`ended` |
| 手机 | 投递、同步、重连、等待旧版主机回复 | `send`、`sync`、`reconnect`、`waitHost` |
| 手机 | 取消压缩 | `cancelled` |
| 桌面 | 正在回复、等待用户批准 | `reply`、`approval` |

### 展示细节

- [Antigravity 适配器](../../services/orbit-core/internal/history/antigravity.go) 把工具公开类型交给客户端。首次调用缺少状态时会暂记为等待执行。若收到移动、删除、切换模式等未细分操作，可先复用工具动作。整轮取消归入已停止，保留取消压缩的单独分支。
- 等待工具执行、等待用户批准、下一条消息排队属于三个位置。手机已有审批卡和发送队列，正文输出时通常隐藏主状态行，保持这些交互即可。
- [计划更新](../../services/orbit-core/internal/acp/live.go) 可与具体工具同时出现。手机折叠时可显示当前计划项、思考片段和最近三条步骤。只让主行动画循环，步骤保留小符号。计划模式开关本身不触发动画。
- [计划清单](src/plan.mjs) 在每次抬笔时分段。同一轮中，计划完成数增加时播放一次对应的打勾动作。长清单复用中间段，全部完成时才点头。计数以实际计划项为准。首次显示、恢复旧计划、原样刷新均显示对应的静止帧。

## 修改动作

在 `src/catalog.mjs` 中查看动作 ID、时长和静止时间。绘制函数 `draw(t, small)` 接收秒数和小尺寸标记，返回线稿图层。导出程序使用小尺寸线稿，保留 256 级透明度。

修改源文件后，在仓库根目录使用 Node.js 22 和本机 Chrome 或 Chromium 重新导出。浏览器路径可以用 `CHROME_BIN` 指定。

```sh
node packages/orbit-motion/render.mjs
```

将更新后的图集、索引与源文件一起纳入版本管理。客户端直接打包本地资源，构建和运行时无需执行导出脚本。
