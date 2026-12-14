# Orbit 后端缺陷与性能审查

## 2026-12-14 移动端对照总结

首轮覆盖 Core、iOS 和 PC，共 **14 项功能问题、10 项性能问题**。影响最大的是正常续期丢失本地资料、排队消息使用了别条消息的配置、断线后无法确定消息是否已经交付。性能改动集中在减少队列落盘时的相互等待、重复读取历史和重复传输未变化的数据。

本次追加 Android 非 UI 对照。在原编号下补齐 **8 项功能问题、4 项性能问题** 的客户端处理，部分问题共用同一处改动，不另计缺陷总数。

| 原编号 | Android 对照结果与改动 | 重点回归 |
| --- | --- | --- |
| B01 | 工作空间成员收到 401 时曾删除缓存、待确认消息和 SSH 配置。现在[先隔离本机记录](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt)，[续期](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt)核对工作空间、成员、电脑、地址和 Core 确认的原票据摘要。更换写权限时隔离待发消息和批准偏好。 | 自然过期、续期响应丢失后重启、暂停共享、只读后再授权。固定连接模式不能换路线。 |
| B02、B10 | [排队设置](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt)原先只补了批准方式，取回编辑还会丢失发送方式。现在按需保存模型、思考程度、速度和操作批准。[正常取回与断线恢复](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt)都使用这条消息自己的设置，发送前校验，不改下一条的选择。 | B、C 分别用不同配置，取回 B 只改正文，再发 C。切换模型后还要检查选项兼容性。 |
| B03、B04 | [首条消息和重试](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt)遇到目录暂时不可见时，保留原请求编号，最多核对 9 次，累计等待约 60 秒。手动重试先查回执和队列，已接收就结束确认，已撤回则停止重试。 | 发送后断网、Core 重启、目录晚出现、另一端撤回后原设备重试。确认只投递一次。 |
| B07 | [恢复的队列](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt)即使暂时没有写入租约也能核对。用户操作时再接手，并复核目标消息仍可操作。恢复的队首保持暂停。 | 只打开会话、进入设置、取回、撤回、明确重试队首。 |
| B09、F10 | [会话读取](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SessionUpdates.kt)支持最近历史窗口。确实超限时保留缓存和游标，仅查询队列状态。聊天、[列表](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt)和[后台通知](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/CompletionNotifications.kt)都减少重复传输。聊天只复用相同租约和版本的快照，旧 Core 拒绝版本字段时仅带游标重试一次。 | 历史截断、413、队列清空、切换租约、后台完成通知及 Core 降级。 |
| B14、F05 | [目录刷新](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt)原先会整份覆盖。现在仅保留本次不可用助手的旧项目和会话，优先采用服务端明确返回的隐藏状态。部分结果的缓存有效期从 30 秒缩短到 5 秒。 | 一个助手超时，另一个成功返回空目录。超时一侧恢复后确认旧记录被正确替换。 |
| F08、F09 | Android 已复用附件编码并在后台写盘。[发送和实时回复](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt)补上后台计算图片摘要、已保存消息重试免重复写盘、失败时保护后续输入。流式正文按新分块累计 UTF-8 字节数，避免每轮重新编码全文。 | 带大图发送、磁盘空间不足时继续输入、快速关闭重开、中文及表情跨分块、切换回合。 |

**其他编号**　B05、B08、B13 以及 F01、F02、F04 的主要改动在 Core，安卓直接受益。安卓[取回附件](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatQueue.kt)已有摘要校验。B06、B11、B12、F03、F06、F07 涉及 PC 的编辑副本、草稿索引、后台标签页或连接实现。安卓已有独立的会话生命周期和 [SSH 选路](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt)，本次未移植 PC 专用逻辑。

**上线与验证**　先更新 Core，再更新 Android。旧 Core 无法证明授权连续时，不继承旧配对数据。旧版已经清掉的本地记录无法恢复。写盘失败且已有后续输入时，原消息只在内存中保留，退出应用前需重试保存。已补充 [7 个安卓回归用例](../../apps/orbit-mobile/android/app/src/test/java/com/qmtdlt/orbit/MobileRecoveryTest.kt)，通过 Kotlin 源码静态类型检查。未构建、运行测试、真机联调或实测性能。

## 2026-12-14 功能修复进展

**B01–B13 已修改代码，B14 已在性能优化阶段处理。** 下方记录的是静态核对结果。构建、回归、设备联调和性能测量均未执行。原始审查保留问题触发条件和修改前的证据。

| 编号 | 处理方式和源码入口 | 重点回归场景 |
| --- | --- | --- |
| B01 | [Core 续期](../../services/orbit-core/internal/core/workspace.go#L323)核验同一成员、工作空间、电脑和连续写权限，再复用设备 ID 与授权编号。[iOS](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L446) 和 [PC](../../apps/orbit-desktop/src/space.ts#L239) 在 401 后隔离工作空间记录，确认原票据摘要才恢复。 | 自然过期、续期响应丢失、续期碰上旧租约、移除成员、降权再授权和跨设备归档。 |
| B02 | [Core](../../services/orbit-core/internal/core/outbox.go#L663) 先校验附件，再保存原配置并应用设置。失败时回滚，无法确认时保留恢复记录，后续消息必须先通过恢复校验。[PC](../../apps/orbit-desktop/src/outgoing.ts#L30) 与 [iOS](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L73) 在可能受前一条影响时按条保存选项。 | B 的附件丢失、模型切换后其他选项不兼容、回滚期间断线，检查 C 实际使用的批准方式。 |
| B03 | 同步发送和队列发送都在[调用助手前](../../services/orbit-core/internal/core/outbox.go#L731)记录尝试。回执中断后[查询实际目录](../../services/orbit-core/internal/core/create.go#L170)和历史，保留原请求编号。 | 首条消息写入后断开、空会话释放、目录延迟出现。 |
| B04 | [撤回](../../services/orbit-core/internal/core/outbox.go#L427)与编号留存一次落盘。30 天内同号重发返回 409 和 `request_withdrawn`。编辑后使用新编号。 | 重试晚于撤回、重新接手、重复撤回。 |
| B05 | [等待启动计时](../../services/orbit-core/internal/core/writer.go#L240)独立于回执。回显后 75 秒仍未启动时，由下一轮巡检释放写入器。已确认回执保留，未确认项待核对。 | 有回执和无回执的停滞、长工具调用、等待审批、正常跨回合。 |
| B06 | [PC 编辑核对](../../apps/orbit-desktop/src/outgoing.ts#L51)跟踪取回之后的改动，只清除确认未修改的副本。无法判断的旧副本保留。 | 移除请求丢失后改文字、加附件、改设置，重启再核对原队列或回执。 |
| B07 | [独立状态查询](../../services/orbit-core/internal/core/recovered.go#L18)和 `updates` 均能读取原授权的持久队列。重新接手时暂停恢复的队列，使用现有的重试操作确认队首后才继续。 | 重启后先阅读、再打开设置、撤回队首、手动恢复，确保后续失败项仍然暂停。 |
| B08 | [同步文本发送](../../services/orbit-core/internal/core/writer.go#L395)复用队列的持久投递标记和回执。Antigravity 被挤出最近 128 条的回执在本地再保留 30 天供查重。 | 丢失确认后换租约、重启、再发送 128 条后原号重试，均不应再次调用助手。 |
| B09 | [最近历史](../../services/orbit-core/internal/history/window.go#L20)在完整重放超过 5 万条或正文超过 16 MiB 后保留最多 512 条和 2 MiB 正文，用游标继续同步。无法恢复时返回 413 和 `history_limit`，两端改查写入状态。 | 恰好达限、超过一条、超长中文单条、游标失效和无可用游标。 |
| B10 | [iOS 编辑副本](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L276)保存原设置及发送方式。恢复后只对这条消息生效，[重发前](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1236)核对支持的选项。 | B 和 C 使用不同模型，正常取回和断线恢复后分别只修改 B 的正文。 |
| B11 | [PC 首条草稿索引](../../apps/orbit-desktop/src/workspace.ts#L291)独立于在线目录。原空会话失效时，先排除已提交或待核对的任务，用户确认后[将草稿转到同一项目的新会话](../../apps/orbit-desktop/src/session.ts#L531)，不会自动发送。 | 带附件草稿关窗、刷新、重启，核对新会话写盘失败时原件仍在。 |
| B12 | [PC SSH](../../apps/orbit-desktop/src-tauri/src/core_api.rs#L430) 在智能模式先探测局域网 SSH 端口。网络不可达或超时才换路线，OpenSSH 仅启动一次。 | 手动地址失效、Core 离线但 SSH 可达、固定模式、指纹或认证失败。 |
| B13 | [Core 文件附件](../../services/orbit-core/internal/media/files.go#L115)在缓存复用和交付前校验摘要。每条消息使用独立文件副本，同一请求重试沿用相同路径，重新上传原件可修复损坏的缓存。 | 同长度替换缓存、两个任务修改同名文件、历史中的附件名和跨会话隔离。 |

**升级注意**　建议先升级 Core，再更新两端。[工作空间续期](../development/orbit-workspace.md)依赖新版协议，独立配对和管理端不自动继承。已被旧版清掉的数据无法重建。PC 新索引从新版保存开始生效，升级前已失去会话 ID 的草稿无法自动定位。Core 为文件附件保留任务副本，会增加磁盘占用。

**回归源码**　已补充 [Core 队列](../../services/orbit-core/internal/core/recovered_test.go)、[工作空间续期](../../services/orbit-core/internal/core/workspace_test.go#L307)、[超大历史](../../services/orbit-core/internal/history/window_test.go)、[附件](../../services/orbit-core/internal/media/store_test.go#L85)、[iOS](../../apps/orbit-mobile/ios/OrbitTests/OfflineCacheTests.swift) 和 [PC](../../apps/orbit-desktop/tests/outgoing.test.mjs) 用例。静态检查覆盖 TypeScript 类型、Swift 语法、Go 和 Rust 格式、接口 YAML 以及差异空白。

## 2026-12-14 性能优化进展

**F01–F10 已落到代码，实际收益待测。** 这轮同时处理了 B14 中部分刷新覆盖离线索引的问题。B01–B13 的修复见上表。下方原始审查保留改动前的代码位置和开销估算。

| 编号 | 改动和源码入口 | 回归时重点观察 |
| --- | --- | --- |
| F01 | [Core 队列](../../services/orbit-core/internal/core/outbox.go#L97)按会话串行读写。落盘时释放全局锁，写入成功才发布队列版本、返回 202。 | A 落盘慢时 B 的延迟。同一会话并发撤回、重试和接手后的顺序。 |
| F02 | [Antigravity 历史](../../services/orbit-core/internal/history/antigravity.go#L342)未变化且游标相同时直接返回空增量。历史变化后在会话锁外计算哈希。 | 空查询的 CPU 和分配量。修改、回滚后的游标。 |
| F03 | [PC 同步](../../apps/orbit-desktop/src/session.ts#L604)在后台空闲 15 秒后停止续发请求。回到前台先核对租约再允许发送。待审批、排队、未确认发送和需要保留首条草稿的会话继续跟踪。[Core](../../services/orbit-core/internal/history/agents.go#L257)合并同一 Antigravity 会话的并发加载。 | 打开多个标签后静置 10 分钟，记录请求数、适配器启动数及任务完成通知。 |
| F04 | [历史分块](../../services/orbit-core/internal/history/codex.go#L536)按消息复用字符串缓冲区，完整替换时重建。 | 长回复累计分配量。新分块不能修改已经发出的快照。 |
| F05、B14 | [目录刷新](../../services/orbit-core/internal/history/display.go#L101)按助手合并请求。等满 1.5 秒且至少一侧成功时可先返回部分结果，失败退避 5 秒。归档单独分配并发名额。iOS 和 PC 保留未完成刷新一侧的离线记录。 | 单侧慢、掉线、恢复，以及成功返回空列表时的目录内容。 |
| F06 | [PC 选路](../../apps/orbit-desktop/src-tauri/src/core_api.rs#L300)共享同一电脑和连接模式的探测，局域网最多同时探测 4 个地址，探测预算 2.7 秒。业务请求仍只提交一次。 | 冷启动、切网、手动改地址和两种固定模式。 |
| F07 | [PC 草稿](../../apps/orbit-desktop/src-tauri/src/vault.rs#L135)将附件和草稿清单分开加密保存。只修改文字时复用附件，[合并](../../apps/orbit-desktop/src/store.ts#L35)尚未开始的连续编辑保存。 | 写入量、关窗后恢复、磁盘写入失败、附件删除和重加。 |
| F08 | [iOS 发送](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L255)在后台编码、写盘和计算图片摘要，上传复用 Base64。 | 大附件发送的主线程耗时。保存失败时不发请求，不覆盖后来输入的文字。 |
| F09 | [PC](../../apps/orbit-desktop/src/session.ts#L731)回传工具、思考和计划版本。[Core](../../services/orbit-core/internal/acp/live.go#L267)只复制变化的字段和所需正文。 | 长回复流量、中文字符边界、新回合清空旧状态。 |
| F10 | [Core](../../services/orbit-core/internal/core/writer.go#L95)按租约和队列版本省略未改变的队列与回执。[iOS](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L617)和 [PC](../../apps/orbit-desktop/src/session.ts#L658)按请求时快照合并。 | 旧版 Core、队列清空、切换租约及投递状态变化。 |

**兼容与限制**　PC 可读取旧版草稿。首次用新版保存带附件的草稿后，降级到旧版可能无法读取附件。iOS 写盘失败且输入区已有新内容时，原消息仅在内存中保留，退出应用前需重试保存。

**验证状态**　完成 TypeScript 静态类型检查、Swift 语法解析、Go 和 Rust 格式检查、接口 YAML 解析及差异检查。已补回归和[性能基准源码](../../services/orbit-core/internal/history/performance_test.go#L167)。未构建、运行测试、启动模拟器或采集性能数据。

## 原始审查记录

2026-12-14 · 本地 `main` · 基线 `14b4d32` 加审查时的未提交改动

本次静态审查列出 **14 项功能问题（6 项 P1、8 项 P2）和 10 项性能问题**。优先处理票据到期丢数据、队列设置串到下一条任务、已写入历史的会话误报 404。性能上先查 Core 的全局写锁、Antigravity 历史读取和 PC 后台轮询，三者可能同时拖慢前台发送。

范围覆盖 Go Core、iOS 的网络和本地数据处理、PC 桌面端的 Tauri/Rust 和 TypeScript 数据层。排除 UI 和 Android。仅审查代码及现有契约、测试源码，未执行测试、构建、设备操作或性能采样。文中的复现步骤、验收条件均待执行。行号对应本次工作区，后续可按函数名定位。

## 建议处理顺序

| 顺序 | 事项 | 影响范围 | 首要验收目标 |
| --- | --- | --- | --- |
| 1 | B01 续期清除数据 | Core、iOS、PC | 正常续期能找回草稿和待确认记录，撤权后仍不可访问 |
| 2 | B02 队列设置残留、B03 首条回执丢失 | Core、PC、iOS | 每条任务按发送时的设置执行，历史可读且不重复投递 |
| 3 | B04 撤回失效、B05 等待启动卡死、B06 编辑覆盖 | Core、PC | 撤回后不再执行，异常时能恢复，二次编辑内容保留 |
| 4 | B07–B14 恢复、附件、历史、连接 | Core、iOS、PC | 按各条的异常场景回归 |
| 5 | F01–F10 性能 | Core、iOS、PC | 先采集基线，再按相同负载比较，观察尾延迟和总开销 |

P1 表示可导致数据丢失、任务按意外配置执行、撤回后执行或会话长时间不可用。P2 表示有明确前置条件、可绕过或影响范围较窄。编号用于跟踪，优先级按影响评估，未统计线上发生率。建议在隔离的临时数据目录和可控的模拟适配器中验证故障路径，使用无副作用的消息。

下文的写入器（writer）是 Core 为某台设备打开的会话写连接，`lease` 是这次接手的标识。`202` 表示 Core 已保存消息，助手可能还没收到。见 [mobile-handoff.yaml L380–407](../../packages/orbit-contracts/openapi/mobile-handoff.yaml#L380-L407)。

## 一、优先修复的功能问题

### B01 · P1 · 配对票据自然到期，草稿被删除，旧队列无法接续

**触发与影响**　分别在 PC 留一份含附件的草稿，在 iOS 留一条未确认发送，在 Core 留一条未投递的排队消息。保持工作空间成员授权不变，让票据自然到期。两端下一次请求遇到 401 时，本地副本会被清理。即使新票成功签发，旧队列仍留在原路径，新身份读不到。

**证据**

- Core 票据有效期 30 天。过期会走通用 401。重新领取会创建新的设备 ID 和写入授权编号，队列文件名包含两者与会话 ID 的摘要。见 [pair.go L20](../../services/orbit-core/internal/core/pair.go#L20)、[workspace.go L286–297](../../services/orbit-core/internal/core/workspace.go#L286-L297)、[server.go L335–340](../../services/orbit-core/internal/core/server.go#L335-L340)、[workspace.go L697–722](../../services/orbit-core/internal/core/workspace.go#L697-L722)、[outbox.go L45–61](../../services/orbit-core/internal/core/outbox.go#L45-L61)。
- iOS 收到 401 后先移除电脑再安排同步，`discardCache` 同时删除未确认发送目录和该配对的 SSH 记录。见 [Connection.swift L805–811](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L805-L811)、[Connection.swift L421–432](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L421-L432)、[Connection.swift L567–579](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L567-L579)、[OfflineCache.swift L124–136](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L124-L136)、[Workspace.swift L701–704](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L701-L704)。
- PC 在 401 分支直接 `purge(h.id)`。Rust 删除整个目录，其中包含草稿、附件和未确认发送。重新领票还会生成新 UUID。见 [workspace.ts L139–150](../../apps/orbit-desktop/src/workspace.ts#L139-L150)、[store.ts L40–43](../../apps/orbit-desktop/src/store.ts#L40-L43)、[vault.rs L47–67](../../apps/orbit-desktop/src-tauri/src/vault.rs#L47-L67)、[drafts.ts L85–99](../../apps/orbit-desktop/src/drafts.ts#L85-L99)、[core_api.rs L663–668](../../apps/orbit-desktop/src-tauri/src/core_api.rs#L663-L668)、[space.ts L466–481](../../apps/orbit-desktop/src/space.ts#L466-L481)。

**修复与验收**　把凭据有效期与数据归属分开。401 后先隔离，核实同一工作空间、成员、主机及连续的写授权后再迁移。用短有效期测试正常续期、主动撤权和降权后重新授权。仅第一种允许恢复，未确认任务须先核对回执，不能自动重复发送。

### B02 · P1 · 失败的排队消息会改变后续任务的模型或操作批准方式

**触发与影响**　在 PC 上保持同一写入连接，让 A 在只读模式运行。给 B 指定另一种操作批准方式并附文件，再用 `queue` 模式排入未显式指定设置的 C。模拟 B 的文件在投递前被移走。B 还没送给助手就失败，移除 B 后，C 可能按 B 已经改过的批准方式执行。换模型成功、后续选项不兼容时也会留下部分设置。

**证据**　Core 的 `deliver` 先修改共享写入器的配置，再读取附件。失败只标记队列项，移除后不会还原快照。C 没带设置就直接调用 `Prompt`。见 [outbox.go L441–485](../../services/orbit-core/internal/core/outbox.go#L441-L485)、[outbox.go L491–538](../../services/orbit-core/internal/core/outbox.go#L491-L538)、[outbox.go L315–320](../../services/orbit-core/internal/core/outbox.go#L315-L320)。PC 发送 B 后清空 `nextSettings`，收到 202 后会记住 B 的偏好，但同一租约下的 C 不会自动附完整设置，队列非空时也不恢复偏好。见 [session.ts L571–576](../../apps/orbit-desktop/src/session.ts#L571-L576)、[session.ts L688–699](../../apps/orbit-desktop/src/session.ts#L688-L699)、[session.ts L728–736](../../apps/orbit-desktop/src/session.ts#L728-L736)、[session.ts L829–862](../../apps/orbit-desktop/src/session.ts#L829-L862)。

**修复与验收**　先核验附件，再应用配置。若配置只应用一部分，恢复并核对原值，无法确认时暂停后续投递。客户端按条保存必要的配置快照。模拟适配器记录每次实际收到的模型与批准方式，确认 B 没有执行，C 与用户给它选择的设置一致。现有 [outbox_test.go L123–155](../../services/orbit-core/internal/core/outbox_test.go#L123-L155) 覆盖了失败项留队，尚未检查后继任务的配置。

### B03 · P1 · Codex 首条消息已有历史，回执中断后仍可能长期返回 404

**触发与影响**　新建 Codex 会话，助手已记录首条用户消息，在适配器返回确认前让适配器进程断开，保持 Core 运行。即使目录已能列出该会话，`updates` 仍可返回 `session_unlisted`。iOS 连续三次后停止当前跟读。单纯丢失手机端 HTTP 响应不足以触发。

**证据**　只有 Antigravity 在投递前调用 `recordAttempt`。成功保存回执后才调用 `recordTitle` 标记已发送。适配器退出后写入器被移除，`newSessionState` 对尚未标记成功的 Codex 直接判为空，服务端跳过真实目录查询。见 [outbox.go L402–420](../../services/orbit-core/internal/core/outbox.go#L402-L420)、[outbox.go L529–558](../../services/orbit-core/internal/core/outbox.go#L529-L558)、[core/writer.go L281–288](../../services/orbit-core/internal/core/writer.go#L281-L288)、[create.go L165–185](../../services/orbit-core/internal/core/create.go#L165-L185)、[server.go L357–373](../../services/orbit-core/internal/core/server.go#L357-L373)、[Chat.swift L595–619](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L595-L619)。过期创建记录在下一次新建时清理，等 15 分钟本身不保证恢复，见 [create.go L49–55](../../services/orbit-core/internal/core/create.go#L49-L55)、[create.go L89](../../services/orbit-core/internal/core/create.go#L89)。

**修复与验收**　区分从未发送、投递结果未知和已确认。结果未知时查询真实目录和历史，保留原请求号。分别模拟「写入后断开」和「确实没有首条消息」，前者能读到原消息且只执行一次，后者仍可恢复草稿。

### B04 · P1 · 撤回成功后，迟到的同号重试能把旧任务重新排进去

**触发与影响**　让 A 持续运行，B 入队。模拟 B 的 HTTP 响应丢失，并延迟一份同编号、同内容的 B 重试请求。在原租约仍有效时，从队列移除 B 或取回编辑，等移除成功再让重试到达。旧 B 会重新入队，A 结束后可能执行。这是接口在特定请求顺序下的行为。普通单次删除不触发，也未证实两端会自动发起这次重试。

**证据**　`remove` 直接从 `Items` 删除并保存。重复检查只查成功回执和当前队列，已删除编号在两处都找不到。见 [outbox.go L196–242](../../services/orbit-core/internal/core/outbox.go#L196-L242)、[outbox.go L292–320](../../services/orbit-core/internal/core/outbox.go#L292-L320)、[outbox.go L348–356](../../services/orbit-core/internal/core/outbox.go#L348-L356)。两端编辑也会发送移除请求，见 [ChatQueue.swift L4–7](../../apps/orbit-mobile/ios/Orbit/ChatQueue.swift#L4-L7)、[session.ts L765–771](../../apps/orbit-desktop/src/session.ts#L765-L771)。

**修复与验收**　删除与记录已撤回编号放在同一次持久化中，保留覆盖重试窗口的期限。原编号重放返回明确的撤回结果。验证同租约迟到、重新接手后重试、编辑后用新编号发送，只有新编号会交给助手。

### B05 · P1 · Codex 已回显用户消息却没启动任务，会话可长时间被占用

**触发与影响**　适配器回显带 ID 的 `user_message`，随后保持进程和连接存活且无审批请求，持续超过 75 秒仍没有 `running`、`requires_action` 或 `idle`。后续普通排队消息无法启动，停止操作也没有有效的运行回合可取消。正常的长工具调用不属于这个场景。

**证据**　回显会将阶段设为 `working`。此时 `Busy()` 已为真，`ActiveTurn` 仍为空。未收到回执时，忙碌分支反复刷新 75 秒计时。已收到回执时，`delivering` 为空又跳过超时检查。自动释放也要求空闲。见 [acp/live.go L370–384](../../services/orbit-core/internal/acp/live.go#L370-L384)、[acp/live.go L395–420](../../services/orbit-core/internal/acp/live.go#L395-L420)、[acp/writer.go L131–151](../../services/orbit-core/internal/acp/writer.go#L131-L151)、[core/writer.go L213–255](../../services/orbit-core/internal/core/writer.go#L213-L255)、[core/writer.go L293–305](../../services/orbit-core/internal/core/writer.go#L293-L305)、[outbox.go L387–400](../../services/orbit-core/internal/core/outbox.go#L387-L400)。

**修复与验收**　为等待启动单独计时，超时后对照实际历史，将不确定项留待核对并释放异常连接。分别模拟有、无回执两种停滞，确认都能重新接手，同时验证正常运行和等待审批不会被提前中止。

### B06 · P1 · PC 编辑队列时移除请求失败，重连会清空后来补写的内容

**触发与影响**　取回 B 时让移除请求断网、未到达 Core。PC 会留下待核对的编辑副本。此时继续改字、加附件，在原租约有效且其他任务仍在运行时重连，原 B 仍在队列中。程序会清空当前草稿并更新磁盘，原队列只保留修改前的版本。

**证据**　异常路径记录 `editingId` 并恢复输入，操作结束后允许编辑，只有发送受限。下一次 `apply` 只要看到同 ID 队列项或回执就清除正文、附件和配置，再调用 `snapshot`，没有比较草稿是否变化。见 [session.ts L751–794](../../apps/orbit-desktop/src/session.ts#L751-L794)、[session.ts L153](../../apps/orbit-desktop/src/session.ts#L153)、[session.ts L807–816](../../apps/orbit-desktop/src/session.ts#L807-L816)、[session.ts L449–459](../../apps/orbit-desktop/src/session.ts#L449-L459)、[drafts.ts L85–99](../../apps/orbit-desktop/src/drafts.ts#L85-L99)。

**修复与验收**　把取回时的版本与后续编辑分开。核对结果只能清除未变化的副本，新内容保留为草稿。分别模拟原消息仍在队列、已经送达、移除成功但响应丢失，重启后都应找得到新增文字和附件。

## 二、其他影响使用的功能问题

### B07 · P2 · Core 重启后队列仍在磁盘，读取看不到，接手时又会开始执行

**触发与影响**　已有历史的 Codex 会话中，A 正忙，B 已获 202 且尚未尝试投递。重启 Core，原设备仅阅读时看不到 B，但归档可能被 B 拦住。此时仅为加载设置而重新接手，适配器若空闲，B 就会重新进入自动调度。

**证据**　无内存写入器时 `writerState` 只返回 `available`，归档却检查磁盘队列。接手时加载队列并启动 250 ms 调度。见 [core/writer.go L87–100](../../services/orbit-core/internal/core/writer.go#L87-L100)、[archive.go L108–123](../../services/orbit-core/internal/core/archive.go#L108-L123)、[core/writer.go L167–174](../../services/orbit-core/internal/core/writer.go#L167-L174)、[core/writer.go L203–208](../../services/orbit-core/internal/core/writer.go#L203-L208)、[core/writer.go L269–292](../../services/orbit-core/internal/core/writer.go#L269-L292)、[outbox.go L383–420](../../services/orbit-core/internal/core/outbox.go#L383-L420)。按原意，已获 202 的消息需要恢复。问题在于恢复前无法查看或撤回，加载设置也会接手，见 [Chat.swift L857–868](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L857-L868)、[session.ts L322–329](../../apps/orbit-desktop/src/session.ts#L322-L329)。

**修复与验收**　让原设备在阅读阶段即可查询自己的持久队列和回执，将恢复投递与加载设置分开。验证重启后可查、可撤回，加载设置不会意外触发任务，已标记失败的条目继续等待手动处理。

### B08 · P2 · Antigravity 旧版同步发送在重新接手后可能重复执行

**触发与影响**　仅涉及省略 `mode` 的兼容接口。发送纯文本，助手完成后丢失 HTTP 回执，释放并重新接手，再用原 `requestId` 和正文重试。第二次会再次调用助手。当前默认的 `queue` 路径有独立的持久回执，此条不适用于该路径。

**证据**　契约允许省略 `mode`。同步路径只比较当前写入器的 `lastKey` 与 `receipt`。Antigravity 发给适配器的参数只有会话 ID 和消息内容，`retryKey` 只参与本地消息行的处理。见 [mobile-handoff.yaml L377–382](../../packages/orbit-contracts/openapi/mobile-handoff.yaml#L377-L382)、[core/writer.go L389–434](../../services/orbit-core/internal/core/writer.go#L389-L434)、[antigravity.go L501–558](../../services/orbit-core/internal/history/antigravity.go#L501-L558)。

**修复与验收**　兼容路径复用持久回执与投递中标记，或明确要求 Antigravity 使用排队模式。用模拟适配器计数，重新接手、重启 Core 后同号重试均不得造成第二次已确认执行。

### B09 · P2 · 超大对话全量读取失败，两端持续重复请求

**触发与影响**　冷启动、缓存不完整或游标失效后，全量读取遇到超过 50,000 条消息或累计正文超过 16 MiB 的记录。该次历史与写入状态一起失败，iOS 和 PC 都不会取得新游标，持续重读同一份历史。该限制针对单次构建的记录，能持续增量读取的对话不一定触发。

**证据**　`ErrHistoryLimit` 仅在日志中细分，客户端收到通用 502。iOS 在这种错误后通常等 5 秒，PC 按 1、2、4、8、15 秒退避，之后仍重试。见 [codex.go L496–524](../../services/orbit-core/internal/history/codex.go#L496-L524)、[follow.go L11–36](../../services/orbit-core/internal/history/follow.go#L11-L36)、[server.go L379–398](../../services/orbit-core/internal/core/server.go#L379-L398)、[request_log.go L74–92](../../services/orbit-core/internal/core/request_log.go#L74-L92)、[Chat.swift L595–634](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L595-L634)、[session.ts L476–493](../../apps/orbit-desktop/src/session.ts#L476-L493)。

**修复与验收**　提供明确的超限错误码，客户端停止原样重试。服务端支持从最近一页恢复，并允许独立查询写入状态。用刚好达限与超过上限一条的历史验证，避免出现重复全量请求。

### B10 · P2 · iOS 取回排队消息时丢弃它自己的发送设置

**触发与影响**　A 运行时按模型 X 排入 B，再把下一条的选择切为 Y。取回 B 只修改文字并重新排队，发送时会使用当前选择，原先随 B 保存的模型、思考程度和操作批准等没有恢复。网络中断后从编辑备份恢复也有相同问题。

**证据**　`QueuedMessage` 与 `Pending` 都支持 `settings`。创建编辑备份时只传编号、文字、图片和文件，恢复时也只复制内容。重发重新计算设置。见 [ChatQueue.swift L9–19](../../apps/orbit-mobile/ios/Orbit/ChatQueue.swift#L9-L19)、[Chat.swift L197–204](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L197-L204)、[Chat.swift L1013–1028](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1013-L1028)、[Chat.swift L942–953](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L942-L953)、[Chat.swift L1090–1098](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1090-L1098)。

**修复与验收**　将原始设置与投递方式一起保存在编辑副本中，重新发送前核对当前会话是否仍支持。验证普通取回和中断恢复两条路径，使用不同配置的 B、C，单独改 B 的正文时原配置仍可恢复。

### B11 · P2 · PC 的首条草稿可能保存成功却再也找不到

**触发与影响**　成功新建 Codex 会话，写首条草稿、加附件但暂不发送，正常关闭会话并刷新项目。若助手尚未持久化这条空会话，Core 在写入器释放后会停止补列临时目录项。再次新建会得到另一 ID，原加密草稿可能仍在本地，正常流程没有恢复入口。

**证据**　PC 按电脑 ID 和会话 ID 保存与读取，关闭时保存并释放写入器。Core 不再补入没有写入器且从未发送的目录行。PC 刷新时按新目录替换列表。见 [drafts.ts L71–89](../../apps/orbit-desktop/src/drafts.ts#L71-L89)、[session.ts L165–183](../../apps/orbit-desktop/src/session.ts#L165-L183)、[session.ts L207–216](../../apps/orbit-desktop/src/session.ts#L207-L216)、[create.go L165–199](../../services/orbit-core/internal/core/create.go#L165-L199)、[workspace.ts L184–198](../../apps/orbit-desktop/src/workspace.ts#L184-L198)、[workspace.ts L274–320](../../apps/orbit-desktop/src/workspace.ts#L274-L320)。

**修复与验收**　按电脑、助手、项目和本地草稿 ID 建独立索引，可把未发送的草稿关联到新会话。关闭、刷新并重启后，确认原正文和附件均能恢复，已投递但结果未知的项单独核对。

### B12 · P2 · PC 智能模式下保存手动局域网地址后，SSH 无法自动回退

**触发与影响**　给远程电脑配置手动局域网 IP 和智能选择。笔记本离开家庭网络，旧地址不可达，Tailscale 正常。Core API 可以通过 Tailscale 连通，SSH 每次仍尝试旧 IP。

**证据**　常规 `choose` 会探测后再选路。`ssh_route` 对有手动地址且非仅 Tailscale 的情况直接返回，终端只针对这一个地址启动一次 OpenSSH。见 [core_api.rs L311–350](../../apps/orbit-desktop/src-tauri/src/core_api.rs#L311-L350)、[core_api.rs L376–394](../../apps/orbit-desktop/src-tauri/src/core_api.rs#L376-L394)、[terminal.rs L102–131](../../apps/orbit-desktop/src-tauri/src/terminal.rs#L102-L131)。iOS 则会为智能模式生成候选路线，见 [SSHTransport.swift L34–65](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L34-L65)。

**修复与验收**　智能模式仅在网络不可达或建连超时时尝试同一主机的下一条路线，保留 Core 离线时直连 SSH 的能力。固定模式禁止跨网重试，认证失败或主机指纹异常直接停止。覆盖家庭网络、热点、两种固定模式。

### B13 · P2 · 排队附件被改写后，从 Core 取回会报错，正式投递仍引用改后的文件

**触发与影响**　同一会话两次上传同名同内容的文件，第一次任务修改了电脑上的这份附件。第二次任务可能拿到已修改的内容。若编辑时从 Core 重新下载，服务端会检测出文件已变化。

**证据**　路径由内容摘要和扩展名确定。`PutFile` 遇到现存路径就跳过，`ReadFile` 会核验内容，正式投递用的 `FileBlock` 只检查路径存在并构造文件 URI。见 [files.go L38–70](../../services/orbit-core/internal/media/files.go#L38-L70)、[files.go L73–112](../../services/orbit-core/internal/media/files.go#L73-L112)、[outbox.go L275–289](../../services/orbit-core/internal/core/outbox.go#L275-L289)、[outbox.go L499–515](../../services/orbit-core/internal/core/outbox.go#L499-L515)。

**修复与验收**　复用已有附件与投递前均校验摘要，必要时为任务生成独立副本。用同长度、不同内容的测试文件替换缓存，确认被改写的内容不会悄悄送出，重传原件能修复或返回明确错误。

### B14 · P2 · 双助手目录部分读取失败时，完整离线索引被覆盖

**触发与影响**　先同步两个助手的会话，待服务端目录缓存过期后，让 Antigravity 超时且 Codex 正常返回。刷新后断网重启，Antigravity 的会话和部分项目从离线目录消失。主机上的真实历史仍在，恢复联网并成功刷新后才有机会重新列出。

**证据**　Core 返回 200 并用 `unavailableAgents` 标记失败来源，该来源只补手工保存的项目。iOS 解码模型没有接收该字段。PC 虽读取标记，仍整份替换并持久化索引。见 [agents.go L56–106](../../services/orbit-core/internal/history/agents.go#L56-L106)、[server.go L414–424](../../services/orbit-core/internal/core/server.go#L414-L424)、[Conversations.swift L111–116](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L111-L116)、[Conversations.swift L162–186](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L162-L186)、[workspace.ts L184–194](../../apps/orbit-desktop/src/workspace.ts#L184-L194)、[workspace.ts L398–415](../../apps/orbit-desktop/src/workspace.ts#L398-L415)。

**修复与验收**　按助手分别保存最近一次成功的目录。失败分区保留旧数据并记录过期状态。验证单侧失败与单侧成功返回空列表，后者才应清空对应分区。

## 三、性能问题和优化建议

以下数字用于说明开销的量级，来自代码阈值和示例负载。累计处理的字节数不能直接当作峰值内存、实际磁盘写入量或网络流量。建议优先测 F01–F03，观察同时打开多个会话时，前台发送和读取会慢多少。F09 和 F10 分别对应实时输出与历史同步两个接口，可单独测量。

### F01 · Core 在全局写锁内同步落盘，慢磁盘会阻塞其他会话

**开销**　入队和写回执都在 `s.writeMu` 内序列化整份队列、写临时文件、执行 `Sync` 并重命名。入队时还在锁内编码和写出 HTTP 响应。一次成功的纯文本排队发送，Codex 有两次队列文件同步，Antigravity 为记录投递中状态再多一次。其他会话的实时输出、投递调度也要取同一把锁。

**位置**　[outbox.go L63–69](../../services/orbit-core/internal/core/outbox.go#L63-L69)、[outbox.go L196–210](../../services/orbit-core/internal/core/outbox.go#L196-L210)、[outbox.go L370–418](../../services/orbit-core/internal/core/outbox.go#L370-L418)、[outbox.go L520–558](../../services/orbit-core/internal/core/outbox.go#L520-L558)、[media/store.go L39–60](../../services/orbit-core/internal/media/store.go#L39-L60)、[core/live.go L80–95](../../services/orbit-core/internal/core/live.go#L80-L95)。

**优化与测量**　用每个会话独立的串行写入顺序保护队列。全局锁只保护会话注册、租约与版本校验，解锁后回复 HTTP，保留落盘成功才返回 202 的保证。给会话 A 的存储注入延迟，测会话 B 的发送和实时请求 p95、锁等待时间，同时核对重启后的队列顺序、回执和撤回结果。

### F02 · Core 每次查询活跃的 Antigravity 会话都重新处理整段历史

**开销**　`batch(cursor)` 持有会话锁，复制所有消息行及图片和文件的引用列表，序列化整个历史并计算 SHA-256，最后才判断游标是否相同。即使返回零条变化，历史 JSON 为 8 MiB 时，20 次空查询也要累计生成约 160 MiB JSON，再对这些字节计算哈希。检查忙碌状态和获取实时快照会等待同一把锁。

**位置**　[agents.go L214–252](../../services/orbit-core/internal/history/agents.go#L214-L252)、[antigravity.go L335–367](../../services/orbit-core/internal/history/antigravity.go#L335-L367)、[antigravity.go L126](../../services/orbit-core/internal/history/antigravity.go#L126)、[antigravity.go L405–411](../../services/orbit-core/internal/history/antigravity.go#L405-L411)。

**优化与测量**　历史变化时递增版本并使游标缓存失效。版本未变且游标命中时立即返回空增量。追加、替换、附件更新和回滚都要覆盖。分别测 1、8、15 MiB 历史的空查询 CPU、每次分配字节和实时输出延迟，确认没有变化时成本不再随历史长度增长。

### F03 · PC 后台会话持续轮询，空闲连接难回收，部分会话反复启动适配器

**开销**　PC 为每个已打开的会话维持独立同步循环。忙碌时每次响应后等 1.2 秒，空闲前台等 3 秒，空闲后台等 10 秒。对同一台电脑有两种不同影响。

- **持有写入权**　另有最长 20 秒的 `live` 长轮询。两条路径均更新 `lastSeen`，通常达不到 5 分钟的空闲回收条件。假设版本非零、状态不变、响应耗时可忽略，10 个后台会话每分钟约有 60 次 `updates` 和 30 次 `live`。
- **没有活跃写入器的 Antigravity 会话**　只读缓存有效期 15 秒，命中不续期。约第 10 秒命中，第 20 秒又要创建适配器进程并执行 `session/load`。10 个这样的会话在理想时序下每分钟约触发 30 次重新加载，竞争仅有的两个历史读取名额。

**位置**　[App.vue L769–775](../../apps/orbit-desktop/src/App.vue#L769-L775)、[session.ts L466–526](../../apps/orbit-desktop/src/session.ts#L466-L526)、[core/live.go L77–95](../../services/orbit-core/internal/core/live.go#L77-L95)、[core/writer.go L87–100](../../services/orbit-core/internal/core/writer.go#L87-L100)、[core/writer.go L311–323](../../services/orbit-core/internal/core/writer.go#L311-L323)、[core/writer.go L15](../../services/orbit-core/internal/core/writer.go#L15)、[core/writer.go L299–304](../../services/orbit-core/internal/core/writer.go#L299-L304)、[agents.go L164–181](../../services/orbit-core/internal/history/agents.go#L164-L181)、[agents.go L219–249](../../services/orbit-core/internal/history/agents.go#L219-L249)、[antigravity.go L59–80](../../services/orbit-core/internal/history/antigravity.go#L59-L80)、[codex.go L175–191](../../services/orbit-core/internal/history/codex.go#L175-L191)、[server.go L94](../../services/orbit-core/internal/core/server.go#L94)。

**优化与测量**　暂停长期空闲且无待办的后台同步，回到前台立即按游标补齐。运行、审批、排队、未确认发送仍需跟踪。对同一会话合并并发加载，给前台预留读取能力。分别开 1 个和 10 个会话静置 10 分钟，统计请求数、存活进程、适配器启动次数、前台读取 p95 和错过的完成事件。

### F04 · Core 逐块拼接长回复，累计复制量接近平方增长

**开销**　同一条消息的增量文本走 `msg.Text += b.String()`，每次需要拼上之前的内容。若 1 MiB 由 1,024 个 1 KiB 块组成，拼接结果长度之和约为 512.5 MiB。Codex 影响单次读取批次中同 ID 的分块，Antigravity 的同一条回复能跨多个事件累积。

**位置**　[codex.go L437–446](../../services/orbit-core/internal/history/codex.go#L437-L446)、[codex.go L496–524](../../services/orbit-core/internal/history/codex.go#L496-L524)、[follow.go L21–36](../../services/orbit-core/internal/history/follow.go#L21-L36)、[antigravity.go L290–297](../../services/orbit-core/internal/history/antigravity.go#L290-L297)、[antigravity.go L313–333](../../services/orbit-core/internal/history/antigravity.go#L313-L333)。

**优化与测量**　按消息分段追加，输出快照时再合并，完整替换事件要重置旧内容。固定分块大小，让总量翻倍，比较 CPU 与累计分配量。核对中途整条替换、附件顺序和跨游标增量均正确。

### F05 · Core 的一个慢助手能拖住整个目录，还会影响 Codex 归档

**开销**　两个助手并发读取目录，但调用者要等两边结束。Antigravity 的等待预算是 15 秒，成功目录缓存 30 秒，失败时没有同等的退避。两个目录请求若同时等待这一侧，会占满两个目录名额。这时即便只想归档一个 Codex 会话，等待 2 秒仍无名额就会收到 `503 core_busy`。

**位置**　[agents.go L50–54](../../services/orbit-core/internal/history/agents.go#L50-L54)、[agents.go L67–92](../../services/orbit-core/internal/history/agents.go#L67-L92)、[codex.go L249–278](../../services/orbit-core/internal/history/codex.go#L249-L278)、[server.go L94](../../services/orbit-core/internal/core/server.go#L94)、[server.go L345–356](../../services/orbit-core/internal/core/server.go#L345-L356)、[server.go L409–424](../../services/orbit-core/internal/core/server.go#L409-L424)、[archive.go L23–28](../../services/orbit-core/internal/core/archive.go#L23-L28)、[request_log.go L49–62](../../services/orbit-core/internal/core/request_log.go#L49-L62)。

**优化与测量**　按助手合并正在进行的刷新，失败后短暂退避，允许带明确来源状态的部分结果，配合 B14 保留上次成功数据。将归档与慢目录的并发额度分开。模拟一侧持续超时，测健康一侧首次可用时间、适配器请求次数及归档 503 比例。

### F06 · PC 逐个探测局域网地址，冷启动时多个请求还会重复探测

**开销**　智能模式下，远程电脑最多按顺序试 12 个局域网地址，每个超时 850 ms，之后才用 Tailscale。若所有候选都耗满超时，4 个约等 3.4 秒，12 个约等 10.2 秒。20 秒路由缓存只保存已完成结果。若 6 个请求同时遇到冷缓存，各有 4 个超时地址，可能发出 24 次探测。

**位置**　[core_api.rs L311–350](../../apps/orbit-desktop/src-tauri/src/core_api.rs#L311-L350)、[core_api.rs L363–374](../../apps/orbit-desktop/src-tauri/src/core_api.rs#L363-L374)。

**优化与测量**　按电脑、连接模式、配置版本共享进行中的探测。少量并行探测并限制总等待时间，只并行无凭据的就绪检查，实际发送只走最终选定的路线。分别测冷缓存、切换网络及固定模式下的首次请求耗时、探测数，核对业务请求只发送一次。

### F07 · PC 只改一个字也会重新加密并写入全部草稿附件

**开销**　文字变动后停顿 320 ms 就会保存。文件转 Base64 有缓存，但每次仍把草稿和待确认发送中的附件一起转成 JSON，跨进程传给 Rust，加密后同步落盘。Rust 在整个过程中持有共用的密钥锁。保留 20 MiB 附件、触发 10 次保存，光附件的 Base64 就要累计处理约 267 MiB。

**位置**　[session.ts L179–196](../../apps/orbit-desktop/src/session.ts#L179-L196)、[session.ts L564–569](../../apps/orbit-desktop/src/session.ts#L564-L569)、[drafts.ts L53–66](../../apps/orbit-desktop/src/drafts.ts#L53-L66)、[drafts.ts L85–99](../../apps/orbit-desktop/src/drafts.ts#L85-L99)、[store.ts L3–13](../../apps/orbit-desktop/src/store.ts#L3-L13)、[store.ts L33–38](../../apps/orbit-desktop/src/store.ts#L33-L38)、[vault.rs L45–52](../../apps/orbit-desktop/src-tauri/src/vault.rs#L45-L52)、[vault.rs L101–112](../../apps/orbit-desktop/src-tauri/src/vault.rs#L101-L112)。

**优化与测量**　在每个配对目录内独立加密保存附件，草稿只引用摘要。同一草稿只合并尚未开始的纯编辑保存，待确认发送须独立保证持久性。比较同一输入节奏下的进程间传输量、写入量、其他会话读取延迟及关闭耗时。重启后仍能恢复每份被引用的文件。

### F08 · iOS 发送附件时在主线程同步编码、写盘，随后再次编码

**开销**　`Chat` 在主执行器上调用同步的 `Pending.write`，将附件数据编码进 JSON 后原子写盘。随后构造上传请求时再次转 Base64，部分路径还计算图片摘要。接近 20 MiB 上限的附件，每轮仅 Base64 数据就约 26.7 MiB。慢存储或大附件会增加发出上传请求前的等待。

**位置**　[Chat.swift L234](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L234)、[Chat.swift L213–220](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L213-L220)、[Chat.swift L1079–1111](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1079-L1111)、[Chat.swift L1150–1165](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1150-L1165)、[ChatAttachments.swift L55](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L55)、[ChatAttachments.swift L341–347](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L341-L347)。

**优化与测量**　先固定请求 ID 和待发送内容，再用后台串行任务执行保存、摘要与上传编码，可复用已有异步 `Pending.save`。落盘成功后才能提交，失败时保留原稿及后来输入。对比纯文本、5 MiB 和 20 MiB 附件的主线程最长连续占用、峰值内存、到开始上传的 p95。

### F09 · PC 实时输出每次重复接收未变化的工具记录、思考内容和计划

**开销**　PC 的 `live` 请求只带总版本和正文偏移等信息，未带三个子版本。Core 只有在对应非零版本一致时才会省略该字段，且省略前已复制活动、计划列表。若 100 次响应中有一段不变的 8 KiB 思考内容，后 99 次重复约 792 KiB，按压缩前正文计算。

**位置**　[session.ts L514–526](../../apps/orbit-desktop/src/session.ts#L514-L526)、[core/live.go L93–109](../../services/orbit-core/internal/core/live.go#L93-L109)、[acp/live.go L264–281](../../services/orbit-core/internal/acp/live.go#L264-L281)、[acp/live.go L347–353](../../services/orbit-core/internal/acp/live.go#L347-L353)、[acp/live.go L592–599](../../services/orbit-core/internal/acp/live.go#L592-L599)。iOS 已有版本回传与合并逻辑，见 [Chat.swift L689–707](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L689-L707)。

**优化与测量**　PC 回传服务端给出的三个子版本，字段缺省且版本相同时复用旧值，换租约、版本重置或显式清空时丢弃旧值。Core 可在复制大列表前判断版本。回放相同的长回复，比较响应总字节、序列化耗时，并核对新回合不会残留旧记录。

### F10 · 历史没有变化时，Core 仍向 iOS 和 PC 重发完整队列与回执

**开销**　`updates` 的游标只控制历史增量。对持有写入权的设备，每次都重新生成回执映射并返回全部排队正文，附件只含引用。队列最多 24 条，每条正文最多 32 KiB，最近回执最多 128 条。假设某项长任务阻塞了 6 条各 8 KiB 的消息，队列保持不变，PC 忙碌时每次同步后等 1.2 秒，忽略请求耗时，每分钟仅队列正文就重复传约 2.34 MiB。iOS 走同一接口，轮询间隔不同。

**位置**　[server.go L379–398](../../services/orbit-core/internal/core/server.go#L379-L398)、[core/writer.go L87–124](../../services/orbit-core/internal/core/writer.go#L87-L124)、[core/writer.go L377–386](../../services/orbit-core/internal/core/writer.go#L377-L386)、[outbox.go L25–37](../../services/orbit-core/internal/core/outbox.go#L25-L37)、[outbox.go L237–241](../../services/orbit-core/internal/core/outbox.go#L237-L241)、[outbox.go L548–551](../../services/orbit-core/internal/core/outbox.go#L548-L551)、[session.ts L476–488](../../apps/orbit-desktop/src/session.ts#L476-L488)、[Chat.swift L501–514](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L501-L514)、[Chat.swift L627–632](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L627-L632)。

**优化与测量**　为队列和回执增加独立版本，按租约协商增量返回。明确区分「未变化」「已清空」和「旧版 Core 不支持」，保留实时的投递状态。比较空队列、6 条、24 条三组在一分钟内的响应总字节、Core 分配量和客户端解码耗时。补验撤回、失败、重试及换租约后首次刷新。
