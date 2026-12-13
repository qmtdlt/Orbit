# Orbit 个人工作空间协议 v1

[操作入口与丢失设备处理](orbit-ios.md#设备与授权) · [现有通讯策略](../decisions/0003-lan-routing.md)

## 管理端发起邀请

电脑本机的 `POST /decision` 在一次批准中接受 `approve`、`prompt`、`manage` 和申请 `id`。省略可选权限时只读。管理权限仅允许本机授予独立配对，可在电脑端通过 `POST /management` 调整。未绑定工作空间时会同时签发一次自动加入许可，提问上限取决于配对时和绑定时的提问权限。绑定要求有效配对、带有主机 ID 的签名清单和 ownerProof。完成绑定后消耗该许可，解除信任不会自动重新加入。

邀请采用 `orbit://workspace/invite#` 加 Base64URL 编码的 SpaceInvite JSON。包含 root、host、origin、policy、可选 lan、prompt、expires 和 32 字节随机 seed。邀请本身具有授权能力，不要记录完整链接。两分钟有效。客户端用原始完整链接 UTF-8 字节的 SHA-256 标准 Base64 字符串作为 id，不重新编码链接。

1. 管理端选择一台已同步的共享电脑，经已配对通道向 `POST /v1/workspace/invite` 发送 id 和 action（open、poll 或 reply）。Core 只保留一个临时内存槽，工作空间变化或超时失效。
2. 收件人同意后本地生成 JoinLink，expires 与邀请相同。用 seed 作为 ChaCha20-Poly1305 密钥、id 的 UTF-8 字节作附加认证数据，密封 JoinLink JSON。向 `POST /workspace/invite` 提交 id 与 request（nonce、密文、标签串接后标准 Base64）。等待期间重发完全相同的密文，其他请求无法替换它。
3. 管理端轮询取到 request，验证后按发出邀请时的权限签署清单。使用下述旧版回复加密格式，通过 reply 操作提交密文。收件人取得 reply 后验证签名、管理公钥、成员身份、权限和转交电脑，再保存本机密钥并同步。Core 不保存邀请密钥或客户端私钥。

## 旧版加入链接与二维码

两种入口传同一串 UTF-8 文本。URL 片段用无填充的 Base64URL。JSON 内的二进制字段用标准 Base64，保留填充。所有密钥在新设备本地生成。

- `orbit://workspace/join#…` 携带 JSON。字段为 `key`（Ed25519 公钥）、`transport`（此次传输的 X25519 公钥）、`name` 和 `expires`（Unix 秒）。申请有效期 120 秒。核对码为 SHA-256(key 原始字节 + transport 原始字节) 的前四字节，显示大写十六进制。
- 管理端与申请设备核对确认码后，签署加入成员后的清单。管理端用一次性 X25519 密钥和申请中的 transport 派生共享秘密。HKDF-SHA256 使用申请设备的 key 原始字节作盐，info 是 UTF-8 的 `orbit-join-v1`，输出 32 字节。
- 回复包依次拼接管理端临时公钥 32 字节、ChaCha20-Poly1305 的 12 字节 nonce、密文和 16 字节认证标签。明文为 SignedRoster JSON。申请设备应核对管理端指纹并核实自身公钥确实在名单内，才保存身份。
- 新设备在申请期间发布 Bonjour `_orbit-join._tcp`，实例名为 `Orbit-` 加 transport 前十字节的小写十六进制。管理端用 TCP 发送一个完整回复包并结束写入。网络隔离时将同一回复包编码为 `orbit://workspace/accept#…`，由新设备粘贴或打开。处理链接不自动批准加入。
- 不把加入链接当作长期登录凭证。保存设备私钥使用平台本机受保护存储，避免在 URL、日志或共享配置中放入私钥、配对票据或 SSH 密码。

## 电脑信任与共享清单

工作空间 ID 为管理端 Ed25519 公钥的标准 Base64 字符串。工作空间指纹为该字符串 UTF-8 字节的 SHA-256 前五字节，显示大写十六进制。Core 在配对文件旁的 `.workspace` 文件中保存随机主机 ID、信任状态、签名清单和本机撤销信息。迁移时应连同原配对和 LAN 密钥文件一起保护。

`SignedRoster` 有 `payload` 和 `signature` 两个二进制字段。使用管理端 Ed25519 对 payload 原始字节签名，验证时不要重新编码 JSON。payload 最多 96 KiB，包含 root、递增的 revision、hosts 和 clients。hosts 最多 64 台，按稳定 id 标识。clients 最多 64 个，包含 key、name、prompt。字段以 iOS 的 SpaceRoster、SpaceHost、SpaceMember 为准。

采用单个管理端写入、按版本同步的完整快照。同步不依赖设备时钟。只有持有管理端私钥才能修改名单。客户端向 Core 转交原签名，旧快照无法覆盖新版本。普通客户端不能修改共享目录或签发新成员。此版本未同步最近对话、已读状态及快捷提示词。

### 共享电脑名称

每台电脑的 Core 在自己的工作空间信任记录中保存显示名和独立版本。首次读取用签名清单中该电脑的 `nickname` 作为版本 0。更新名称不改配对、SSH 用户、系统主机名、通讯方式和授权。管理端在后续同步时将已确认的名称写入签名清单，供邀请和旧客户端读取。其他成员直接读写目标电脑的名称，管理端无需在线。

- `GET /v1/host` 中 `workspaceNames` 为字符串 `1` 表示可提交改名。管理端和有该电脑访问权的成员都能改名，包括只读成员。独立配对需在工作空间同步时核验成员证明，可继续保留独立授权。禁止访问、已撤销、未验证的客户端无法改工作空间名称。
- `GET /v1/workspace`、成功同步的 `POST /v1/workspace` 和领取票据的 `POST /workspace/claim` 返回 `computerName`，包括 `host`、`version`、`nickname`。即使清单版本相同也要检查名称。已停止共享时没有可用名称。
- 用户明确保存时，客户端将改动持久化。下次向目标电脑发送 `POST /v1/workspace` 时，在原有认证字段旁加入 `"rename": {"host":"<稳定主机 ID>","version":0,"nickname":"Ubuntu"}`。名称去掉首尾空白后最多 50 个 Unicode 码点，不含控制字符。空串恢复电脑原名。普通轮询不提交本地缓存的名称。
- 同一版本的改名先到先保存，实际变化时版本加一。重试或版本过期均返回当前值。若返回名称与提交值不同，客户端提示冲突并采用已确认的名称。请求期间再次改名时保留新草稿，收到上一条的确认后再提交。客户端或目标电脑离线时，改名在恢复连接后继续。旧 Core 不接收改名字段，客户端保留待同步状态并提示升级。

## Core 接口

API 沿用普通请求的 TLS、Origin 校验和每台电脑的通讯策略。局域网按签名清单提供的公钥指纹校验电脑。首次传统配对仍需原来的 Tailscale 入口。工作空间领取凭证仅适用于本机已确认信任的工作空间。

| 接口 | 调用方和行为 |
|---|---|
| GET /v1/access/policy | 仅管理端取得成员公钥、票据是否已绑定和本机限制。无有效票据的成员返回空 id，不能用作设备操作目标 |
| GET /v1/access 和 POST /v1/access | 读取授权列表或提交 id 和 allow / revoke。工作空间管理端只管理成员，独立配对需要额外的远程管理许可。保护所有管理端及本机 |
| GET /v1/host | 已配对设备取得 workspaceHost。旧版 Core 不返回该字段 |
| POST /v1/workspace | 已配对设备提交 envelope。绑定时设置 enroll，已授权管理的配对使用 ownerProof 自动绑定，否则等待本机批准。正常同步返回最新 envelope |
| POST /workspace | 仅电脑本机管理页可批准、拒绝和解除信任 |
| GET /v1/workspace | 已授权设备读取 root、revision，版本一致时跳过完整快照 |
| POST /workspace/claim | 首次提交 key，获取 host、nonce。第二次提交 key、nonce、proof、envelope。通过后返回本机独立 ticket 和最新 envelope |

领取凭证的 proof 是成员对 UTF-8 `orbit-claim-v1:<host>:<root>:<nonce>` 的 Ed25519 签名。挑战有效期一分钟，成功使用后无法重放。Core 只接受已批准的管理公钥，按本机上限、成员权限与本机撤销状态判断访问。票据沿用现有的 30 天有效期。

管理端重新配对时提交 ownerProof。旧版成员可提交 memberKey 与 memberProof 获取配置。两类证明均由各自私钥签署 UTF-8 `orbit-rebind-v1:<host>:<ticket 的 SHA-256 小写十六进制>`。未授权管理的配对不能单凭证明自动取得信任。

### 统一授权与迁移

新版 Core 在 GET /v1/host 中声明 unifiedAccess 为字符串 1。管理端配对带 workspaceEnroll 时自动初始化管理身份并用 ownerProof 绑定电脑。仅有普通配对不能创建信任。

成员已有该电脑的独立配对时，在 POST /v1/workspace 一并提交 adopt=true、memberKey 和 memberProof。证明由成员私钥签署 UTF-8 `orbit-adopt-v1:<host>:<root>:<ticket 的 SHA-256 小写十六进制>`。Core 验证原票据、主机、管理公钥、签名和成员身份，保留原设备 ID、票据及推送设置。只有收到 bound=true 才在本机标记为已合并。管理端、其他身份和未验证的配对不自动转换。旧版 rebind 证明不能授权合并。

成员新增可选 access 字典，键为清单中的稳定主机 ID。缺省或 inherit 跟随 prompt，prompt 允许提问，read 限制为只读，deny 禁止访问。管理端只为已识别支持此协议的 Core 提供单机选择。旧版 Core 不会执行新例外，先升级所有电脑再设置。

收到新签名清单时，Core 将成员权限应用到所有已绑定票据。只读时终止写入并保留读取，重新开启时更换 grant。单机例外改变时清除旧的远程只读开关，电脑本机限制和信任上限仍然优先。禁止访问时删除票据并拒绝重新领取，恢复后成员凭密钥领取新票据。

## 人工验证清单

- 桌面端独立配对本机并保留管理权限，再接受 iPhone 管理端的邀请。从桌面和手机交替修改同一电脑名称，核对设备卡片、最近项目、已打开的 SSH 标签。检查清空名称、同版本重启、离线修改后重连、同时修改和退出工作空间。独立配对及其通讯方式保持不变。
- 配对时一次勾选管理、提问。创建工作空间，验证离线后重连、旧配对、明确解除信任、未勾选管理权限及只读上限。
- 通过邀请链接和扫码各加入一次，验证重复使用、过期、管理端取消及跨网接收。切换成员提问权限，验证原票据仍能读取、单机限制不能被全局同步覆盖。

- 在禁止相机、禁用局域网发现的情况下，分别通过配对 URL、工作空间加入 URL 和确认 URL 操作，核对指纹和每台电脑的实际权限。
- 在同一局域网扫码，检查二维码到期、错误确认链接、同一邀请重复批准、用户取消身份验证等情况。
- 管理端同步后离线，成员重开 App 从在线 Core 同步。恢复其他 Core 后确认其可取得新版，固定网络策略不切换。
- 撤销设备后确认每台 Core 都收到变更。验证旧票据和旧签名快照不能重新取得访问，已合并的原独立票据同步失效，其他未合并配对不受影响。
