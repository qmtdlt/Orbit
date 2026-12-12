package acp

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestStopTargetsActiveTurn(t *testing.T) {
	var w Writer
	w.live.event("user_message", "", "", nil)
	w.live.event("state_update", "running", "", nil)
	first, _ := w.Snapshot()
	w.live.event("state_update", "running", "", nil)
	w.live.event("agent_message_chunk", "", "reply", json.RawMessage(`{"type":"text","text":"ok"}`))
	same, _ := w.Snapshot()
	if first.ActiveTurn == 0 || first.ActiveTurn != same.ActiveTurn {
		t.Fatal("active turn must remain stable during streaming")
	}
	w.live.event("state_update", "idle", "", nil)
	idle, _ := w.Snapshot()
	w.live.event("state_update", "running", "", nil)
	next, _ := w.Snapshot()
	if idle.ActiveTurn != 0 || next.ActiveTurn <= first.ActiveTurn {
		t.Fatal("expected a new turn after idle")
	}
	if err := w.CancelTurn(context.Background(), first.ActiveTurn); err != nil {
		t.Fatal(err)
	}
}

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
	w.live.tool("tool", "Reading file", "in_progress", "read")
	w.live.tool("other-tool", "Another tool", "in_progress", "execute")
	w.live.tool("tool", "", "completed", "")
	d, _ := w.Snapshot()
	if len(d.Activity) != 2 || d.Activity[0].Status != "completed" || d.Activity[0].Kind != "read" || d.LatestActivityID != "tool" {
		t.Fatal("missing public tool status")
	}
	event("one", "user_message_chunk", "steer", block("adjust"))
	preserved, _ := w.Snapshot()
	if preserved.Text != "修订" || len(preserved.Activity) != 2 {
		t.Fatal("steer cleared active reply")
	}
	w.live.event("state_update", "idle", "", nil)
	event("one", "user_message_chunk", "q", block("question"))
	e, _ := w.Snapshot()
	if e.ID != "" || e.Text != "" || len(e.Activity) != 0 || e.LatestActivityID != "" {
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

func TestCompletionFiresOncePerRunningTurn(t *testing.T) {
	var w Writer
	completions := make(chan struct{}, 8)
	w.OnCompletion(func() { completions <- struct{}{} })
	for _, state := range []string{"idle", "running", "running", "idle", "idle", "running", "idle"} {
		w.live.event("state_update", state, "", nil)
	}
	for range 2 {
		select {
		case <-completions:
		case <-time.After(time.Second):
			t.Fatal("missing completion")
		}
	}
	select {
	case <-completions:
		t.Fatal("duplicate completion")
	case <-time.After(20 * time.Millisecond):
	}
}
