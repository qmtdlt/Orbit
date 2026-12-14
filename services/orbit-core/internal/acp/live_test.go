package acp

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"
	"unicode/utf8"
)

func TestLiveDeltaUsesUTF8OffsetsAndIndependentRevisions(t *testing.T) {
	var w Writer
	l := &w.live
	l.reply.WriteString("甲乙")
	l.thought.WriteString("note")
	l.epoch, l.activityVersion, l.thoughtVersion, l.planVersion = 2, 3, 4, 5
	l.activity = []Activity{{ID: "tool", Status: "completed"}}
	l.latestActivityID, l.phase = "tool", "idle"
	l.plan = []PlanStep{{Content: "step"}}
	known := LiveVersions{Epoch: 2, Offset: len("甲"), ActivityVersion: 3, ThoughtVersion: 4, PlanVersion: 5}
	delta, _ := w.SnapshotSince(known)
	if !delta.Append || delta.Text != "乙" || delta.Thought != "" || delta.Plan != nil || delta.Activity != nil || delta.LatestActivityID != "tool" {
		t.Fatalf("unexpected delta %+v", delta)
	}
	known.Offset, known.PlanVersion = 1, 0
	replay, _ := w.SnapshotSince(known)
	if replay.Append || replay.Text != "甲乙" || len(replay.Plan) != 1 || replay.Thought != "" {
		t.Fatal("split UTF-8 offset or independent plan refresh mishandled")
	}
	replay.Plan[0].Content = "changed"
	full, _ := w.Snapshot()
	if full.Text != "甲乙" || full.Thought != "note" || len(full.Activity) != 1 || full.Plan[0].Content != "step" {
		t.Fatal("delta damaged the full snapshot")
	}
}

func TestPromptStartClockOnlyTracksAnEchoWithoutTurnState(t *testing.T) {
	var writer Writer
	l := &writer.live
	l.event("user_message", "", "historical", nil)
	l.finishReplay()
	if !writer.AwaitingStartSince().IsZero() {
		t.Fatal("replayed prompt armed the startup timer")
	}
	for _, state := range []string{"running", "requires_action", "idle", "unknown"} {
		l.event("user_message", "", "new", nil)
		start := writer.AwaitingStartSince()
		l.event("user_message_chunk", "", "new", nil)
		if start.IsZero() || start != writer.AwaitingStartSince() || !writer.Busy() {
			t.Fatal("an echoed chunk failed to preserve the original start time")
		}
		l.event("state_update", state, "", nil)
		if !writer.AwaitingStartSince().IsZero() {
			t.Fatalf("%s left the startup timer armed", state)
		}
		l.event("state_update", "idle", "", nil)
	}
	l.event("state_update", "running", "", nil)
	l.event("user_message", "", "steer", nil)
	if !writer.AwaitingStartSince().IsZero() {
		t.Fatal("steering an active turn armed the startup timer")
	}
}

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

func TestTurnStatusAcrossReplayAndFastTurns(t *testing.T) {
	var w Writer
	state := func(s string) { w.live.event("state_update", s, "", nil) }
	w.live.event("user_message", "", "old", nil)
	state("running")
	state("idle")
	w.live.finishReplay()
	if restored, _ := w.Snapshot(); restored.TurnID != 0 || restored.Outcome != "" || restored.ElapsedMS != nil || restored.PromptMessageID != "" {
		t.Fatalf("replayed a completed turn: %+v", restored)
	}

	w.live.event("user_message_chunk", "", "first", nil)
	if !w.Busy() {
		t.Fatal("writer reported idle between insertion and the running update")
	}
	state("running")
	w.live.event("user_message", "", "steer", nil)
	state("running")
	running, _ := w.Snapshot()
	if running.TurnID != 1 || running.ActiveTurn != running.TurnID || running.PromptMessageID != "first" || running.ElapsedMS != nil || running.Outcome != "" {
		t.Fatalf("invalid running turn: %+v", running)
	}
	w.live.tool("done", "List", "completed", "read")
	w.live.tool("unfinished", "Run", "in_progress", "execute")
	state("idle")
	done, _ := w.Snapshot()
	if w.Busy() {
		t.Fatal("finished prompt still blocks release")
	}
	if done.ActiveTurn != 0 || done.TurnID != running.TurnID || done.Outcome != "completed" || done.ElapsedMS == nil || *done.ElapsedMS < 0 {
		t.Fatalf("completion lost: %+v", done)
	}
	if len(done.Activity) != 1 || done.Activity[0].ID != "done" || done.LatestActivityID == "unfinished" {
		t.Fatalf("stale tool: %+v", done)
	}
	state("idle")
	if repeated, _ := w.Snapshot(); repeated.TurnStatus != done.TurnStatus {
		t.Fatal("duplicate idle reset the completion")
	}
	w.live.event("agent_message", "", "final", json.RawMessage(`[{"type":"text","text":"final"}]`))
	if late, _ := w.Snapshot(); late.Phase != "idle" || late.Text != "final" || late.TurnStatus != done.TurnStatus {
		t.Fatal("a late final answer restarted the turn")
	}
	state("running")
	if next, _ := w.Snapshot(); next.TurnID != 2 || next.Outcome != "" || next.ElapsedMS != nil || next.PromptMessageID != "" {
		t.Fatalf("stale metadata on next turn: %+v", next)
	}
	w.live.event("user_message", "", "second", nil)
	state("idle")
	if next, _ := w.Snapshot(); next.PromptMessageID != "second" || next.TurnID != 2 || next.Outcome != "completed" {
		t.Fatalf("lost completed turn between polls: %+v", next)
	}
	w.live.event("user_message", "", "third", nil)
	if pending, _ := w.Snapshot(); pending.TurnID != 0 || pending.Outcome != "" || pending.PromptMessageID != "third" {
		t.Fatalf("new prompt reported the old completion: %+v", pending)
	}
}

func TestResumedActiveTurnOmitsUnknownDuration(t *testing.T) {
	var w Writer
	w.live.event("state_update", "running", "", nil)
	w.live.finishReplay()
	if active, _ := w.Snapshot(); active.ActiveTurn == 0 || active.TurnID != active.ActiveTurn {
		t.Fatal("resumed turn cannot be cancelled")
	}
	w.live.event("state_update", "idle", "", nil)
	if done, _ := w.Snapshot(); done.Outcome != "completed" || done.ElapsedMS != nil {
		t.Fatal("reported the duration of history replay")
	}
}

// Simulate an idle notification racing the return from the cancel write.
type instantCancel struct{ writer *Writer }

func (a instantCancel) Write(p []byte) (int, error) {
	a.writer.live.event("state_update", "idle", "", nil)
	return len(p), nil
}

func TestWireStopReasonWinsOverLocalCancellation(t *testing.T) {
	for reason, want := range map[string]string{
		"cancelled": "stopped", "end_turn": "completed", "error": "failed",
		"refusal": "failed", "max_tokens": "failed", "max_turn_requests": "failed",
	} {
		w := Writer{session: "s"}
		w.live.event("state_update", "running", "", nil)
		w.live.stopping = reason != "cancelled"
		data, _ := json.Marshal(map[string]any{"sessionId": "s", "update": map[string]string{
			"sessionUpdate": "state_update", "state": "idle", "stopReason": reason,
		}})
		w.observe("session/update", data)
		if got, _ := w.Snapshot(); got.Outcome != want || got.ActiveTurn != 0 {
			t.Errorf("%s: got %+v, want %s", reason, got, want)
		}
	}
}

func TestCancelledTurnOutcome(t *testing.T) {
	var w Writer
	w.client = &Client{writer: json.NewEncoder(instantCancel{&w})}
	w.live.event("state_update", "running", "", nil)
	if err := w.CancelTurn(t.Context(), 1); err != nil {
		t.Fatal(err)
	}
	if stopped, _ := w.Snapshot(); stopped.Outcome != "stopped" || stopped.ActiveTurn != 0 || stopped.ElapsedMS == nil {
		t.Fatalf("missing stop confirmation: %+v", stopped)
	}
	w.live.event("state_update", "running", "", nil)
	w.live.event("state_update", "idle", "", nil)
	if done, _ := w.Snapshot(); done.TurnID != 2 || done.Outcome != "completed" {
		t.Fatal("stop affected the next turn")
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

func TestActivityFollowsReplyBoundaries(t *testing.T) {
	var w Writer
	chunk := func(id string) {
		w.live.event("agent_message_chunk", "", id, json.RawMessage(`{"type":"text","text":"part"}`))
	}
	w.live.event("state_update", "running", "", nil)
	chunk("intro")
	title := "git diff -- " + strings.Repeat("path/", 50) + "Chat.swift"
	w.live.tool("one", title, "completed", "execute")
	w.live.tool("two", "Other", "in_progress", "read")
	before, _ := w.Snapshot()
	chunk("answer")
	after, _ := w.Snapshot()
	if after.ActivityVersion <= before.ActivityVersion || len(after.Activity) != 2 ||
		after.Activity[0].Title != title || after.Activity[0].BeforeMessageID != "answer" || after.Activity[1].BeforeMessageID != "" {
		t.Fatalf("incorrect placement: %+v", after.Activity)
	}
	chunk("answer")
	if next, _ := w.Snapshot(); next.ActivityVersion != after.ActivityVersion {
		t.Fatal("unchanged tool records would be resent for each text chunk")
	}
	w.live.tool("two", "", "completed", "")
	chunk("final")
	last, _ := w.Snapshot()
	if last.Activity[0].BeforeMessageID != "answer" || last.Activity[1].BeforeMessageID != "final" {
		t.Fatal("earlier tools moved to a later reply")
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
	w.OnCompletion(func(Completion) { completions <- struct{}{} })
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

func TestCompletionKeepsFinishedTurnReply(t *testing.T) {
	var w Writer
	done := make(chan Completion, 1)
	w.OnCompletion(func(turn Completion) { done <- turn })
	w.live.event("state_update", "running", "", nil)
	w.live.event("agent_message_chunk", "", "first", json.RawMessage(`{"type":"text","text":"编译通过，尚未部署。"}`))
	w.live.event("state_update", "idle", "", nil)
	w.live.event("state_update", "running", "", nil)
	w.live.event("agent_message_chunk", "", "second", json.RawMessage(`{"type":"text","text":"开始部署。"}`))
	select {
	case turn := <-done:
		if turn.Outcome != "completed" || turn.Reply != "编译通过，尚未部署。" {
			t.Fatalf("wrong completion: %+v", turn)
		}
	case <-time.After(time.Second):
		t.Fatal("missing completion")
	}
}

func TestUnknownEndsForegroundAndUnblocksWriter(t *testing.T) {
	w := Writer{session: "s"}
	state := func(name string) Live {
		raw, _ := json.Marshal(map[string]any{"sessionId": "s", "update": map[string]string{"sessionUpdate": "state_update", "state": name}})
		w.observe("session/update", raw)
		live, _ := w.Snapshot()
		if w.Busy() != (live.ActiveTurn != 0) {
			t.Fatal("scheduler and live state diverged")
		}
		return live
	}
	if initial := state("unknown"); initial.ActiveTurn != 0 || initial.Phase != "idle" || initial.Outcome != "" {
		t.Fatal("unknown started a turn")
	}
	first := state("running")
	if waiting := state("requires_action"); first.ActiveTurn == 0 || waiting.ActiveTurn != first.ActiveTurn {
		t.Fatal("permission wait lost the active turn")
	}
	if ended := state("unknown"); ended.ActiveTurn != 0 || ended.Outcome != "failed" || ended.Phase != "idle" {
		t.Fatal("lost foreground did not end as failed")
	}
	if next := state("requires_action"); next.ActiveTurn <= first.ActiveTurn {
		t.Fatal("new foreground did not recover")
	}
}

func TestV1FeedThoughtPlanAndEmptyChunks(t *testing.T) {
	var feed V1Feed
	feed.Wake()
	feed.Start("prompt-1")
	feed.Thought("agent_thought_chunk", json.RawMessage(`{"type":"text","text":"先检查 antigravity.go"}`))
	// Empty text chunks must not hide the thinking phase.
	feed.Content("agent_message_chunk", "agy/2/assistant", json.RawMessage(`{"type":"text","text":""}`))
	snap, _ := feed.Snapshot()
	if snap.Phase != "thinking" || snap.Thought != "先检查 antigravity.go" || snap.ThoughtVersion == 0 || snap.Text != "" {
		t.Fatalf("unexpected thought snapshot: %+v", snap)
	}
	feed.Tool("t1", "Read antigravity.go", "in_progress", "read")
	feed.Tool("t1", "", "completed", "")
	feed.Plan([]PlanStep{{Content: "修复流式过程", Status: "in_progress"}})
	feed.Thought("agent_thought_chunk", json.RawMessage(`{"type":"text","text":"再检查 Chat.swift"}`))
	next, _ := feed.Snapshot()
	if next.Thought != "先检查 antigravity.go\n\n再检查 Chat.swift" || len(next.Plan) != 1 || next.PlanVersion == 0 {
		t.Fatalf("missing thought separator or plan: %+v", next)
	}
	feed.Thought("agent_thought_chunk", json.RawMessage(`{"type":"text","text":"`+strings.Repeat("思", 7000)+`"}`))
	trimmed, _ := feed.Snapshot()
	if !utf8.ValidString(trimmed.Thought) || !strings.HasPrefix(trimmed.Thought, "…\n") || len(trimmed.Thought) > 16<<10 {
		t.Fatalf("thought did not trim safely: len=%d valid=%v", len(trimmed.Thought), utf8.ValidString(trimmed.Thought))
	}
	feed.Finish("")
	done, _ := feed.Snapshot()
	if done.TurnID != 1 || done.ElapsedMS == nil || done.Outcome != "" {
		t.Fatalf("unknown stop reason dropped turn metadata: %+v", done)
	}
}
