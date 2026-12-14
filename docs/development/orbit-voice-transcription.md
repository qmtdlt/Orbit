# 在 Orbit 中使用 OpenAI 语音转写

在运行 Orbit Core 的电脑上配置一次 OpenAI API Key，同一台电脑配对的 iPhone 和 iPad 就可以使用。请先更新到支持语音转写的 Core 和 iOS App，并在电脑打开[设备管理页](http://127.0.0.1:47822/)，为对应设备开启「允许提问」。[安装与配对](orbit-ios.md#在-iphone-上使用)

## 1. 创建 OpenAI API Key

1. 登录 [OpenAI API 平台](https://platform.openai.com/api-keys)，选择用于转写的项目，点 **Create new secret key**，复制生成的密钥。
2. 确认项目所属的 API 组织有可用额度，并可以调用 `gpt-transcribe`。API 和 ChatGPT 订阅分开计费。若已领取订阅赠送的 API 额度，请在领取额度的 API 组织下创建项目密钥。[API 账单](https://platform.openai.com/settings/organization/billing/overview) · [赠送额度说明](https://developers.openai.com/api/docs/guides/chatgpt-api-credits) · [转写模型与价格](https://developers.openai.com/api/docs/models/gpt-transcribe)

Key 只需要配置在电脑上。以下终端命令会提示你粘贴 Key，输入时不会显示，也不会把 Key 写进命令历史。粘贴后按回车。[OpenAI 密钥安全建议](https://help.openai.com/en/articles/5112595-best-practices-for-api-key-safety)

## 2. 用 Key 启动 Core

Core 启动时读取 `OPENAI_API_KEY`。请等当前任务完成再重启。

### Windows

打开 PowerShell，先运行下面这一行。出现提示时粘贴 Key 并按回车。

```powershell
$env:OPENAI_API_KEY = [System.Net.NetworkCredential]::new('', (Read-Host 'OpenAI API Key' -AsSecureString)).Password
```

在**同一个 PowerShell 窗口**运行 `orbit`，或在仓库根目录运行 `.\services\orbit-core\Start-Orbit.ps1`，保留原有启动参数。后台 Core 会继承这个窗口的环境变量。关掉窗口后，正在运行的 Core 仍可转写，下次从新窗口启动时需要重新输入 Key。

如果使用自己编译的命令行程序，先停掉旧 Core，再在设置了 Key 的窗口进入脚本和程序所在目录，运行以下命令并保留窗口。

```powershell
.\Start-Orbit.ps1 -CoreBinary .\orbit-core.exe
```

详见 [Windows 启动说明](orbit-core-mobile-reader.md#启动与停止)。

### macOS

在终端的默认 shell（zsh）中运行下面这一行。出现提示时粘贴 Key 并按回车。

```zsh
IFS= read -rs 'OPENAI_API_KEY?OpenAI API Key: ' && export OPENAI_API_KEY
```

在**同一个终端窗口**执行你原来的 Core 启动命令，保留现有的 Tailscale 地址、端口和 ACP 参数。

如果 Core 由 launchd 或其他服务管理器自启，请在该服务的启动配置中加载保存在电脑上的密钥文件，把 `OPENAI_API_KEY` 传给 Core 后重启服务。终端里设置的变量只对该终端启动的进程生效。密钥文件应仅允许当前用户读取。

## 3. 在 iPhone 或 iPad 上试一次

1. 查看电脑的 Core 日志。出现 `Orbit Core: OpenAI transcription configured`，表示 Core 已读到 Key。
2. 在 Orbit App 打开这台电脑的一个聊天，点话筒，允许使用麦克风，说一句话，再点方块。结果会放进草稿。确认文字后可以发送。
3. 在电脑日志找到这次录音对应的 `POST /v1/transcriptions`。若显示 `status=200`，这次录音已通过 OpenAI 转写成功。

## 4. 用同一个 Key 朗读回复（可选）

更新 Core 和 iOS App 后，进入「设置 → 朗读方式与音色 → OpenAI」，选择音色，点「试听音色」，满意后点「保存」。原来的系统语音和微软语音设置会保留。开启「自动朗读新回复」后，打开的对话会自动朗读新增回复。

试听使用设置页显示的电脑。聊天里的朗读使用当前对话所在的电脑，每台电脑需要单独配置 Key。Core 通过 [OpenAI Realtime API](https://developers.openai.com/api/docs/guides/realtime-conversations) 调用 [gpt-realtime-2.1-mini](https://developers.openai.com/api/docs/models/gpt-realtime-2.1-mini)。电脑需要能通过 WebSocket 连接 OpenAI，API 项目也需要有该模型的权限。

试听和朗读都会消耗 API 额度。每次请求只发送一段朗读文本和所选音色，不附带历史对话。长回复最多预取下一段，停止时已生成的音频仍可能计费。AI 生成的语音可能读错数字或改动措辞，重要信息以屏幕原文为准。

## 常见问题

| 现象 | 处理方法 |
| --- | --- |
| 启动日志没有 `OpenAI transcription configured` | 检查 Core 版本，确认 Key 在启动 Core 的窗口或服务配置中设置，再重启 Core。 |
| 显示「正在本机识别」 | 检查手机当前连接的是哪台电脑，再核对 Core 的启动日志和设备的「允许提问」权限。手机连不上电脑或电脑没有配置 OpenAI 时，会尝试使用设备自带的中文识别。 |
| 提示密钥、模型权限或额度有问题 | 到 API 平台检查 Key 所属项目、模型权限和组织额度。更换 Key 后重启 Core，再点「重试转写」。也可以用「本机识别」处理这段录音。 |

使用 OpenAI 时，录音会经当前配对的电脑提交给 OpenAI 转成文字。Core 不保存录音，Key 留在电脑上。可跳过 API 配置，由支持本机中文识别且已授权的 iPhone 或 iPad 转写。
