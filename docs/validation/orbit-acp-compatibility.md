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

“消息类更新”是通知数，一条消息可能分成多次更新。计数只包含目标会话在恢复响应前发来的通知。两个样本都早于本次验证，测试中未新建会话或发送 prompt。结果覆盖原 ID 重开、消息回放和适配器进程重新启动后的复现。恢复后继续一轮对话、工具审批、取消、主机重启及正在运行的官方会话接管仍待验证。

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
