# Orbit 官网

用浏览器直接打开 [index.html](index.html)。无需安装依赖或启动服务。通过静态站点托管时，保留下列文件的相对位置。

- [index.html](index.html) 包含页面文案、PC、平板、手机三种布局和内联 Tabler 图标。图标遵循文件内的 MIT 许可。
- [site.css](site.css) 控制页面布局，[devices.css](devices.css) 控制三端外观和应用界面。
- [site.js](site.js) 负责设备和助手切换、放大和配对指南。
- [story.js](story.js) 和 [story.css](story.css) 控制带配音的四幕演示。[desktop-apps.css](desktop-apps.css) 负责开场的 Codex 和 Antigravity 桌面界面。[mobile-details.css](mobile-details.css) 负责快捷提示词轮盘和最近截图特写。
- [assets](assets/) 存放来自 [Orbit Desktop](../orbit-desktop/src/assets/) 的三个图标、首屏背景和 [中文旁白](assets/orbit-zh.mp3)。

## 内容维护

首屏和多端演示用 PC、平板、手机代表三种屏幕尺寸。操作系统支持范围单独列在首屏下方和常见问题中。演示使用示例数据，不请求 Orbit Core，也不会真的运行命令或提交消息。

Mac、Windows、Linux 三台示例主机的名称、系统图标和 Codex、Antigravity、SSH 入口统一写在 index.html 的 `.machine-list` 中。site.js 将它们复用到 PC 设备列表、平板侧栏和手机首页。Windows 四格窗和 Linux 企鹅分别取自桌面客户端的 [DeviceIcon.vue](../orbit-desktop/src/DeviceIcon.vue) 和 [linux.svg](../orbit-desktop/src/assets/linux.svg)。

同一台主力电脑上，Codex 和 Antigravity 各有一段示例对话。切换设备保留所选助手和项目。PC 展示对话和 Git 更改，手机展示设备管理首页，平板展开执行记录。首屏写入 Codex 示例，跨端接力镜头和放大视图复用首屏设备结构。Antigravity 示例使用 site.js 中的 terminalChat 和 index.html 中的终端代码模板。

“观看演示”打开带有 AI 语音解说的 HTML 动画。浏览器按 MP3 的播放位置控制镜头、字幕和操作特写，支持暂停、拖动和跳转章节。更换音轨时同步调整 index.html 中的 data-start、data-in、data-chapter、时长，以及 story.js 中的字幕时间和动作时间。播放只读取本地音频，不需要 API 密钥。

演示全长 46 秒。第一幕在主力电脑上依次展示 Codex 的「优化对话搜索」和 Antigravity 的「调整终端配色」。两个桌面窗口由 HTML、CSS 和 SVG 绘制。第二幕用手机、平板和另一台 PC 上的 Orbit 展示同一段 Codex 对话，第三幕说明 Orbit Core 如何访问主力电脑上的助手。原声和补录使用 OpenAI 的 gpt-4o-mini-tts-2025-12-15 与 cedar 音色。

末幕的轮盘展示四条自定义提示词，分别用于部署到 iPhone、部署到 iPad、提交推送代码和发布安卓版本。轮盘滑到「帮我提交推送代码」后，输入框和最近截图镜头都显示这条草稿。更改示例文字时，修改 index.html 中的 `#dial-shot` 即可。

“开始使用”目前为已安装用户打开配对指南。首次连接步骤依据 [iPhone 与 iPad 配对说明](../../docs/development/orbit-ios.md) 和 [桌面端说明](../orbit-desktop/README.md)。公开发布安装包后可在这里添加下载入口。

## 背景素材

[horizon.webp](assets/horizon.webp) 由内置 imagegen 生成后转为 WebP，仅用作背景。设备、对话、代码和终端均由 HTML 和 CSS 绘制。生成提示词如下。

```text
Wide cinema panoramic landscape 2.4:1, a photoreal astrophotograph as a full bleed background plate for a premium software brand named Orbit. Only outer space and the curve of the planet. An enormous sweeping, perfectly smooth curved limb of Earth cuts across the entire FRAME, symmetrical arc with its apex at 43 percent down the center of the frame and reaching both left and right edges at 72 percent down. View from orbit looking toward the sun rising just BEHIND the earth, sun itself hidden. A delicate razor edge of bright icy blue-white atmosphere, rich deep cobalt blue layers and diffusing luminous sapphire light fading upwards into the almost black ink space sky. Gorgeous tiny sunlight picking out flecks of atmospheric cloud detail right at the planetary horizon on both sides. Bottom quarter is the midnight extremely dark shadow surface of Earth with just the faintest traces of textured cloud formations, smoothly fading to black at the bottom. Upper third of the image is very dark negative space with very subtle realistic faint scattered sharp tiny stars, especially toward sides. Elegant, pristine wide angle, very high dynamic range, deep crushed blacks and silvery blue, NASA IMAX still. The whole image should be about the dramatic ultrathin atmospheric edge. No typography, no graphics or UI, no badges, no product, no foreground object, no satellites or spacecraft, no other planets or moon, no visible solar disc, no artificial lens flare, no star trails, no nebula, no bright ground lights, no magenta, no border.
```
