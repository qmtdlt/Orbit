# Orbit 官网

用浏览器直接打开 [index.html](index.html)。无需安装依赖或启动服务。通过静态站点托管时，保留下列文件的相对位置。

- [index.html](index.html) 包含页面文案、PC、平板、手机三种布局和内联 Tabler 图标。图标遵循文件内的 MIT 许可。
- [site.css](site.css) 控制页面布局，[devices.css](devices.css) 控制三端外观和应用界面。
- [site.js](site.js) 负责设备和助手切换、放大和配对指南。
- [downloads.js](downloads.js) 读取公开下载清单，按平台更新安装包链接、版本和校验文件。
- [story.js](story.js) 和 [story.css](story.css) 控制带配音的四幕演示。[desktop-apps.css](desktop-apps.css) 负责开场的 Codex 和 Antigravity 桌面界面。[pairing.css](pairing.css) 负责首次配对。[connection.css](connection.css) 控制第三幕的镜头移动和连接路径。[mobile-details.css](mobile-details.css) 负责快捷提示词轮盘和最近截图特写。
- [assets](assets/) 存放来自 [Orbit Desktop](../orbit-desktop/src/assets/) 的三个图标、首屏背景和 [中文旁白](assets/orbit-zh.mp3)。

## 发布官网

官网由当前仓库的 GitHub Pages 托管，默认地址为 https://qmtdlt.github.io/Orbit/ 。[部署工作流](../../.github/workflows/pages.yml) 只接受手动触发。首次上线下载清单功能需要部署一次官网。此后发布安装包会更新独立的下载清单，无需重新部署页面。页面使用相对路径，保留地址末尾的斜杠。部署内容仅包含 index.html、根目录的 CSS、JS 和 assets 下的 PNG、WebP、MP3。新增资源类型或子目录时同步修改工作流。

首次启用前，先将工作流和官网文件合入 main。当前免费套餐只支持公开仓库使用 Pages。不得自动变更仓库可见性或购买套餐。在 [Pages 设置](https://github.com/qmtdlt/Orbit/settings/pages) 中选择 GitHub Actions。管理员也可先查询配置，仅在尚未启用且套餐支持时执行下面的 POST。

```bash
gh api repos/qmtdlt/Orbit/pages
gh api --method POST repos/qmtdlt/Orbit/pages -f build_type=workflow
```

后续告诉 Agent「发布官网」即可。先核对远端 main 的提交及本地未推送的官网改动，确认要发布的页面已在远端。通过 [Actions](https://github.com/qmtdlt/Orbit/actions/workflows/pages.yml) 选择 main 和 Run workflow，或执行一次以下命令。

```bash
export GH_REPO=qmtdlt/Orbit
gh api repos/qmtdlt/Orbit/commits/main --jq .sha
gh workflow run pages.yml --ref main
gh run list --workflow pages.yml --branch main --event workflow_dispatch --limit 5 --json databaseId,headSha,status,url
```

匹配本次提交与触发时间，将运行编号代入 `gh run watch <运行编号> --exit-status`。成功后打开部署任务返回的 page_url，核对页面内容、样式、配对指南和带旁白的演示，确认资源请求没有 404。回报提交、运行链接及线上网址。只改官网无需填写客户端版本号。

## 内容维护

官网的 X 大图卡片和 Open Graph 分享预览共用 [orbit-share.png](assets/orbit-share.png)（1200 × 630）。封面沿用首屏背景、品牌标志和三端界面，底部为平台的标题留白。分享标签直接写在 index.html 的 `<head>` 内。更换域名或部署路径时，同步更新 `og:url`、`og:image` 和 `twitter:image` 的绝对地址。

首屏和多端演示用 PC、平板、手机代表三种屏幕尺寸。操作系统支持范围单独列在首屏下方和常见问题中。演示使用示例数据，不请求 Orbit Core，也不会真的运行命令或提交消息。

Mac、Windows、Linux 三台示例主机的名称、系统图标和 Codex、Antigravity、SSH 入口统一写在 index.html 的 `.machine-list` 中。site.js 将它们复用到 PC 设备列表、平板侧栏和手机首页。Windows 四格窗和 Linux 企鹅分别取自桌面客户端的 [DeviceIcon.vue](../orbit-desktop/src/DeviceIcon.vue) 和 [linux.svg](../orbit-desktop/src/assets/linux.svg)。

同一台主力电脑上，Codex 和 Antigravity 各有一段示例对话。切换设备保留所选助手和项目。PC 展示对话和 Git 更改，手机展示设备管理首页，平板展开执行记录。首屏写入 Codex 示例，跨端接力镜头和放大视图复用首屏设备结构。Antigravity 示例使用 site.js 中的 terminalChat 和 index.html 中的终端代码模板。

“观看演示”打开带有 AI 语音解说的 HTML 动画。浏览器按 MP3 的播放位置控制镜头、字幕和操作特写，支持暂停、拖动和跳转章节。更换音轨时同步调整 index.html 中的 data-start、data-in、data-chapter、时长，以及 story.js 中的字幕时间和动作时间。播放只读取本地音频，不需要 API 密钥。

演示全长 58 秒。第一幕在主力电脑上依次展示 Codex 的「优化对话搜索」和 Antigravity 的「调整终端配色」。两个桌面窗口由 HTML、CSS 和 SVG 绘制。原声和补录使用 OpenAI 的 gpt-4o-mini-tts-2025-12-15 与 cedar 音色。

第二幕的首次配对镜头从第 9.22 秒开始。先展示手机扫码，再展示另一台 PC 粘贴链接，两种方式任选其一。两端核对相同的六位确认码，主力电脑授权后显示设备卡片。镜头中的二维码只编码了「Orbit · 配对演示」这段文字，链接和确认码都是示例。动作由 story.js 中的 `drawPairing` 控制。第 15.53 秒开始，手机、平板和另一台 PC 依次展示同一段 Codex 对话。

第三幕从第 26.43 秒开始，与第二幕共用一组设备。镜头从 Orbit 客户端移向主力电脑上的 Orbit Core，再沿标有 ACP 的连线依次点亮 Codex 和 Antigravity，最后回到手机首页的「优化对话搜索」。在 story.js 的 `drawConnection` 中调整各动作的时间。第 43.12 秒进入移动细节。

末幕的轮盘展示四条自定义提示词，分别用于部署到 iPhone、部署到 iPad、提交推送代码和发布安卓版本。轮盘滑到「帮我提交推送代码」后，输入框和最近截图镜头都显示这条草稿。更改示例文字时，修改 index.html 中的 `#dial-shot` 即可。

[下载区](https://qmtdlt.github.io/Orbit/#downloads) 分客户端和 Core 主机端。页面从 [orbit-downloads 分支](https://raw.githubusercontent.com/qmtdlt/Orbit/orbit-downloads/downloads.json) 读取九个安装包的版本、固定标签地址和 SHA-256，无需 Token。所有条目通过校验后一起显示，校验文件由浏览器按当前九个安装包生成。单次 Release 附带的校验文件仅覆盖该次上传的文件。首次生成清单前、网络异常、清单无效或禁用脚本时，页面会说明情况并沿用最近全量版的 `releases/latest/download/文件名` 链接及其校验文件。GitHub 缓存可能导致新清单稍后才可见。

修改[附件名称](../../docs/development/release.md#产物和官网)时同步更新页面、发布脚本、[契约](../../packages/orbit-contracts/schemas/downloads.schema.json)和[示例](../../packages/orbit-contracts/fixtures/downloads.json)。iPhone 和 iPad 只提供源码构建说明。首次连接步骤依据 [iPhone 与 iPad 配对说明](../../docs/development/orbit-ios.md) 和 [桌面端说明](../orbit-desktop/README.md)。

## 背景素材

[horizon.webp](assets/horizon.webp) 由内置 imagegen 生成后转为 WebP，仅用作背景。设备、对话、代码和终端均由 HTML 和 CSS 绘制。生成提示词如下。

```text
Wide cinema panoramic landscape 2.4:1, a photoreal astrophotograph as a full bleed background plate for a premium software brand named Orbit. Only outer space and the curve of the planet. An enormous sweeping, perfectly smooth curved limb of Earth cuts across the entire FRAME, symmetrical arc with its apex at 43 percent down the center of the frame and reaching both left and right edges at 72 percent down. View from orbit looking toward the sun rising just BEHIND the earth, sun itself hidden. A delicate razor edge of bright icy blue-white atmosphere, rich deep cobalt blue layers and diffusing luminous sapphire light fading upwards into the almost black ink space sky. Gorgeous tiny sunlight picking out flecks of atmospheric cloud detail right at the planetary horizon on both sides. Bottom quarter is the midnight extremely dark shadow surface of Earth with just the faintest traces of textured cloud formations, smoothly fading to black at the bottom. Upper third of the image is very dark negative space with very subtle realistic faint scattered sharp tiny stars, especially toward sides. Elegant, pristine wide angle, very high dynamic range, deep crushed blacks and silvery blue, NASA IMAX still. The whole image should be about the dramatic ultrathin atmospheric edge. No typography, no graphics or UI, no badges, no product, no foreground object, no satellites or spacecraft, no other planets or moon, no visible solar disc, no artificial lens flare, no star trails, no nebula, no bright ground lights, no magenta, no border.
```
