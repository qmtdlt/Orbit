# Orbit Android

在 Android Studio 打开 [apps/orbit-mobile/android](../../apps/orbit-mobile/android)，选择 `app` 模块和一台 Android 10 以上的手机或平板。应用名称为 **Orbit**，包名为 `com.qmtdlt.orbit`。首次使用需要从电脑管理页发起一次配对，也可以接受现有工作空间的设备邀请。

## 打开工程

- 选择 JDK 17 作为 Gradle JDK，安装 Android SDK Platform 35。工程已带 Gradle 8.9 Wrapper，使用 Android Gradle Plugin 8.7.3 和 Kotlin 2.0.21。
- Android Studio 完成同步后，用 **Run** 安装调试版。最低 API 为 29，目标 API 为 35。手机无需配置 OpenAI 密钥。
- 在命令行手动构建和运行本地单元测试时，可在仓库根目录使用以下命令。调试包生成在 `apps/orbit-mobile/android/app/build/outputs/apk/debug/app-debug.apk`。

```sh
cd apps/orbit-mobile/android
./gradlew :app:assembleDebug
./gradlew :app:testDebugUnitTest
```

## 第一次连接

1. 让手机和运行 Orbit Core 的电脑连入同一个 Tailscale 网络。在电脑的 Orbit 管理页生成配对邀请。
2. 打开手机的「设备管理」，点右上角加号或「添加第一台设备」。在「添加设备」里点「扫描二维码」，也可以粘贴完整的 HTTPS 配对链接后点「申请配对」。
3. 核对两端确认码，按需在电脑上授予权限并点「确认配对」。设备卡片会显示电脑名称、当前连接方式和这台电脑提供的助手。
4. 在「设置」→「通讯方式」里配置每台电脑。通常保留「智能选择」。手机与电脑在同一子网时优先局域网，外出使用 5G 时通过 Tailscale。「仅局域网」和「仅 Tailscale」也约束 SSH 和后台通知查询，指定路径不可用时不会切换到另一条。

配对后的设备身份与局域网 IP 分开保存。首次 SSH 连接时，在电脑上核对主机指纹，确认后再用密码登录。修改指纹前应先核实电脑端变更。

### SSH 连接与重试

「正在启动本机终端」期间，手机正在用系统 WebView 加载随包的 xterm.js，尚未连接电脑。启动超过 8 秒或脚本加载失败时，界面会提示重试并显示可读取到的 WebView 版本。此时切换网络无效，可以先更新 Android 系统 WebView。出现「正在通过局域网连接」或「正在通过 Tailscale 连接」后，才开始 SSH 连接。

连接失败后可直接点「重新连接」。点「修改配置」时，地址、端口和用户名不变就能沿用刚输入的密码。只有交互式终端连接成功后，才会在本机加密保存配置、密码和主机指纹。提前关闭 SSH 页面会丢弃本次未保存的输入，已有配置保持不变。

更新终端依赖时，先在 `apps/orbit-desktop` 按锁文件安装依赖，再从仓库根目录运行 `node apps/orbit-mobile/android/tools/sync-terminal-assets.mjs`。脚本将 xterm 和 FitAddon 转为旧版 WebView 可解析的语法，并同步样式及许可证。Android 工程直接使用这些本地资源。

## 从 iPhone 等设备拉取快捷提示词

1. 两端加入同一工作空间，共同连接至少一台支持拉取的 Orbit Core。保持两端 Orbit 在前台，无需开启共享剪贴板。
2. 在接收端打开「设置 → 快捷提示词 → 从其他设备拉取」，选择提示词最完整的设备，例如 iPhone。来源设备在工作空间同步时收到请求，核对请求设备和条数后点「允许一次」。
3. 安卓会显示两边的条数。点「备份并替换」后，本机按来源顺序保存整份列表，来源设备不变。之后两端独立编辑。可在同一页面「恢复上次备份」，恢复前也会备份当前列表。

只传标题和正文，最多 1000 条，合计不超过 512 KiB。空列表、拒绝、取消、超时或传输失败都保留本机内容。接收端最多等待 90 秒。来源管理和请求处理见 [QuickPromptTransfer.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPromptTransfer.kt)，交互见 [QuickPromptSync.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPromptSync.kt)。

## 新对话默认设置

主动改动模型、思考程度或速度时，安卓会按助手记住本机当前整组选择。空闲时等电脑确认，运行中为下一条消息选择时立即记住。重开历史对话沿用该对话自己的配置，历史回放、排队消息和撤回编辑都不会覆盖新对话默认值。操作批准仍按配对电脑和助手单独保存。

例如，先在对话 A 选择「低」，再在 B 改为「高」。返回 A 继续提问仍用「低」，新建 C 会用「高」。若随后在 A 主动改为快速，下一次新建使用 A 的模型、「低」和快速。旧版 Core 缺少部分新建参数时，客户端只在新对话首次取得写入权时尝试补齐。

## 聊天进度

Codex 运行时，每项操作在对话中占一行。点按可查看完整的公开标题，再点收起。进行中的工具显示对应动作，已结束的操作保留静态图标。没有工具在执行或等待时，按主机状态显示「正在思考」或「正在处理」，输出正文时隐藏这行。有执行计划时可单独展开。

客户端按 `beforeMessageId` 将操作放在对应的助手回复前。关联的回复还没到时，操作先留在末尾。进度不写入消息历史，不参与朗读。整轮结束后只保留默认收起的结果行，有记录和用时时显示「已完成 · 8 项操作 · 用时 38 秒」。点按可查看本轮记录。参见[手机交互预览](../design/codex-progress.html)。

## 共享剪贴板

「自动共享本机剪贴板」默认关闭，升级后也需主动开启。关闭时，回到前台或聚焦输入框不会触发 Orbit 读取本机剪贴板。仍可接收其他设备的预览，Orbit 内的复制按钮会直接共享符合条件的文字。

输入框上方已经显示的预览会在短暂断线时保留最多 8 秒，重连期间不能插入。连接恢复后可继续取用，新复制、清空或撤销授权会立即替换或移除旧预览。

打开「设置 → 共享剪贴板」，双方在「共享设备」中各自选中对方。默认「智能选择」优先使用局域网。点设备名称可独立选择「仅局域网」或「仅 Tailscale」。局域网自动发现，跨网时双方开启 Tailscale，任意一端填写对方的 Tailscale IPv4 即可。首次启用不自动发布旧内容。

在其他应用复制后，点「从本机共享 → 本机剪贴板」主动共享，也可点「选择文件」。开启自动共享后，Orbit 在前台监听新复制，回到应用时按系统复制时间检查，跳过早于当前共享项的内容。邀请链接到期时仅核对本次写入的随机标记，标记匹配才清除。

共享内容发布后 30 秒内，聚焦聊天输入框可自动预览。同一条内容在这台设备上最多提示一次。点「插入」将文字放入草稿，点「添加」加入图片或文件。提示收起或到期后可从「＋ → 共享剪贴板」手动取用。输入框中的灰字只显示助手建议，按空格可接受建议。超出聊天限制的文件在 1 GiB 以内仍可另存。[传输协议及人工检查](../architecture/orbit-clipboard.md)

## 安卓连接热点时排查工作空间

1. 保留已有授权，覆盖安装新版。让电脑继续联网，iPhone 用蜂窝数据开热点，安卓连接这个热点。两部手机都打开各自的 Tailscale。检查安卓 Tailscale 的应用分流设置，确保 Orbit 没被排除。
2. 安卓打开「设置 → 通讯方式」，找到邀请时用的那台电脑，点「连接诊断」。智能选择会分别检查局域网和 Tailscale，固定模式只检查指定路径。检测仅访问 `GET /orbit/ready`，不附带配对凭证，也不会改通讯方式。
3. 在外面，局域网连不上家里的电脑很正常。看 Tailscale 一行，HTTP 204 代表当时能连到电脑入口，无法据此判断加入授权是否完成。若失败，先点「复制诊断和提示词」，恢复网络后再粘贴到该电脑的 Orbit 对话。可以回家连 Wi-Fi 再测一次作对照。
4. 要验证完整加入流程，优先使用尚未加入的安卓设备。若复用当前安卓，先保存需要的本地资料。在安卓「设置 → 设备与授权 → 高级设置」退出工作空间会删除本机工作空间密钥、关联配对和对应缓存。再在 iPhone「设备与授权 → 我的客户端」移除对应旧安卓客户端，等电脑同步。保留 iPhone 管理身份。
5. iPhone 点「邀请客户端」，选权限，保持邀请页在前台。安卓扫新码，点「加入工作空间」。看到「电脑已收到申请」后，在 iPhone 上核对设备名称和权限，点「允许」。从生成邀请到确认加入共两分钟。若卡住，展开「加入诊断」复制报告。加入成功后刷新电脑的项目列表，检查实际连接路径。

诊断使用应用内的短期记录，不上传系统日志。连接检测结果在离开通讯方式页面后清除，最近一次加入诊断保留到新邀请或应用进程结束。报告包含时间、网络状态、连接阶段和错误类型，不含完整域名、IP、邀请码或密钥。

## 开发入口

[逐函数对照表](orbit-android-functions.md) 按 iOS 源文件分组。左右两列指向具体行号，覆盖 Swift 显式函数、手写初始化方法和 SwiftUI 的 `body`。行号变化后在仓库根目录运行 `python3 apps/orbit-mobile/android/tools/function_map.py` 即可更新。

| 场景 | Android 源码 | 关键行为 |
| --- | --- | --- |
| 首页、最近记录、项目 | [OrbitApp.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt) · [Devices.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt) · [Library.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt) | 手机三个标签。窗口宽度达到 600 dp 时使用抽屉侧栏，达到 960 dp 时改为常驻双栏。支持置顶、改名、拖动设备和按助手去重。 |
| 连接和数据 | [Connection.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt) · [ConnectionRouting.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt) · [Vault.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Vault.kt) | Android NSD 发现地址，局域网校验配对得到的公钥。读请求有重连预算，写请求不会因网络切换而自动重放。Android Keystore 保护加密文件所用的密钥。 |
| 对话、排队和恢复 | [Chat.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt) · [ChatView.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatView.kt) · [ChatTurn.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatTurn.kt) | 保留会话写入权、历史游标、回复增量、权限请求和未确认的消息。默认「立刻发送」，长按发送键可选择另一种方式。可用操作随 Core 能力和会话状态变化。 |
| 附件和预览 | [ChatAttachments.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt) · [ChatImages.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt) · [HTMLPreview.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/HTMLPreview.kt) | 系统相机、照片、文档、剪贴板、最近截图。重新编辑排队消息时验证附件摘要。项目 HTML 在独立 WebView 中离线预览。 |
| 语音、插件和快捷提示词 | [ChatDictation.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt) · [ReplyReader.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt) · [ChatPlugins.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatPlugins.kt) · [QuickPrompts.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt) | 点按录音，停止后转成草稿，也可选择转写后发送。支持朗读新回复、筛选和试听音色。输入区加号提供电脑支持的插件、方案模式和追求目标。 |
| 授权和用量 | [Workspace.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt) · [WorkspaceLink.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt) · [UsageSettingsView.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt) | 管理设备邀请、加密回执、逐电脑权限、名称和顺序同步。重置额度须在用户确认后才会提交。 |
| SSH | [SSHTerminal.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt) · [SSHTransport.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt) | JSch 负责 SSH，随包的 xterm.js 负责交互式终端。仅本地终端网页拥有输入输出桥接权限。 |

## 与 iOS 的差异

- **任务完成通知**。目前 Core 的远程推送通道为 APNs。Android 的 [CompletionNotifications.kt](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/CompletionNotifications.kt) 只跟踪本机已观察到的进行中任务，退到后台后由 WorkManager 查询电脑。系统省电、强制停止应用、网络中断或电脑休眠都可能导致通知延迟或缺失。未接入 FCM。默认隐藏详情。
- **语音**。优先复用已配对 Core 的转写和朗读接口。[转写配置](orbit-voice-transcription.md) 在电脑端完成。录音的本机识别需要 Android 13 以上且系统识别服务支持音频输入与中文离线识别。系统朗读使用这台 Android 设备的语音引擎。
- **界面和权限**。设备图标、插件资源和标签栏图形沿用 iOS 设计。字体、权限弹窗、文件选择器、键盘、菜单及部分图标使用 Android 实现。普通选图支持系统选择器。「最近截图」另需媒体读取权限，只查找最近两分钟内、当前设备允许读取的截图。
- **窗口及键盘**。平板可用 Ctrl 或 Meta 配合逗号打开设置、配合反斜杠切换侧栏。Ctrl/Meta + W 关闭对话，输入框内 Ctrl/Meta + Enter 发送。

## 建议的真机核对顺序

1. 同一台电脑、同一项目、同一条对话分别在两端打开。先对照浅色和深色下的设备卡、最近对话、项目行和空白输入框，再打开键盘、附件菜单和权限卡片。平板再核对竖屏、横屏和分屏。
2. 用测试会话检查流式回复、上滑暂停跟随、回到最新消息、长按切换发送方式、编辑排队附件和断线重连。确认重连后没有重复提交，已完成的回复没有重复朗读。
3. 分别检查同一 Wi-Fi、5G 加 Tailscale 和两种固定通讯方式。核对手机显示的实际路径、SSH 首次指纹确认、前后台切换以及通知点回原会话。
4. 需要时再用独立测试设备核对工作空间邀请、权限变更和离线重命名。验证「用量与限额」界面时可停在确认前，避免消耗可用重置次数。

[本地测试源码](../../apps/orbit-mobile/android/app/src/test/java/com/qmtdlt/orbit) 覆盖连接策略、读写重试边界、邀请加密、工具进度、队列、流式回复、最近记录和语音分段。源码对照与静态检查不能替代 Gradle 构建、单元测试或真机验证。
