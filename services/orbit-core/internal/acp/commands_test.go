package acp

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestStatusResultSurvivesNextPromptWithoutBecomingAnAnswer(t *testing.T) {
	w := &Writer{session: "main"}
	w.live.event("user_message_chunk", "", "ask", json.RawMessage(`{"type":"text","text":"/status"}`))
	w.live.event("state_update", "running", "", nil)
	w.live.event("agent_message_chunk", "", "result", json.RawMessage(`{"type":"text","text":"remaining: 90%"}`))
	w.live.event("state_update", "idle", "", nil)
	data, _ := w.Snapshot()
	if data.CommandStatus == nil || data.CommandStatus.Text != "remaining: 90%" || data.ID != "" || data.Text != "" || w.Busy() {
		t.Fatalf("invalid status preview: %+v", data)
	}
	w.live.event("user_message_chunk", "", "next", json.RawMessage(`{"type":"text","text":"next"}`))
	w.live.event("agent_message_chunk", "", "answer", json.RawMessage(`{"type":"text","text":"hello"}`))
	again, _ := w.Snapshot()
	if again.CommandStatus != data.CommandStatus || again.Text != "hello" {
		t.Fatalf("transient state leaked into next prompt: %+v", again)
	}
}

func TestResumeUsesPromptReceiptAndPauseUsesExtension(t *testing.T) {
	var sent bytes.Buffer
	w := &Writer{client: &Client{GoalActions: []string{"pause", "resume"}, writer: json.NewEncoder(&sent)}, session: "session", responses: make(chan frame, 2)}
	w.responses <- frame{ID: json.RawMessage("1"), Result: json.RawMessage(`{"messageId":"id"}`)}
	w.responses <- frame{ID: json.RawMessage("2"), Result: json.RawMessage("{}")}
	if w.ControlGoal("resume") != nil || w.ControlGoal("pause") != nil {
		t.Fatal("goal actions failed")
	}
	lines := strings.Split(strings.TrimSpace(sent.String()), "\n")
	if len(lines) != 2 || !strings.Contains(lines[0], `"session/prompt"`) || !strings.Contains(lines[0], `"/goal resume"`) ||
		!strings.Contains(lines[1], `"_session/goal"`) {
		t.Fatalf("unexpected goal RPCs: %s", sent.String())
	}
}

func TestV1NotificationsWaitForAppliedResponse(t *testing.T) {
	reader, writer := io.Pipe()
	defer writer.Close()
	in := &bytes.Buffer{}
	c := &Client{reader: bufio.NewScanner(reader), out: reader, in: nopWriteCloser{in}, writer: json.NewEncoder(in), done: make(chan struct{})}
	defer close(c.done)
	events := make(chan string, 2)
	c.StartListening(func(method string, _ json.RawMessage) { events <- method })
	go func() {
		_, _ = io.WriteString(writer, `{"jsonrpc":"2.0","method":"available"}
{"jsonrpc":"2.0","id":1,"result":{}}
{"jsonrpc":"2.0","method":"changed"}
`)
	}()
	applied, err := c.CallWithSent("configure", struct{}{}, &struct{}{}, nil, nil)
	if err != nil || len(events) != 1 || <-events != "available" {
		t.Fatalf("notification order before commit, %v", err)
	}
	applied()
	select {
	case got := <-events:
		if got != "changed" {
			t.Fatal(got)
		}
	case <-time.After(time.Second):
		t.Fatal("missing idle notification")
	}
}

type nopWriteCloser struct{ io.Writer }

func (nopWriteCloser) Close() error { return nil }

func TestCommandAndGoalUpdatesAreSessionScoped(t *testing.T) {
	w := &Writer{session: "main", client: &Client{CanFork: true, GoalActions: []string{"pause", "clear"}}}
	event := func(body string) {
		w.observe("session/update", json.RawMessage(`{"sessionId":"main","update":`+body+`}`))
	}
	event(`{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"goal"},{"name":"status"},{"name":"status"},{"name":"logout"},{"name":"review","type":"skill"},{"name":"compact"}]}`)
	event(`{"sessionUpdate":"config_option_update","configOptions":[{"configId":"collaboration_mode","type":"select","currentValue":"default","options":[{"value":"plan"},{"value":"default"}]}]}`)
	event(`{"sessionUpdate":"session_info_update","_meta":{"jetbrains":{"air":{"goal":{"objective":"ship","status":"active","tokensUsed":34}}}}}`)
	event(`{"sessionUpdate":"session_info_update","_meta":{"promptSuggestions":{"suggestions":[]}}}`)
	first, _ := w.Snapshot()
	if !slices.Equal(first.Commands, []string{"goal", "status", "compact", "btw", "plan"}) || first.Goal == nil || first.Goal.TokensUsed != 34 || !first.CanSetGoal || w.Busy() {
		t.Fatalf("bad first snapshot %+v", first)
	}
	w.observe("session/update", json.RawMessage(`{"sessionId":"child","update":{"sessionUpdate":"session_info_update","_meta":{"jetbrains":{"air":{"goal":null}}}}}`))
	if data, _ := w.Snapshot(); data.Goal == nil {
		t.Fatal("child cleared parent goal")
	}
	event(`{"sessionUpdate":"session_info_update","_meta":{"jetbrains":{"air":{"goal":null}}}}`)
	event(`{"sessionUpdate":"available_commands_update","availableCommands":[]}`)
	next, _ := w.Snapshot()
	if next.Goal != nil || next.CanSetGoal || !slices.Equal(next.Commands, []string{"btw", "plan"}) || first.Goal.Objective != "ship" {
		t.Fatalf("stale commands or goal %+v", next)
	}
}

func TestCompactionFollowsEventsNotPromptReceipt(t *testing.T) {
	w := &Writer{session: "s"}
	w.live.event("state_update", "running", "", nil)
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"compaction_update","status":"in_progress"}}`))
	if state, _ := w.Snapshot(); state.Compaction != "in_progress" {
		t.Fatal("missing start")
	}
	w.live.applyEvent("state_update", "idle", "", nil, "cancelled")
	if state, _ := w.Snapshot(); state.Compaction != "cancelled" {
		t.Fatal("stuck compacting")
	}
	w.live.event("state_update", "running", "", nil)
	w.live.setCompaction("completed")
	w.live.event("state_update", "idle", "", nil)
	if state, _ := w.Snapshot(); state.Compaction != "completed" {
		t.Fatal("lost completion")
	}
	w.live.event("user_message", "", "next", nil)
	if state, _ := w.Snapshot(); state.Compaction != "" {
		t.Fatal("old completion leaked")
	}
}

func TestEphemeralSideStreamRejectsParentAndToolOutput(t *testing.T) {
	const stream = `{"id":1,"result":{"turn":{"id":"t"}}}
{"method":"item/agentMessage/delta","params":{"threadId":"parent","turnId":"t","delta":"unrelated"}}
{"method":"item/agentMessage/delta","params":{"threadId":"side","turnId":"old","delta":"late"}}
{"method":"item/agentMessage/delta","params":{"threadId":"side","turnId":"t","itemId":"a","delta":"partial"}}
{"method":"item/completed","params":{"threadId":"side","turnId":"t","item":{"type":"reasoning","text":"hidden"}}}
{"method":"item/completed","params":{"threadId":"side","turnId":"t","item":{"type":"agentMessage","id":"a","text":"answer"}}}
{"method":"turn/completed","params":{"threadId":"side","turn":{"id":"t","status":"completed"}}}
`
	var sent bytes.Buffer
	c := &Client{reader: bufio.NewScanner(strings.NewReader(stream)), writer: json.NewEncoder(&sent)}
	chat := codexSide{client: c, id: "side"}
	var seen []string
	err := chat.Ask("why?", func(text string) { seen = append(seen, text) })
	if err != nil || !slices.Equal(seen, []string{"partial", "answer"}) || !strings.Contains(sent.String(), `"threadId":"side"`) {
		t.Fatalf("wrong output %v, %v", seen, err)
	}
}
