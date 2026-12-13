#!/usr/bin/env python3
"""Regenerate the navigation index for the native Orbit clients, without starting either app."""
from collections import Counter, defaultdict
from pathlib import Path
import re
import os

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT.parent / "ios" / "Orbit"
KOTLIN = ROOT / "app/src/main/java/com/qmtdlt/orbit"
TERMINAL = ROOT / "app/src/main/assets/terminal/console.js"
DOC = ROOT.parents[2] / "docs/development/orbit-android-functions.md"

# For overloads, number the matching declarations within the named file, in source order.
# Swift callbacks that aren't part of the Android SDK are mapped by responsibility.
ALIASES = {
    "AnswerText.render": ["AnswerText.render.2", "AnswerText.render.1"],
    "Chat.read": ["ChatModels.read"],
    "Chat.send": ["Chat.send"],
    "Chat.reduce": ["ChatAttachments.reduce", "Transcript.reduce"],
    "Chat.body": ["Transcript.FollowChatEdge", "Transcript.FollowChatOverlay"],
    "ChatTurn.startsNewTurn": ["ChatModels.startsNewTurn"],
    "CompletionNotifications.application": [
        "CompletionNotifications.application", "CompletionNotifications.registrationSucceeded",
        "CompletionNotifications.registrationUnavailable",
    ],
    "CompletionNotifications.userNotificationCenter": [
        "CompletionNotifications.completed", "CompletionNotifications.userNotificationCenter",
    ],
    "Connection.load": ["Vault.load"],
    "Connection.read": ["Vault.read"],
    "Connection.save": ["Vault.save"],
    "Connection.remove": ["Vault.remove", "Connection.remove"],
    "Connection.fetch": ["OrbitHTTP.fetch", "Connection.fetch"],
    "Devices.body": ["Devices.DeviceCardDropTarget"],
    "LANDiscovery.netServiceBrowser": ["LANDiscovery.onStartDiscoveryFailed", "LANDiscovery.onServiceFound"],
    "LANDiscovery.netServiceDidResolveAddress": ["LANDiscovery.onServiceResolved"],
    "LANDiscovery.netService": ["LANDiscovery.onResolveFailed"],
    "Library.body": ["Devices.ConversationRenameAlert"],
    "OfflineCache.read": ["OfflineCache.read.1"],
    "OfflineCache.write": ["OfflineCache.write.1"],
    "QuickPrompts.save": ["QuickPrompts.save.3"],
    "SSHTransport.errorCaught": ["SSHTransport.errorCaught", "SSHTransport.shellErrorCaught"],
    "WorkspaceLink.open": ["WorkspaceLink.open.2", "WorkspaceLink.open.3"],
    "WorkspaceView.body": ["OrbitApp.WorkspaceURLPresentation"],
}

# One iOS file sometimes splits into several feature modules on Android.
MODULES = {
    "Chat": "ChatModels ChatView Transcript ChatAttachments ChatPlugins ChatProgressView ChatQueue",
    "Connection": "Vault OrbitHTTP ConnectionRouting",
    "OrbitApp": "OrbitStyle Settings",
    "Library": "Devices",
    "SSHTerminal": "console",
}

INITIALIZERS = {
    "AnswerText": "AnswerText layout AnswerLayouts RenderedAnswer AnswerRenderer",
    "Chat": "ChatModels.SessionRestore Chat ChatView.ChatView Transcript.TranscriptPages Transcript.TranscriptScrollMetrics",
    "ChatAttachments": "AttachmentMenuLabel makeCoordinator",
    "ChatImages": "queued fromBytes read fromSource capture fromPreview Asset ChatImageStore ImageViewport makeUIView",
    "ChatQueue": "QueuedAttachments",
    "ChatTurn": "TranscriptProgress",
    "Connection": "OrbitHTTP.Invitation ConnectionRouting.forPath ConnectionRouting.reader ConnectionRouting.HostSessions SessionPreferences DeviceStore Connection",
    "ConnectionRouting": "from NoRedirect",
    "Conversations": "ConversationActivity",
    "Devices": "deviceOS",
    "HTMLPreview": "from fromPreviewURL",
    "Library": "ProjectsView",
    "MicrosoftSpeech": "decode",
    "OfflineCache": "OfflineCache UnconfirmedFiles",
    "OrbitApp": "Settings.Scanner",
    "QuickPrompts": "QuickPromptStore",
    "RecentHistory": "RecentHistory",
    "ReplyReader": "ReplyReader",
    "SSHTerminal": "SSHSettings",
    "SSHTransport": "SSHTransport errorCaught channelActive",
    "SpeechSettingsView": "VoiceOption SpeechVoiceList",
    "Workspace": "capture SignedRoster",
    "WorkspaceLink": "SpaceInvite",
}

VIEWS = {
    "OrbitApp": "OrbitApp.onCreate",
    "InlinePermissionCard": "ChatProgressView.InlinePermissionCard",
    "RecentScreenshotButton": "ChatAttachments.RecentScreenshotButton",
}

NOTES = {
    "AnswerText": "增量处理回复、代码围栏、图片与项目内链接。Compose 用 AnnotatedString 绘制行内样式。",
    "Chat": "会话读写、租约、流式回复、首条消息恢复、权限卡片和输入区。两个 iOS 版本的跟随滚动逻辑在 Compose 共享距离判断及回到底部按钮。",
    "ChatAttachments": "文件选择、拍摄、剪贴板和截图通过 Android 内容提供程序与 Activity Result API 接入。",
    "ChatDictation": "录制 M4A，由已配对的 Core 转写。Android 13 及以上可在本机识别服务支持时重试录音。",
    "ChatImages": "ImageDecoder 处理方向和缩放，Coil 负责显示。Compose 直接创建缩放视图，Swift 中始终返回 nil 的 NSCoder 初始化没有单独的归档入口。",
    "CompletionNotifications": "Android 使用系统通知权限、通知渠道和 WorkManager 查询已观察的任务。注册成功与失败指本机通知可用性，未接入 APNs 或 FCM。",
    "Connection": "Keychain 由 Android Keystore 与加密文件代替。读请求和写请求分开管理。通知登记仅作用于本机。",
    "ConnectionRouting": "OkHttp 禁止重定向，局域网连接绑定本地网络并核对配对得到的公钥。",
    "LANDiscovery": "NSD 回调对应 Bonjour 的发现、解析与失败处理。",
    "OrbitApp": "MainActivity 承接应用生命周期。Compose 负责手机标签栏及平板侧栏。",
    "SSHTerminal": "本地 xterm.js 显示终端。Swift 中四个空的委托回调映射到本地脚本，终端标题、目录和滚动事件不会触发外部导航。",
    "SSHTransport": "JSch 在同一调用中请求 PTY 和交互式 Shell，两个 NIO 错误处理器直接归入 SSHTransport。",
    "Workspace": "签名名单、主机顺序、离线名称和逐电脑访问权限。使用 Bouncy Castle 处理签名及密钥。",
    "WorkspaceLink": "邀请链接、局域网传输和加密回执，保留原始签名字节。",
}

def declarations():
    """Index declarations in production Kotlin/JS sources only."""
    names = defaultdict(list)
    function = re.compile(r"\bfun\s+(?:<.*?>\s+)?(?:[\w<>?.]+\.)?(\w+)\s*\(")
    types = re.compile(r"\b(?:class|object)\s+(\w+)\b")
    for file in [*sorted(KOTLIN.glob("*.kt")), TERMINAL]:
        for line, text in enumerate(file.read_text().splitlines(), 1):
            if text.lstrip().startswith(("//", "*")):
                continue
            rules = [function, types] if file.suffix == ".kt" else [re.compile(r"\bfunction\s+(\w+)\s*\(")]
            for pattern in rules:
                if match := pattern.search(text):
                    names[(file.stem, match[1])].append((file, line))
    return names


def source_rows(file):
    view = None
    for line, text in enumerate(file.read_text().splitlines(), 1):
        if text.lstrip().startswith(("//", "*")):
            continue
        match = re.search(r"\bstruct\s+(\w+)(?:<[^>]+>)?\s*:\s*(?:View|App)\b", text)
        if match:
            view = match[1]
        if match := re.search(r"\bfunc\s+(\w+)\s*(?:<.*?>)?\(", text):
            yield "func", match[1], line
        elif re.match(r"\s*(?:(?:private|fileprivate|override|required|convenience|public)\s+)*init\??\(", text):
            yield "init", "init", line
        elif re.match(r"\s*var body:\s+some (View|Scene)\b", text):
            if not view:
                raise ValueError(f"Unknown view {file}:{line}")
            yield "body", view, line


def resolve(names, module, kind, name, number, total):
    alias = ALIASES.get(f"{module}.{name}") if kind == "func" else None
    if kind == "init":
        alias = INITIALIZERS[module].split()
    if kind == "body" and name in VIEWS:
        alias = [VIEWS[name]]
    if alias:
        if len(alias) != total:
            raise ValueError(f"Check {module}.{name} overloads")
        target = alias[number-1]
        pieces = target.split(".")
        if len(pieces) == 1:
            pieces.insert(0, module)
        dest, symbol = pieces[:2]
        hits = names[dest, symbol]
        if len(pieces) == 3:
            n = int(pieces[2])
            hits = hits[n-1:n]
    else:
        symbol = name
        hits = names[module, name]
        if not hits:
            hits = [entry for m in MODULES.get(module, "").split() for entry in names[m, name]]
        if len(hits) != total:
            raise ValueError(f"Check {module}.{name} ({total} sources, {len(hits)} targets)")
        hits = hits[number-1:number]
    if len(hits) != 1:
        raise ValueError(f"Ambiguous mapping {module}.{name} -> {symbol}: {hits}")
    return (*hits[0], symbol)


def link(file, line, name):
    return f"[`{name}`]({os.path.relpath(file, DOC.parent)}#L{line})"


def generate():
    names = declarations()
    counts, mapped = Counter(), set()
    out = []
    for file in sorted(IOS.glob("*.swift")):
        rows = list(source_rows(file))
        if not rows:
            continue
        module = file.stem
        totals = Counter((kind, name) for kind, name, _ in rows)
        seen = Counter()
        out.extend([f"## {module}", ""])
        if module in NOTES:
            out.extend([NOTES[module], ""])
        out.extend(["| iOS 声明 | Android 实现 |", "| --- | --- |"])
        for kind, name, line in rows:
            counts[kind] += 1
            key = (kind, name)
            seen[key] += 1
            dest, position, symbol = resolve(names, module, kind, name, seen[key], totals[key])
            if kind == "func":
                if (dest, position) in mapped:
                    raise ValueError(f"Two Swift functions map to {dest}:{position}")
                mapped.add((dest, position))
            label = name + ".body" if kind == "body" else name
            if totals[key] > 1:
                label += f" · {seen[key]}"
            out.append(f"| {link(file, line, label)} | {link(dest, position, dest.name + ' · ' + symbol)} |")
        out.append("")
    intro = [
        "# Orbit 移动端函数对照",
        "",
        f"共 {counts['func']} 个 Swift 显式函数、{counts['init']} 个初始化方法和 {counts['body']} 个 SwiftUI 页面或组件入口。同名声明按源码顺序编号。",
        "",
        "点击左右两列可跳到源码。逐函数链接用于定位实现，无法证明运行行为或视觉效果完全一致。属性、内联闭包、编译器合成方法和测试代码未单列。",
        "",
        "平台差异和真机核对步骤见 [Android 开发说明](orbit-android.md)。源码增删后可在仓库根目录运行 `python3 apps/orbit-mobile/android/tools/function_map.py` 更新本表。",
        "",
    ]
    DOC.write_text("\n".join(intro + out))
    print(DOC, dict(counts))


if __name__ == "__main__":
    generate()
