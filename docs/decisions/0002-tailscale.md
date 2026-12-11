# ADR 0002 · 首版远程访问使用 Tailscale

已采纳，取代 [ADR 0001](0001-orbit-relay.md)。首版面向能够自行管理设备的用户。家用电脑运行 Tailscale 和 Orbit Core，手机加入同一个 tailnet，使用 Orbit 前由用户手动打开 Tailscale。这条路径无需在阿里云上部署服务。

## 连接与授权

Core 的 HTTPS/WSS 服务仅向 tailnet 开放。手机按二维码中的 Tailscale 地址或 MagicDNS 主机名发起连接，HTTPS 用于配对、查询和指令，WSS 用于事件订阅。Tailscale 管理底层加密链路，优先点对点，在网络条件受限时可使用 DERP 等中继。Core 与客户端继续校验 TLS 对端身份。[Tailscale 连接类型](https://tailscale.com/docs/reference/connection-types)

首次扫码绑定 Core 的公钥指纹，主机确认手机身份并签发可撤销的设备凭据。Core 对项目、文件及审批逐项授权。同一 tailnet 上的其他设备也须完成 Orbit 配对才能读取会话。

手机端采用手动切换流程。使用 Orbit 时将系统 VPN 切到 Tailscale；应用断线时提示检查 Tailscale 和主机状态。恢复连通后复用配对，按最后收到的事件序号续传。移动系统支持的并发 VPN 配置存在限制。[Tailscale 与其他 VPN](https://tailscale.com/docs/reference/faq/other-vpns)

## 首轮验收

1. 家里电脑启动 Core，手机关闭 Wi-Fi、使用 5G，手动开启 Tailscale。扫码后在电脑确认配对，手机能打开一条已知的历史会话。
2. 记录测试时的实际链路类型（例如通过 `tailscale ping` 查看直连或中继）。两类路径均可用于 Orbit。网络观测与 Orbit 会话恢复结果分别记录。
3. 手机关闭 Tailscale，确认界面反馈连接中断；重新打开后沿用原配对恢复。锁屏或切网后按游标补齐事件，重复提交同一审批仅生效一次。
4. 未配对或已撤销的设备即使能访问 Core 的网络地址，也无法读取会话。

P0 已验证两种 Agent 的本机历史会话恢复。上述 5G、HTTPS/WSS、配对与断线续接仍待 Core 和客户端实现后实测。
