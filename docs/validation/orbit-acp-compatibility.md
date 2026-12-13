# Orbit ACP Probe · 已有会话兼容性

**2026-12-11，Windows 本机实测。** Codex 和 Antigravity 都能通过 ACP 列出已有会话，按原 ID 和工作目录重新打开一个历史样本，并回放消息。每个 Agent 各选一个样本，各用三个独立进程重复恢复，三次均成功。两者需要不同的恢复方法。

| 观察项 | Codex | Antigravity |
| --- | --- | --- |
| 运行入口 | Node.js 24.24.0 运行 `@agentclientprotocol/codex-acp@2.13.0`，`CODEX_PATH` 指向本机 `codex-cli 0.174.0-alpha.17` | 本机 `agy 1.5.28`，启动参数为 `acp` |
| 握手 | 请求 ACP 2，协商为 2，宣告 `capabilities.session` | 请求 ACP 2，协商为 1，宣告列表和加载能力 |
| 发现 | 不限项目，首次 3 页、72 个不同 ID；恢复轮次 3 页、73 个。列表是当时的快照 | 不限项目，1 页、11 个不同 ID。官方 CLI 同期列出 14 个，ACP 的 11 个 ID 均在其中 |
| 样本来源 | 所选 ID 也出现在本机 Codex App Server 的 `thread/list` 中 | 所选 ID 同时出现在 `agy conversations list` 和 ACP 列表中 |
| 打开原会话 | `session/resume`，带 `replayFrom: {"type":"start"}` | `session/load`，使用原 ID 和规范化后的 Windows 工作目录 |
| 每次回放 | 20 条目标会话更新，其中 6 条消息类更新，并收到 `replay_complete` | 115 条目标会话更新，其中 26 条消息类更新，随后收到成功响应 |

“消息类更新”是通知数，一条消息可能分成多次更新。计数只包含目标会话在恢复响应前发来的通知。首轮两个样本都来自已有历史，验证了原 ID 重开、回放和适配器进程重启。下节单独记录 Codex 接续提问的实测。工具审批、取消与主机重启仍待验证。

## Codex 原会话接续提问

2026-12-11，在 Windows 上使用 `codex-cli 0.177.0-alpha.2.1`、Node.js 24.24.0 和 codex-acp 2.13.0 补测。每个写入目标均来自本次在临时目录新建的专用会话。电脑端分别使用独立的 Codex App Server 和实际的 `codex exec`。另一进程通过 ACP 模拟 Orbit 发送端，第三个进程用 `_session/read` 核对同一 ID 的已保存问答。

| 电脑端状态 | ACP 接续结果 |
| --- | --- |
| App Server 已答完，原会话仍加载 | 能读取完整问答。`session/resume` 返回 `-32600`，错误数据的 `reason` 为 `thread_active_writer`。 |
| App Server 正在输出 | 收到第一个文字增量后尝试接手，得到同一错误。电脑原回合继续并正常完成，最终标记可读。 |
| 同一 App Server 打开另一会话，仍保留原会话 | 恢复原 ID 仍返回 `thread_active_writer`。 |
| App Server 空闲时取消原会话订阅，进程继续运行 | `thread/unsubscribe` 返回 `unsubscribed`。在 0、2、10、30 秒时，`thread/loaded/list` 仍含原 ID，接手被拒绝。第 65 秒再次采样时原 ID 已卸载，ACP 接手成功。释放发生在最后两次采样之间，65 秒仅为本次采样时间。 |
| 实际 CLI 执行期间及退出后 | 收到 `turn.started` 后接手被拒绝。CLI 完成回合并正常退出后，恢复原 ID 成功，ACP 追加的新问答与 CLI 的问答按顺序出现在同一历史中。 |
| 官方 App Server 在空闲时直接正常退出 | 退出前接手被拒绝，退出后的首次恢复成功。独立回放确认了同一 ID 下的两轮完整问答。 |
| ACP 发送端交还会话 | 在直接退出的样本中，调用 `session/close` 后保留适配器进程，电脑立即恢复仍报有活跃写入者。该写入适配器退出后，电脑用原 ID 恢复成功。 |

当时的手机原型由「接着问」触发 `session/resume`。现行客户端在发送或使用会话设置等操作时按需申请写入权，普通浏览继续走 `_session/read`。遇到 `thread_active_writer` 时继续跟读，保留草稿，待电脑释放会话后由用户重试。这些测试使用协议客户端，实体手机此前验收的是只读功能。桌面界面切换标签、关闭窗口时是否会卸载会话，仍需与具体客户端行为对应。

用户在真实 CLI 执行 `/new` 后，手机再次接手曾短暂收到占用提示，随后成功。用专用会话从 HTTP 接口复测，在 App Server 打开另一对话并取消原订阅后，约第 61 秒仍返回 `thread_active_writer`，到第 74 秒已完成接手和交还。等待期间原会话始终可读。网页脚本回归覆盖了自动重试后打开输入框、取消、切后台、超时，以及其他 409 冲突不会触发重试。该时长是协议测试样本，实际 CLI 的释放时间可能不同。

**返回电脑与断线重试。** 在上述取消订阅的样本中，ACP 用同一 `idempotencyKey` 重发一次相同的 `session/prompt`，两次得到相同的 `messageId`。关闭并重启写入适配器，恢复原 ID 后再次提交相同键和正文，仍返回同一消息 ID。独立回放确认原桌面问答与新增问答共四条。随后关闭写入适配器，由新的官方 App Server 恢复原 ID，追问「上一条回复的代号」得到正确答案。最终六条消息逐项匹配预期。该样本覆盖已落盘消息的重试。

复测时可在临时工作目录通过 `thread/start` 创建测试 ID，使用 `turn/start` 发送仅需文字回复的标记。电脑忙时以 `item/agentMessage/delta` 为采样起点，空闲时以同一回合的 `turn/completed` 为起点。在独立的 ACP v2 进程调用 `session/resume`，传入该 ID、原目录、空的 `mcpServers` 与 `replayFrom: {"type":"start"}`。恢复成功后调用 `session/prompt`，用独立读进程回放比对消息；仅收到发送回执不足以判定一轮问答完成。

## 对 Orbit Core 的影响

- **按握手能力选择恢复方法。** 本次 Codex 的 ACP v2 需要显式请求从头回放才能读取历史。Antigravity 的 ACP v1 使用 `session/load`；该路径以 RPC 成功响应结束，本次未出现 v2 的回放完成标记。[ACP v1 会话加载](https://agentclientprotocol.com/protocol/v1/session-setup) · [ACP v2 会话恢复](https://agentclientprotocol.com/protocol/v2/session-setup)
- **保留列表覆盖差异。** Antigravity 有 3 个 CLI 会话未出现在 ACP 列表中，本次没有查明原因，也没有验证这 3 个能否通过已知 ID 打开。客户端的数量应标为“此 Agent 通过 ACP 返回的会话数”。
- **在主机上解释工作目录。** 本机 Antigravity 返回形如 `/C:/project` 的路径。探针在 Windows 上只对这类盘符绝对路径移除开头的斜杠，再检查目录是否存在，向 Agent 提交本地路径。直接按原字符串检查会漏掉可恢复样本。

## 复现

测试主机为 Windows 10 Pro 22H2（build 19045）、amd64，使用 Go 1.27.5 构建。进入 `services/orbit-core/` 后执行 `go test ./...`。下例为 PowerShell，使用当前 Windows 用户已有的 Agent 登录和会话历史。

```powershell
$go = (Get-Command go.exe -ErrorAction SilentlyContinue).Source
if (!$go) { $go = "$env:LOCALAPPDATA/Orbit/dev-tools/go1.27.5/go/bin/go.exe" }
& $go build -o "$env:TEMP/orbit-acp-probe.exe" ./cmd/orbit-acp-probe
$probe = "$env:TEMP/orbit-acp-probe.exe"

# Codex 使用本机 codex.exe 和单独目录中的固定版本适配器。
$toolsDir = Join-Path $env:LOCALAPPDATA 'Orbit/dev-tools/codex-acp-2.13.0'
npm install --prefix $toolsDir @agentclientprotocol/codex-acp@2.13.0
$adapter = Join-Path $toolsDir 'node_modules/@agentclientprotocol/codex-acp/dist/index.js'
$codex = (Get-Command codex.exe -ErrorAction SilentlyContinue).Source
if (!$codex) {
    $codex = (Get-ChildItem "$env:LOCALAPPDATA/OpenAI/Codex/bin/*/codex.exe" -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
}
if (!$codex) { throw '请将 $codex 设为要验证的 codex.exe 的完整路径' }
$env:CODEX_PATH = $codex
$node = "$env:USERPROFILE/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/bin/node.exe"
if (!(Test-Path $node)) { $node = (Get-Command node.exe).Source }  # 其他主机使用 Node.js 24
& $probe -candidates -- $node $adapter
& $probe -candidates -- agy.exe acp
```

本次使用的便携 Go 位于 `%LOCALAPPDATA%/Orbit/dev-tools/go1.27.5/go/bin/`，探针二进制位于 `%LOCALAPPDATA%/Orbit/dev-tools/orbit-acp-probe.exe`。本机默认 Node 是 16，实测使用 `$env:USERPROFILE/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/bin/node.exe` 作为上例的 `$node`。

从各自列表中选一个已结束、`directoryExists` 为真的历史会话，将它的 `key` 填入对应命令。每次调用都会启动新的 Agent 进程，因此重复同一条命令可复测同一 ID。默认只输出汇总，`-candidates` 另外输出本地选择键、更新时间和目录可用性。

```powershell
& $probe -restore '<Codex 候选 key>' -- $node $adapter
& $probe -restore '<Antigravity 候选 key>' -- agy.exe acp
```

如已有从官方客户端取得的原始 ID，可将其放入当前进程的 `ORBIT_SESSION_ID`，用 `-known-id -cwd <原目录>` 单测恢复。这个模式跳过列表，结果应单独记录。原始 ID、路径、标题、选择键和回放正文均未写入本报告。

看结果时，`restore = not_attempted` 表示只查了列表。对本次有消息的历史样本，`restore = accepted` 且 `targetMessageUpdates > 0` 表示 Agent 已打开所选会话并回放消息。探针只统计回放，不会向历史会话发送新指令。
