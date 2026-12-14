# 在手机上跟读和接续 PC 的 Codex 会话

在已配对的浏览器打开项目和会话，页面会自动跟读 Codex 已保存的提问和回复。停在页底会跟到最新消息，向上翻阅时会保留阅读位置。主机执行 Codex 操作，手机通过 Tailscale 私网 HTTPS 访问。网页配对使用浏览器的安全 Cookie；清除网站数据、更换浏览器或配对到期后需重新配对。

## 安装版 Orbit Core

在保存代码、运行助手的电脑上安装 **Orbit Core**。只用来远程连接的电脑安装 **Orbit Desktop** 即可。两者独立运行，只有 Core 提供常驻图标，关闭浏览器或退出 Desktop 不会停止 Core。

- Windows x64 运行 `Orbit-Core-windows-amd64.exe`，安装到当前用户的程序目录，自动启动。以后也可以从开始菜单打开。右下角通知区域可能把图标收在向上的小箭头里。
- macOS 13 及以上选择对应芯片的 `Orbit-Core-macos-arm64.dmg`（Apple 芯片）或 `Orbit-Core-macos-amd64.dmg`（Intel）。把 Orbit Core 拖入“应用程序”，再打开它。图标位于右上角菜单栏，无独立主窗口或 Dock 入口。
- 首次启动自动打开[设备管理页](http://127.0.0.1:47822/)。之后单击图标打开同一页面。右键点击图标（Mac 也可按住 Control 点按）查看状态、打开管理页、切换“登录时自动启动”、重启或退出。登录启动默认关闭，指登录电脑系统后启动，无需 Orbit 账号。若 macOS 要求批准，请在系统设置的登录项里允许。重启或退出可能中断正在执行的任务。
- 安装包内含 Node.js 和 codex-acp。请自行安装并登录所用的 Codex 或 Antigravity。连接 Tailscale，手机加入同一个网络。尚未连接时本机页面会显示引导，连接后自动刷新。首次使用如需允许 Tailscale Serve，请在本机管理页按提示操作。首次配对依赖 Tailscale HTTPS，配对后仍按设备设置选择局域网或 Tailscale。
- 已在运行开发版时，先按原方式停止旧实例，避免占用 47821 和 47822。安装版只管理自己启动的进程，优先复用指向本机 47821 的同域名 HTTPS 8443 映射，不替换其他转发。更换 Tailscale 域名或安装助手后可右键重启。Windows 日志在 `%APPDATA%\Orbit\launcher.log`，Mac 在 `~/Library/Application Support/Orbit/launcher.log`。
- 升级或卸载前先退出 Core。Windows 从“已安装的应用”卸载，Mac 可先关掉登录启动再移除应用。两端都保留用户配置和配对数据。下面的脚本用于开发或手工部署，无需和安装版同时启动。

## 手机验收

1. 电脑打开 **http://127.0.0.1:47822/**，点击「生成配对二维码」。
2. 手机关闭 Wi-Fi，打开 5G 和 Tailscale，并加入电脑所在的 tailnet。用系统相机扫码，在浏览器填写设备名称并申请配对。
3. 比对两端显示的六位确认码，在电脑上勾选所需权限，点击「确认配对」。在手机打开一个熟悉的项目和会话，核对至少一条自己的提问及一条 Codex 回复。二维码五分钟内有效，一次申请后即失效。
4. 在电脑的同一会话继续提问。手机保持页面打开，新问答保存后应自动出现。锁屏或断网期间再产生一轮问答，解锁联网后，核对这两轮问答的正文、条数和先后顺序。
5. 用同一浏览器重新打开手机地址，已配对设备应直接进入项目列表。在电脑点击「撤销访问」，打开的会话应在下次同步时清空并提示重新配对。手机无痕窗口也应要求配对。

电脑管理页只在本机回环端口开放。手机链接由电脑按照本机 tailnet 域名生成。浏览器应能正常验证 HTTPS 证书；如果网页打不开，先检查 Core、Tailscale、手机 VPN 状态、tailnet 访问策略及 HTTPS 证书。

## 在手机上继续对话

1. 首次配对可直接勾选「允许提问和执行任务」。未勾选时默认只能读取，之后可在管理端调整。更新过 Core 后，手机先刷新一次页面。
2. 打开目标对话即可输入。查看和写草稿不申请写入权。其他 Orbit 设备占用时，底部会提示并暂停发送，对方释放后自动恢复。电脑上的 Codex 或 CLI 仍占用时，可能直到发送才发现冲突。此时保留草稿，等电脑释放后再点「发送」，不会自动重发。
3. 输入一个容易核对的问题，点「发送」。回复会出现在同一段历史里。手机断网时，已经提交的提问继续执行。回执丢失时，回到该会话，按「重试同一条」使用原编号确认。待确认的正文和编号保存在这个标签页的 sessionStorage 中。
4. 返回列表或关闭网页后，在电脑重新打开原对话核对问答。Core 收到关闭请求后，空闲时立即释放，仍有任务时等回复、审批和队列处理完再释放。若浏览器被强制关闭或断网导致请求未送达，Core 仍会在写入器空闲且超过 5 分钟没有跟读或写入请求时自动释放，检查间隔为 10 秒。

电脑可随时关闭设备的提问权限或撤销配对。这会关闭该设备的写入适配器，可能中断进行中的回复。手机暂不提供工具授权弹窗，需要客户端批准的操作会被拒绝。

## 启动与停止

在已配置命令的 Windows 或 Ubuntu 主机上，打开终端输入 `orbit`。Core 没运行时会启动，已运行时会重启。看到就绪提示后可以关掉终端。只想停止就运行 `orbit -Stop`。**重启可能中断正在进行的任务**，建议等任务完成再操作。

### Windows

本机的 `orbit.cmd` 用 PowerShell 7 调用仓库脚本。没有快捷命令时，可在仓库根目录运行同一个脚本。

```powershell
.\services\orbit-core\Start-Orbit.ps1
```

脚本先构建本地源码，构建失败会保留原服务。构建成功后，脚本通知旧启动器停止 Core 和转发，等端口释放后在后台启动新版。对不支持停止通知的旧版，脚本会核对两个端口的进程、程序路径和所属用户。只有新 Core 接管两个端口、就绪接口返回 204 且 Tailscale 转发已注册，命令才会报告成功。日志在 `%LOCALAPPDATA%\Orbit\core\start-*.log`。

使用自己编译的命令行程序时，先用 `orbit -Stop` 停掉脚本启动的后台实例，再在包含脚本和程序的目录运行 `.\Start-Orbit.ps1 -CoreBinary .\orbit-core.exe`。指定 `-CoreBinary` 会在前台运行，保留窗口，按 Ctrl+C 停止。

手机默认通过 [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) 的 HTTPS 端口 8443 访问 `127.0.0.1:47821`，电脑管理页独立使用 `127.0.0.1:47822`。请先在 tailnet 开启 HTTPS 与 MagicDNS，首次申请证书可能需要等待。脚本只管理本次启动的进程，前台 Serve 退出时对应的映射随之移除。

Serve 进程退出时，脚本只重启转发，Core 和正在执行的会话继续运行。Core 异常退出时，脚本会先停止原转发，再重启 Core 和转发。两者分别按 1、2、4、8、16 秒的间隔最多重试 5 次，连续运行 60 秒后重置计数。转发重试耗尽时，脚本保留 Core 并记录警告。检查 Tailscale 后重新运行 `orbit`。启动检查不验证手机端的 TLS 连接。

如果 IIS 等本机服务也监听 8443，脚本会提示风险并保留默认端口。仅凭端口相同无法判断手机拿到的证书。若要隔离排查，可用 `orbit -HttpsPort 9443` 选择空闲端口。范围为 1 至 65535，排除本机后端的 47821 和 47822。脚本拒绝占用其他 Tailscale Serve 映射，也拒绝使用已被本机监听的非默认端口。**改端口会改变手机访问地址**，需要重新扫码配对，以后启动时也要传入相同端口。默认启动不改变现有配对。

本机 Windows 开发环境已安装 Go、Node.js 24、Codex 和 `@agentclientprotocol/codex-acp@2.13.0`。其他 Windows 主机可用 `-Go`、`-Node`、`-Adapter` 指定可执行文件和适配器入口，使用 `CODEX_PATH` 指向已登录的 Codex。适配器安装方法见 [P0 记录](../validation/orbit-acp-compatibility.md)。开发时在 `services/orbit-core/` 运行 `go test ./...`。

### Ubuntu

日常在任意目录运行 `orbit` 即可。命令从 `origin` 拉取最新的 `main`，在 `~/Orbit/services/orbit-core` 编译，切换版本后重启 `orbit-core.service`。命令会核对新进程实际运行的文件，并等待 `http://127.0.0.1:47821/orbit/ready` 返回 204。成功后可直接关闭终端。

命令只做快进更新。工作区有未提交的改动、分支分叉、拉取或编译失败时，保留正在运行的服务。切换后如果新版启动失败，命令会切回上一版本并尝试恢复服务。离线时用 `orbit restart` 重启已安装版本，用 `orbit stop` 停止。查看日志可运行 `journalctl --user -u orbit-core.service -n 30`。

在其他 Ubuntu 主机上配置时，需要先准备以下环境。

- 当前用户能在 `~/Orbit` 无交互读取 `origin/main`，并能调用 Git、Go、curl 和 flock。私有仓库可为每台电脑配置独立的只读部署密钥。Go 版本要求见 [go.mod](../../services/orbit-core/go.mod)。如需专用模块代理，在 `~/.local/share/orbit-core/goproxy` 写入一行代理地址。当前终端设置的 `GOPROXY` 优先。
- 已配置 `orbit-core.service` 用户服务。`~/.local/share/orbit-core/current` 是指向版本目录的符号链接，`releases/` 存放新旧版本。适配器和凭据放在版本目录之外。需要注销后继续运行时，用 `loginctl show-user "$USER" -p Linger` 确认 `Linger=yes`。
- 在仓库根目录运行 `bash services/orbit-core/orbit-linux.sh --install` 将命令安装到 `~/.local/bin/orbit`，确保该目录已加入 `PATH`。安装只复制命令。升级启动脚本时再执行一次安装命令。

Linux 使用 systemd 用户服务时，可将 Core 程序放在 `%h/.local/share/orbit-core/current/orbit-core`，把适配器单独放在 `%h/.local/share/orbit-core/codex-acp-2.13.0/`。此时 `ExecStart` 的末尾为 `-- /usr/bin/node %h/.local/share/orbit-core/codex-acp-2.13.0/dist/index.js`。升级 Core 切换 `current` 时，适配器路径保持不变。若日志显示 `session_create: agent closed stdout before response`，先核对服务实际使用的入口文件是否存在、可读，再检查 Codex CLI 路径和登录状态。

## 只读接口

以下接口均要求通过电脑批准的设备 Cookie，未配对返回 HTTP 401。

| GET 路径 | 返回内容 |
| --- | --- |
| `/v1/host` | 主机名、Agent、设备标识、访问模式 |
| `/v1/projects` | 各助手从自己的会话目录和手动添加的目录归集的项目及会话数 |
| `/v1/projects/{id}/sessions` | 项目下的会话，含标题、更新时间和会话 ID |
| `/v1/sessions/{id}/events` | 有序文字消息数组，字段为 `role` 与 `text` |

跟读页面向 `POST /v1/sessions/{id}/updates` 提交 `{"cursor":""}`，后续请求传回上次成功响应的 `cursor`。请求沿用设备 Cookie 和同源校验，只读取历史。响应的 `changes` 按消息首次出现的顺序排列，每项含 `id`、`role` 和 `text`。`append: true` 表示追加到同 ID 的文字，其余情况替换该消息正文。`reset: true` 表示本批是完整回放，应整体替换当前会话。游标仅随成功应用的批次前移，保存在当前页面内存中。

前台页面每次同步成功后等 3 秒再读。锁屏或进入后台时暂停，回到前台或重新联网时立即补读。临时读取失败后自动重试，间隔最长 15 秒。游标失效时 Core 从头重读，确认成功后才让页面替换内容。浏览器回收页面后也会从头读取。

Core 分页枚举 ACP 会话，用 Codex 适配器的 `_session/read` 预览已存历史。查询不会发送 prompt 或获取 Codex 写入锁。网页展示用户和助手的文本，工具调用、推理、图片和子会话事件不进入该数组。项目索引在内存缓存 30 秒，聊天正文按请求读取，不写入 Orbit 缓存。每次历史读取有超时与容量上限，失败时界面提示重试。[Codex ACP 只读接口](https://github.com/agentclientprotocol/codex-acp/blob/v2.13.0/docs/session-read.md)

Codex 目录刷新和历史跟读分别保留一个可复用的只读适配器，空闲 5 分钟后释放。首次访问或长时间闲置后需要重新启动适配器。复用时若适配器进程已退出或通信协议出错，Core 用新进程重新读取一次。取消请求或遇到业务错误时不会走这条重试路径。

浏览器通过 Tailscale Serve 的受信 HTTPS 证书核验主机，以短期一次性邀请、PC 确认和可撤销的 Secure/HttpOnly Cookie 授权设备。服务端在当前用户配置目录 `Orbit/paired-devices.json` 持久化凭据摘要及设备发送权限，凭据有效期为 30 天。电脑管理页通过本机接口 `POST /prompt-permission` 提交设备 `id` 和布尔字段 `allow`。手机从跟读响应的 `writer` 字段获取自己的接手状态。[接手与发送接口](../../packages/orbit-contracts/openapi/mobile-handoff.yaml) · [请求样例](../../packages/orbit-contracts/fixtures/mobile-handoff.json)

## 本轮实测范围

Windows 上使用 codex-acp 2.13.0 读取进行中的桌面会话，并用独立 Codex App Server 生成一条可对照的回复。写入端报告 384 次文字增量，Orbit 的只读端先读到提问，随后一次读到完整的 1,582 个字符。这条回复在整轮结束前已经可读。网页按 Codex 保存消息的节奏更新。

在独立端口和临时配对库上验证了真实 Core 与适配器。暂停读取期间通过 `codex exec resume` 在测试会话继续一轮，旧游标补回新问答，再读无重复。传入失效游标会返回完整回放，消息 ID、顺序和正文与增量合并结果一致。撤销后使用同一 Cookie 返回 401。

在 `services/orbit-core` 下运行 `go test ./...` 及 `node --test internal/core/mobile_test.cjs` 可执行回归测试。网页脚本测试模拟了锁屏、断网、恢复、过期响应晚到、切换会话和撤销。

重启本机 Core 后，原有 1 台设备的配对记录仍在，Tailscale Serve 的 8443 转发仍指向 Core。从 Windows 主机访问自己的手机域名时，8443 返回了局域网证书，域名校验失败。用户随后从已配对的手机成功打开新版页面。

2026-12-11，用户逐项确认三项真机验收通过：停留在会话时自动显示新问答，锁屏后解锁自动补齐，断网后恢复连接自动补齐。首次测试时手机仍显示旧版的「13 条文字消息，按时间顺序显示」。重新打开会话，看到「跟读中」后完成了上述验收。

同日在独立端口和临时设备库中，用 HTTP 客户端验证了接续提问。电脑占用时接手返回 409，手机仍能跟读。电脑退出后，获准设备接手并发送一轮问答；另一台获准设备无法代发或交还。交还后电脑立即恢复原会话。再次接手并以原编号重试，得到同一消息 ID，原历史仍只有两轮问答。关闭发送权限后写入返回 403，撤销配对后返回 401。网页脚本测试覆盖了回执丢失后的同编号重试。实体手机发送与交还仍待验收。

### 在同一台主机使用 Antigravity

Orbit Core 启动时先从 PATH 查找 `agy`。如果找不到，Windows 会再检查 `%LOCALAPPDATA%\agy\bin\agy.exe`，各平台最后检查用户目录下的 `.local/bin/agy`。直接运行 Core 时，也可以在 `--` 前传入 `-antigravity <可执行文件路径>`，或用 `-antigravity off` 关闭接入。CLI 使用运行 Core 的系统用户的登录状态。

安装 CLI 后重启 Core。启动日志出现 `Antigravity ACP enabled` 和可执行文件路径时，在 iOS 设备页下拉刷新即可显示图标，无需重新配对。如果日志显示 `agy not found`，请检查运行 Core 的用户及安装路径。

在 iOS 的设备页选择「Antigravity」。项目来自 `agy acp` 分页返回的会话工作目录，以及通过该助手页面右上角「+」手动添加的目录。手动选择的目录按助手保存在主机的 `projects.json`，没有会话时也能显示。同一路径由两个助手分别使用时，各自显示自己的会话数。Codex Desktop 的无项目聊天目录过滤只作用于 Codex。读取和提问沿用现有的设备配对权限。

如果桌面上的目录缺失，先确认 Core 使用同一系统用户和 Antigravity 登录状态。只有带绝对路径 `cwd` 的已枚举会话才会生成项目。只在桌面打开过的文件夹可以用「+」添加。在 `services/orbit-core` 下运行以下命令，可查看适配器为指定目录返回的会话数。将路径替换为缺失项目的绝对路径，使用与 Core 相同的 `agy` 可执行文件。

```sh
go run ./cmd/orbit-acp-probe -protocol 1 -cwd "/项目的绝对路径" -- agy acp
```

两个助手中只有一个读取失败时，Core 保留该助手手动添加的目录，并在 `/v1/conversations` 的 `unavailableAgents` 中标明无法列出会话的助手。另一个助手的项目和对话正常返回。Antigravity 的读取时限为 15 秒。助手恢复后刷新列表即可重新读取历史。

Core 通过 ACP v1 的 `session/list`、`session/load`、`session/new` 和 `session/prompt` 访问 Antigravity。一次提问结束后才会投递下一条。发送过程中 Core 意外退出时，重新进入会话会看到「投递未确认」，可核对已有回复再决定是否重试。

### 聊天命令

更新电脑端 Core 和客户端后，在聊天输入框开头输入 `/` 查看命令。接手前先按助手类型给出候选项，接手后以当前会话提供的能力为准。普通路径、正文中间的斜杠和技能引用沿用原有发送方式。

| 输入 | 行为 |
| --- | --- |
| `/compact` | 请求助手压缩上下文，保留聊天历史。Codex 单独发送，Antigravity 可在后面附加下一条问题。压缩结果以助手上报的事件为准。 |
| `/plan` 或 `/plan 梳理登录流程` | 单独发送切换方案模式。带内容时开启方案模式并提交任务，可带附件。命令等当前轮结束再按排队顺序执行。 |
| `/goal 完成登录改造并列出验证结果` | 设置目标。Codex 返回目标状态时可查看详情，按支持情况暂停、恢复或确认清除。暂停目标后，正在进行的回复可以继续。 |
| `/btw 这个参数是什么意思？` | 从当前对话另开旁问，可收起、追问、单独停止或清空。只接收文字。 |
| `/review` | 请助手审查代码。 |
| `/status` | 查看会话状态。Codex 的最近一次结果保留在当前接手期间，直到再次查询或交还。 |

旁问第一次提问时创建分支，后续追问沿用该分支。停止后再提问会重新创建分支并带上面板中保留的问答。交还或撤销权限时 Core 释放分支并清理内存。助手端的保存方式有区别。

- Codex 使用 App Server 的临时分支和只读沙箱。电脑需要有可用的 `codex` 命令或设置 `CODEX_PATH`。主对话尚未保存或版本不支持临时分支时，旁问可能无法创建。
- Antigravity 使用 ACP 的 `session/fork`，可能在助手历史中留下分支。Orbit 要求助手只读回答，切回默认模式并拒绝旁问的权限请求，无法提供 Codex 同等的只读沙箱。清空面板不会删除助手保存的分支。

接口见[接手与发送接口](../../packages/orbit-contracts/openapi/mobile-handoff.yaml)。`/v1/host` 的 `slashCommands` 为 `"1"` 时支持新版命令，接手后从 `live.commands` 获取可用项。旁问和目标控制分别走 `side`、`goal`，不加入普通消息队列。指向同一主对话的设备仍需正常接手。

### 下一句建议

Codex 正常回复结束后，适配器会根据当前会话异步生成下一句建议。有建议时，手机在空输入框中显示灰字。按空格可填入草稿，再手动发送。开始输入自己的内容就会忽略本轮建议。

Core 使用 codex-acp 的 Air 扩展接收建议，无需安装额外模型。计划模式和未返回建议的轮次显示普通占位文本。Antigravity 暂不生成建议。
