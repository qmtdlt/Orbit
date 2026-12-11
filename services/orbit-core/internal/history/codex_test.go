package history

import (
	"encoding/json"
	"testing"
)

func TestTranscript(t *testing.T) {
	tr := transcript{positions: map[string]int{}}
	update := func(session, kind, id string, content any) {
		raw, _ := json.Marshal(map[string]any{"sessionId": session, "update": map[string]any{"sessionUpdate": kind, "messageId": id, "content": content}})
		tr.observe("root", "session/update", raw)
	}
	block := func(text string) map[string]string { return map[string]string{"type": "text", "text": text} }
	update("root", "user_message_chunk", "a", block("question"))
	update("root", "agent_thought_chunk", "secret", block("hidden"))
	update("child", "agent_message_chunk", "child", block("unrelated"))
	update("root", "agent_message_chunk", "b", block("partial"))
	update("root", "agent_message", "b", []any{block("answer")})
	update("root", "agent_message_chunk", "b", block("!"))
	if tr.err != nil || len(tr.messages) != 2 || tr.messages[0] != (Message{"user", "question"}) || tr.messages[1] != (Message{"assistant", "answer!"}) {
		t.Fatalf("bad transcript: %#v", tr.messages)
	}
}
