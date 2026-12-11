package acp

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestLiveSnapshot(t *testing.T) {
	w := Writer{session: "one"}
	event := func(session, kind, id string, data any) {
		b, _ := json.Marshal(map[string]any{"sessionId": session, "update": map[string]any{"sessionUpdate": kind, "messageId": id, "content": data}})
		w.observe("session/update", b)
	}
	block := func(text string) any { return map[string]string{"type": "text", "text": text} }
	event("other", "agent_message_chunk", "msg", block("wrong"))
	event("one", "agent_thought_chunk", "thought", block("private"))
	a, _ := w.Snapshot()
	if a.Text != "" || a.Phase != "thinking" {
		t.Fatal("reasoning content escaped activity filter")
	}
	event("one", "agent_message_chunk", "msg", block("你"))
	event("one", "agent_message_chunk", "msg", block("好"))
	b, _ := w.Snapshot()
	if b.Text != "你好" || b.ID != "msg" || b.Version <= a.Version {
		t.Fatal(b)
	}
	event("one", "agent_message", "msg", []any{block("修订")})
	c, _ := w.Snapshot()
	if c.Text != "修订" || c.Epoch == b.Epoch {
		t.Fatal("replacement must invalidate byte offsets")
	}
	w.live.tool("tool", "Reading file", "in_progress")
	w.live.tool("tool", "", "completed")
	d, _ := w.Snapshot()
	if len(d.Activity) != 1 || d.Activity[0].Status != "completed" {
		t.Fatal("missing public tool status")
	}
	event("one", "user_message_chunk", "steer", block("adjust"))
	preserved, _ := w.Snapshot()
	if preserved.Text != "修订" || len(preserved.Activity) != 1 {
		t.Fatal("steer cleared active reply")
	}
	w.live.event("state_update", "idle", "", nil)
	event("one", "user_message_chunk", "q", block("question"))
	e, _ := w.Snapshot()
	if e.ID != "" || e.Text != "" || len(e.Activity) != 0 {
		t.Fatal("new turn retained preview")
	}
	event("one", "agent_message_chunk", "long", block(strings.Repeat("x", 256<<10)))
	event("one", "agent_message_chunk", "long", block("overflow"))
	f, _ := w.Snapshot()
	if len(f.Text) != 256<<10 {
		t.Fatal("preview limit not respected")
	}
}

func TestMobileOptions(t *testing.T) {
	var w Writer
	w.live.setOptions([]json.RawMessage{
		[]byte(`{"type":"boolean","configId":"fast-mode","currentValue":false}`),
		[]byte(`{"type":"select","configId":"mode","options":[{"value":"full-access"}]}`),
		[]byte(`{"type":"select","configId":"model","currentValue":"A","options":[{"value":"A","name":"A"}]}`),
	})
	v, _ := w.Snapshot()
	if len(v.Options) != 2 || !v.Options[0].booleanWire || v.Options[0].Current != "off" || v.Options[1].ID != "model" {
		t.Fatal(v.Options)
	}
}
