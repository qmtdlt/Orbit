"""Synthetic ACP subprocess for the isolated iOS HTTPS test; no model credentials."""
from pathlib import Path
import base64
import json
import sys
import time

def emit(**fields):
    print(json.dumps(dict(jsonrpc="2.0", **fields)), flush=True)

def update(event, **fields):
    emit(method="session/update", params=dict(sessionId=active_session, update=dict(sessionUpdate=event, **fields)))

archive = Path(sys.argv[1])
project = archive.parent / "Orbit"
keyboard_case = archive.parent.name == "ORBIT_KEYBOARD_INVITE"
send_case = archive.parent.name == "ORBIT_SEND_INVITE"
passive_case = archive.parent.name == "ORBIT_PASSIVE_INVITE"
edge_case = archive.parent.name == "ORBIT_EDGE_INVITE"
active_session = "session"
delayed_prompt = None
new_history = archive.with_suffix(".new.json")
settings = {"model": ["Orbit Mini", "Orbit Pro"], "reasoning_effort": ["low", "high"], "fast-mode": ["off", "on"]}
values = {key: choices[0] for key, choices in settings.items()}

# Leave the new-chat fixture empty, but exercise scrolling past several
# screens of variable-height history in the existing conversation.
scrollback = []
for i in range(24):
    scrollback.append(("user_message", f"question-{i}", f"第 {i + 1} 个问题"))
    scrollback.append(("agent_message", f"answer-{i}", "\n".join([f"第 {i + 1} 条回复"] * (1 + i * 7 % 12))))

def save_row(kind, ident, blocks):
    dest = new_history if active_session == "new-chat" else archive
    rows = json.loads(dest.read_text()) if dest.exists() else []
    rows.append([kind, ident, blocks])
    saved = dest.with_suffix(".tmp")
    saved.write_text(json.dumps(rows))
    saved.replace(dest)

def options():
    return [dict(configId=k, type="select", currentValue=values[k], options=[dict(name=v, value=v) for v in opts])
            for k, opts in settings.items() if k != "fast-mode"] + [
        dict(configId="fast-mode", type="boolean", currentValue=values["fast-mode"] == "on")]

for line in sys.stdin:
    frame = json.loads(line)
    method, params = frame["method"], frame["params"]
    result = {}
    if method == "initialize":
        result = {"protocolVersion": 2, "_meta": {"sessionRead": {"supported": True}}, "capabilities": {"session": {}}}
    elif method == "session/list":
        result = {"sessions": [dict(sessionId="session", cwd=str(project), title="手机验收", updatedAt="2026-12-11T09:30:00Z")]}
        if new_history.exists():
            result["sessions"].append(dict(sessionId="new-chat", cwd=str(project), title="手机新会话", updatedAt="2026-12-12T09:30:00Z"))
    elif method == "session/new":
        assert params["cwd"] == str(project)
        active_session = "new-chat"
        result = {"sessionId": active_session, "configOptions": options()}
    elif method == "_session/read":
        active_session = params["sessionId"]
        rows = scrollback + [("user_message", "history", "历史消息"),
                             ("agent_message", "picture", "生成好了。\n![生成预览](<生成 预览.png>)"),
                             ("agent_message", "game", "[打开小游戏](<预览 game.html>)")]
        if keyboard_case:
            # A single message, well over two screens and the old 4096-byte threshold.
            # A fence gives its final line a distinct accessibility element.
            reply = "".join(f"第 {i} 行，键盘收放时保持当前消息可见。\n" for i in range(140))
            rows = [("agent_message", "long", reply + "```swift\nlet value = 1\n```\n长消息最后一行")]
        elif edge_case:
            image = base64.b64encode((project / "生成 预览.png").read_bytes()).decode()
            rows = [("user_message", "photo", [dict(type="text", text="帮我看看这张图。"),
                                                dict(type="image", mimeType="image/png", data=image)]),
                    ("agent_message", "short", "我来检查图片和执行记录。")]
        elif send_case or passive_case or archive.parent.name == "ORBIT_SCROLL_INVITE":
            # Jump from inside a single huge user bubble in a long, lazy transcript.
            question = "\n\n".join(f"超长提问第 {i} 段，包含一行描述和多行需要检查的细节。\n- 第一项\n- 第二项" for i in range(60))
            rows = scrollback + [("user_message", "long-question", question),
                                 ("agent_message", "answer", "已收到长消息。"),
                                 ("user_message", "follow-up", "还有一条补充。"),
                                 ("agent_message", "tail", "这是最末尾的回复。")]
            if archive.exists():
                rows.extend(json.loads(archive.read_text()))
        elif active_session == "new-chat":
            rows = json.loads(new_history.read_text()) if new_history.exists() else []
        elif archive.exists():
            rows.extend(json.loads(archive.read_text()))
        start = int(params["replayFrom"].get("cursorId", 0))
        for kind, ident, text in rows[start:]:
            if kind == "tool_call":
                update(kind, toolCallId=ident, content=text)
            else:
                update(kind, messageId=ident, content=text if isinstance(text, list) else [dict(type="text", text=text)])
        result = {"cursorId": str(len(rows))}
    elif method == "session/resume":
        active_session = params["sessionId"]
        result = {"sessionId": active_session, "configOptions": options()}
        update("state_update", state="running" if keyboard_case or edge_case else "idle")
        if edge_case:
            update("tool_call", toolCallId="status", kind="execute", title="git status", status="in_progress")
    elif method == "session/set_config_option":
        if params["configId"] == "fast-mode":
            assert params["type"] == "boolean" and isinstance(params["value"], bool)
            values["fast-mode"] = "on" if params["value"] else "off"
        else:
            assert params["type"] == "id" and params["value"] in settings[params["configId"]]
            values[params["configId"]] = params["value"]
        result = {"configOptions": options()}
    elif method == "session/cancel":
        assert "id" not in frame and params["sessionId"] == active_session
        if delayed_prompt:
            save_row("user_message", *delayed_prompt)
            delayed_prompt = None
        save_row("agent_message", "stopped", "已停止测试回复")
        update("state_update", state="idle")
        continue
    elif method == "session/prompt":
        if not (send_case or passive_case):
            assert values == {"fast-mode": "on", "reasoning_effort": "high", "model": "Orbit Pro"}
        blocks = params["prompt"]
        text = blocks[0]["text"]
        ident = params["idempotencyKey"]
        # Let the phone receive a reply before the question is available in history.
        if text == "Stop this reply":
            delayed_prompt = (ident, blocks)
        else:
            save_row("user_message", ident, blocks)
        update("user_message", messageId=ident, content=blocks)
        update("state_update", state="running")
        emit(id=frame["id"], result={"messageId": ident})
        if passive_case:
            # Keep one visible answer growing while the tool summary changes.
            reply = "持续输出"
            update("agent_message_chunk", messageId="stream", content=dict(type="text", text=reply))
            for i in range(10):
                tool = f"step-{i}"
                update("tool_call", toolCallId=tool, kind="execute", title="git status", status="in_progress")
                time.sleep(0.4)
                update("tool_call_update", toolCallId=tool, status="completed")
                chunk = f"\n进度 {i + 1}"
                update("agent_message_chunk", messageId="stream", content=dict(type="text", text=chunk))
                reply += chunk
                time.sleep(0.2)
            # Only history contains the suffix. The preview alone cannot pass.
            save_row("agent_message", "stream", reply + "\n历史已同步")
            update("state_update", state="idle")
        elif send_case:
            assert text in ("First", "Second")
            save_row("agent_message", ident + "-answer", "已收到 " + text)
            update("state_update", state="idle")
        elif text in ("Hello Orbit", "Stop this reply"):
            update("agent_thought_chunk", messageId="thought", content=dict(type="text", text="fixture"))
            if text == "Stop this reply":
                # An interrupted partial reply may never receive a persisted history ID.
                update("agent_message_chunk", messageId="unsaved-partial", content=dict(type="text", text="实时回复已开始"))
            if text == "Hello Orbit":
                update("tool_call", toolCallId="status", kind="execute", title="git status --short --branch", status="in_progress")
                update("tool_call", toolCallId="files", kind="execute", title="git diff --name-only\n-- apps/orbit-mobile/ios/Orbit/Chat.swift services/orbit-core/internal/acp/live.go", status="in_progress")
                update("tool_call_update", toolCallId="status", status="completed")
        elif text == "Immediate follow-up":
            update("tool_call_update", toolCallId="files", status="completed")
            save_row("agent_message", "followup", "已收到即时补充")
        elif text == "Use screenshot":
            assert len(blocks) == 3 and all(b["type"] == "image" and b["mimeType"] == "image/jpeg" for b in blocks[1:])
            assert blocks[1]["data"] != blocks[2]["data"]
            for part in ["来自实时通道", "的回复"]:
                update("agent_message_chunk", messageId="reply", content=dict(type="text", text=part))
                time.sleep(0.15)
            save_row("agent_message", "reply", "来自实时通道的回复")
            save_row("tool_call", "preview", [dict(type="content", content=blocks[1])])
            update("state_update", state="idle")
        else:
            assert text == "Next task"
            save_row("agent_message", "last-reply", "队列任务已完成")
            update("state_update", state="idle")
        continue
    else:
        raise ValueError(method)
    emit(id=frame["id"], result=result)
