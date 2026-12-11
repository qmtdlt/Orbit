"""Synthetic ACP subprocess for the isolated iOS HTTPS test; no model credentials."""
from pathlib import Path
import json
import sys
import time

def emit(**fields):
    print(json.dumps(dict(jsonrpc="2.0", **fields)), flush=True)

def update(kind, **fields):
    emit(method="session/update", params=dict(sessionId=active_session, update=dict(sessionUpdate=kind, **fields)))

archive = Path(sys.argv[1])
project = archive.parent / "Orbit"
active_session = "session"
new_history = archive.with_suffix(".new.json")
settings = {"model": ["Orbit Mini", "Orbit Pro"], "reasoning_effort": ["low", "high"], "fast-mode": ["off", "on"]}
values = {key: choices[0] for key, choices in settings.items()}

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
        rows = [("user_message", "history", "历史消息"),
                ("agent_message", "game", "[打开小游戏](<预览 game.html>)")]
        if active_session == "new-chat":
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
        update("state_update", state="idle")
    elif method == "session/set_config_option":
        if params["configId"] == "fast-mode":
            assert params["type"] == "boolean" and isinstance(params["value"], bool)
            values["fast-mode"] = "on" if params["value"] else "off"
        else:
            assert params["type"] == "id" and params["value"] in settings[params["configId"]]
            values[params["configId"]] = params["value"]
        result = {"configOptions": options()}
    elif method == "session/prompt":
        assert values == {"fast-mode": "on", "reasoning_effort": "high", "model": "Orbit Pro"}
        blocks = params["prompt"]
        text = blocks[0]["text"]
        ident = params["idempotencyKey"]
        save_row("user_message", ident, blocks)
        update("user_message", messageId=ident, content=blocks)
        update("state_update", state="running")
        emit(id=frame["id"], result={"messageId": ident})
        if text == "Hello Orbit":
            update("agent_thought_chunk", messageId="thought", content=dict(type="text", text="fixture"))
        elif text == "Use screenshot":
            assert blocks[1]["type"] == "image" and blocks[1]["mimeType"] == "image/jpeg"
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
