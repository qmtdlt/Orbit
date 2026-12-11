package history

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestProjectlessWorkspaces(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CODEX_HOME", home)
	if len(projectlessWorkspaces()) != 0 {
		t.Fatal("CLI-only home should keep every workspace")
	}
	scratch := filepath.Join(home, "2026-10-12", "scratch")
	adopted := filepath.Join(home, "2026-10-12", "adopted")
	state, err := json.Marshal(map[string]any{
		"electron-owner-value:thread-projectless-output-directories:account": map[string]string{
			"thread1": filepath.Join(scratch, "outputs"),
			"thread2": filepath.Join(adopted, "outputs"),
		},
		"local-projects": map[string]any{"project": map[string]any{"rootPaths": []string{adopted}}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, ".codex-global-state.json"), state, 0600); err != nil {
		t.Fatal(err)
	}
	hidden := projectlessWorkspaces()
	if len(hidden) != 1 || !hidden[projectPathKey(scratch)] {
		t.Fatalf("unexpected hidden workspaces: %v", hidden)
	}
}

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
	if tr.err != nil || len(tr.messages) != 2 || !reflect.DeepEqual(tr.messages[0], Change{Message{Role: "user", Text: "question"}, "a", true}) || !reflect.DeepEqual(tr.messages[1], Change{Message{Role: "assistant", Text: "answer!"}, "b", false}) {
		t.Fatalf("bad transcript: %#v", tr.messages)
	}
}
