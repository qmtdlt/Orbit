package history

import (
	"context"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

func TestRecentHistoryOnlyDropsAWindowPastTheMessageLimit(t *testing.T) {
	tr := transcript{recent: true, positions: map[string]int{}}
	for i := range historyMessages - 1 {
		id := strconv.Itoa(i)
		tr.messages = append(tr.messages, Change{ID: id, Message: Message{Role: "user", Text: "x"}})
		tr.positions[id] = i
		tr.size++
	}
	chunk := []byte(`{"sessionId":"s","update":{"sessionUpdate":"agent_message_chunk","messageId":"reply","content":{"type":"text","text":"z"}}}`)
	tr.observe("s", "session/update", chunk)
	tr.observe("s", "session/update", chunk)
	if tr.err != nil || tr.window != 0 || len(tr.messages) != historyMessages {
		t.Fatal("a replay that just fits must remain complete")
	}
	tr.observe("s", "session/update", []byte(`{"sessionId":"s","update":{"sessionUpdate":"user_message","messageId":"last","content":[{"type":"text","text":"next"}]}}`))
	if tr.err != nil || tr.window == 0 || len(tr.messages) > recentMessages || len(tr.positions) != len(tr.messages) {
		t.Fatal("recent history was not bounded")
	}
	tr.observe("s", "session/update", chunk)
	if got := tr.messages[tr.positions["reply"]].Text; got != "zzz" {
		t.Fatal("fragment builder no longer matched its retained message")
	}
	if _, ok := tr.positions["0"]; ok || tr.messages[len(tr.messages)-1].ID != "last" {
		t.Fatal("only the old prefix should have been dropped")
	}
}

func TestRecentHistoryKeepsValidUTF8AndStrictReadStillFails(t *testing.T) {
	text := strings.Repeat("界", historyBytes/3) + strings.Repeat("x", historyBytes%3)
	newTranscript := func(recent bool) transcript {
		return transcript{recent: recent, positions: map[string]int{"large": 0}, size: len(text), messages: []Change{{ID: "large", Message: Message{Role: "assistant", Text: text}}}}
	}
	tr := newTranscript(true)
	tr.trimHistory()
	if tr.window != 0 {
		t.Fatal("exactly 16 MiB must fit")
	}
	chunk := []byte(`{"sessionId":"s","update":{"sessionUpdate":"agent_message_chunk","messageId":"large","content":{"type":"text","text":"结束"}}}`)
	tr.observe("s", "session/update", chunk)
	tail := tr.messages[0].Text
	if tr.err != nil || tr.window == 0 || len(tail) > recentBytes || tr.size != len(tail) || !utf8.ValidString(tail) || !strings.HasSuffix(tail, "结束") {
		t.Fatal("oversized reply lost its UTF-8 suffix")
	}
	strict := newTranscript(false)
	strict.observe("s", "session/update", chunk)
	if strict.err != ErrHistoryLimit {
		t.Fatal("full history endpoint returned a partial reply")
	}
}

func fullRecentWindow() *agySession {
	w := &agySession{id: "s", transcript: transcript{recent: true, window: 1, positions: map[string]int{}}}
	for i := range recentMessages {
		id := strconv.Itoa(i)
		w.transcript.messages = append(w.transcript.messages, Change{ID: id, Message: Message{Role: "user", Text: "x"}})
		w.transcript.positions[id] = i
		w.transcript.size++
	}
	return w
}

func TestAntigravityRejectedProvisionalRowRestoresEvictedPrefix(t *testing.T) {
	t.Setenv("ORBIT_TEST_V1_RETRY", "1")
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	c, err := acp.Start(ctx, []string{os.Args[0], "-test.run=^TestV1RetryAdapter$"})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	w := fullRecentWindow()
	w.client = c
	before, err := w.batch("")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Prompt("discard me", "key"); err == nil {
		t.Fatal("expected a rejected prompt")
	}
	after, err := w.batch("")
	if err != nil || before.Cursor != after.Cursor || len(after.Changes) != recentMessages || len(w.transcript.positions) != recentMessages || w.transcript.size != recentMessages {
		t.Fatal("a rejected provisional row lost a prefix of the previous window")
	}
}

func TestAntigravityRecentWindowInvalidatesDeltasAndKeepsTheNextCursor(t *testing.T) {
	w := fullRecentWindow()
	first, err := w.batch("")
	if err != nil || !first.Truncated || first.Cursor == "" {
		t.Fatal("expected a recent replay and cursor")
	}
	w.appendMessage("assistant", agyUpdate{Kind: "agent_message_chunk", Content: []byte(`{"type":"text","text":"a"}`)})
	reset, err := w.batch(first.Cursor)
	if err != nil || !reset.Reset || !reset.Truncated || reset.Cursor == first.Cursor || len(reset.Changes) >= len(first.Changes) {
		t.Fatal("a new window must replace the previous snapshot")
	}
	if !fromReplay(reset, "older").Truncated || len(fromReplay(reset, reset.Cursor).Changes) != 0 {
		t.Fatal("cached replay lost window metadata or repeated unchanged rows")
	}
	w.appendMessage("assistant", agyUpdate{Kind: "agent_message_chunk", Content: []byte(`{"type":"text","text":"b"}`)})
	delta, err := w.batch(reset.Cursor)
	if err != nil || delta.Reset || len(delta.Changes) != 1 || !delta.Changes[0].Append || delta.Changes[0].Text != "b" {
		t.Fatal("a resumed cursor should be incremental")
	}
}
