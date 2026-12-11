# 在手机上跟读 PC 的 Codex 会话

在已配对的浏览器打开项目和会话，页面会自动跟读 Codex 已保存的提问和回复。停在页底会跟到最新消息，向上翻阅时会保留阅读位置。主机执行 Codex 操作，手机通过 Tailscale 私网 HTTPS 访问。网页配对使用浏览器的安全 Cookie；清除网站数据、更换浏览器或配对到期后需重新配对。

## 手机验收

1. 电脑打开 **http://127.0.0.1:47822/**，点击「生成配对二维码」。
2. 手机关闭 Wi-Fi，打开 5G 和 Tailscale，并加入电脑所在的 tailnet。用系统相机扫码，在浏览器填写设备名称并申请配对。
3. 比对两端显示的六位确认码，在电脑上点击「允许读取聊天」。在手机打开一个熟悉的项目和会话，核对至少一条自己的提问及一条 Codex 回复。二维码五分钟内有效，一次申请后即失效。
4. 在电脑的同一会话继续提问。手机保持页面打开，新问答保存后应自动出现。锁屏或断网期间再产生一轮问答，解锁联网后，核对这两轮问答的正文、条数和先后顺序。
5. 用同一浏览器重新打开手机地址，已配对设备应直接进入项目列表。在电脑点击「撤销访问」，打开的会话应在下次同步时清空并提示重新配对。手机无痕窗口也应要求配对。

电脑管理页只在本机回环端口开放。手机链接由电脑按照本机 tailnet 域名生成。浏览器应能正常验证 HTTPS 证书；如果网页打不开，先检查 Core、Tailscale、手机 VPN 状态、tailnet 访问策略及 HTTPS 证书。

## 启动与停止

本机 Windows 开发环境已安装 Go、Node.js 24、Codex 和 `@agentclientprotocol/codex-acp@2.13.0`。电脑重启后，在仓库根目录用 PowerShell 执行：

```powershell
.\services\orbit-core\Start-Orbit.ps1
```

保留该窗口，按 Ctrl+C 停止。脚本使用私网 Tailscale Serve 的 8443 端口，代理到本机 `127.0.0.1:47821`。PC 管理台使用独立监听器 `127.0.0.1:47822`。前台 Serve 进程结束后，属于它的映射随之移除。手机端无须安装 Orbit 客户端。Tailscale HTTPS 与 MagicDNS 应已在 tailnet 开启，首次申请证书可能需要等待。[Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve)

其他 Windows 主机可用 `-Go`、`-Node`、`-Adapter` 指定可执行文件和适配器入口，使用 `CODEX_PATH` 指向已登录的 Codex。适配器安装方法见 [P0 记录](../validation/orbit-acp-compatibility.md)。开发时在 `services/orbit-core/` 运行 `go test ./...`。

## 只读接口

以下接口均要求通过电脑批准的设备 Cookie，未配对返回 HTTP 401。

| GET 路径 | 返回内容 |
| --- | --- |
| `/v1/host` | 主机名、Agent、只读模式 |
| `/v1/projects` | 从 Codex 列表归集的项目及会话数 |
| `/v1/projects/{id}/sessions` | 项目下的会话，含标题、更新时间和会话 ID |
| `/v1/sessions/{id}/events` | 有序文字消息数组，字段为 `role` 与 `text` |

跟读页面向 `POST /v1/sessions/{id}/updates` 提交 `{"cursor":""}`，后续请求传回上次成功响应的 `cursor`。请求沿用设备 Cookie 和同源校验，只读取历史。响应的 `changes` 按消息首次出现的顺序排列，每项含 `id`、`role` 和 `text`。`append: true` 表示追加到同 ID 的文字，其余情况替换该消息正文。`reset: true` 表示本批是完整回放，应整体替换当前会话。游标仅随成功应用的批次前移，保存在当前页面内存中。

前台页面每次同步成功后等 3 秒再读。锁屏或进入后台时暂停，回到前台或重新联网时立即补读。临时读取失败后自动重试，间隔最长 15 秒。游标失效时 Core 从头重读，确认成功后才让页面替换内容。浏览器回收页面后也会从头读取。

Core 分页枚举 ACP 会话，用 Codex 适配器的 `_session/read` 预览已存历史。查询不会发送 prompt 或获取 Codex 写入锁。网页展示用户和助手的文本，工具调用、推理、图片和子会话事件不进入该数组。项目索引在内存缓存 30 秒，聊天正文按请求读取，不写入 Orbit 缓存。每次历史读取有超时与容量上限，失败时界面提示重试。[Codex ACP 只读接口](https://github.com/agentclientprotocol/codex-acp/blob/v2.13.0/docs/session-read.md)

本轮浏览器实现通过 Tailscale Serve 的受信 HTTPS 证书核验主机，以短期一次性邀请、PC 确认和可撤销的 Secure/HttpOnly Cookie 授权设备。服务端在当前用户配置目录 `Orbit/paired-devices.json` 持久化凭据摘要，凭据有效期为 30 天。原生端公钥绑定、发送消息、WSS 增量续接和审批属于后续阶段。

## 本轮实测范围

Windows 上使用 codex-acp 2.13.0 读取进行中的桌面会话，并用独立 Codex App Server 生成一条可对照的回复。写入端报告 384 次文字增量，Orbit 的只读端先读到提问，随后一次读到完整的 1,582 个字符。这条回复在整轮结束前已经可读。网页按 Codex 保存消息的节奏更新。

在独立端口和临时配对库上验证了真实 Core 与适配器。暂停读取期间通过 `codex exec resume` 在测试会话继续一轮，旧游标补回新问答，再读无重复。传入失效游标会返回完整回放，消息 ID、顺序和正文与增量合并结果一致。撤销后使用同一 Cookie 返回 401。

在 `services/orbit-core` 下运行 `go test ./...` 及 `node --test internal/core/mobile_test.cjs` 可执行回归测试。网页脚本测试模拟了锁屏、断网、恢复、过期响应晚到、切换会话和撤销。

重启本机 Core 后，原有 1 台设备的配对记录仍在，Tailscale Serve 的 8443 转发仍指向 Core。从 Windows 主机访问自己的手机域名时，8443 返回了局域网证书，域名校验失败。用户随后从已配对的手机成功打开新版页面。

2026-12-11，用户逐项确认三项真机验收通过：停留在会话时自动显示新问答，锁屏后解锁自动补齐，断网后恢复连接自动补齐。首次测试时手机仍显示旧版的「13 条文字消息，按时间顺序显示」。重新打开会话，看到「跟读中」后完成了上述验收。
