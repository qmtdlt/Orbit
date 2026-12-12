package history

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/png"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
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

func TestGeneratedImageUpdates(t *testing.T) {
	tr := transcript{media: media.Store(t.TempDir()), positions: map[string]int{}}
	home := t.TempDir()
	t.Setenv("CODEX_HOME", home)
	var imageBytes bytes.Buffer
	if err := png.Encode(&imageBytes, image.NewRGBA(image.Rect(0, 0, 3, 2))); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(home, "generated_images", "thread", "生成 图.png")
	if err := media.AtomicWrite(path, imageBytes.Bytes()); err != nil {
		t.Fatal(err)
	}
	uri := (&url.URL{Scheme: "file", Path: filepath.ToSlash(path)}).String()
	if runtime.GOOS == "windows" {
		uri = (&url.URL{Scheme: "file", Path: "/" + filepath.ToSlash(path)}).String()
	}
	ref := media.Block{Type: "resource_link", URI: uri}
	observe := func(update map[string]any) {
		frame, err := json.Marshal(map[string]any{"sessionId": "thread", "update": update})
		if err != nil {
			t.Fatal(err)
		}
		tr.observe("thread", "session/update", frame)
	}
	observe(map[string]any{"sessionUpdate": "tool_call", "toolCallId": "create", "title": "Image generation"})
	observe(map[string]any{"sessionUpdate": "tool_call_update", "toolCallId": "create", "rawOutput": map[string]string{"savedPath": path}})
	observe(map[string]any{"sessionUpdate": "tool_call_update", "toolCallId": "update", "content": []map[string]any{{"type": "content", "content": ref}}})
	observe(map[string]any{"sessionUpdate": "agent_message", "messageId": "reply", "content": []media.Block{ref, {Type: "image", URI: uri}}})
	observe(map[string]any{"sessionUpdate": "tool_call_update", "toolCallId": "doc", "content": []map[string]any{{"type": "content", "content": media.Block{Type: "resource_link", URI: "file:///outside.txt"}}}})
	if tr.err != nil || len(tr.messages) != 3 {
		t.Fatalf("expected three image messages, got %d, %v", len(tr.messages), tr.err)
	}
	want := []string{media.ID(imageBytes.Bytes())}
	for _, change := range tr.messages {
		if change.Role != "assistant" || change.Text != "" || !reflect.DeepEqual(change.Images, want) {
			t.Errorf("unexpected image references: %#v", change)
		}
	}
}

func TestFollowLookupUsesListedSessionWithoutRefreshingEitherAgent(t *testing.T) {
	// Neither reader has a runnable adapter. An expired snapshot must still
	// resolve its known IDs without consulting the other provider.
	agents := NewAgents(&Reader{}, "")
	for _, r := range []*Reader{agents.primary, agents.agy} {
		r.catalog.Store(&Catalog{Sessions: map[string]Session{"listed": {ID: "listed"}}})
	}
	for _, id := range []string{"listed", "agy-listed"} {
		known, err := agents.HasSession(context.Background(), id)
		if err != nil || !known {
			t.Fatalf("%s: known=%v err=%v", id, known, err)
		}
	}
	// An unknown ID still needs the current provider's listing.
	agents.primary.expires = time.Now().Add(time.Minute)
	agents.primary.nextMissRefresh = time.Now().Add(time.Second)
	known, err := agents.HasSession(context.Background(), "unlisted")
	if err != nil || known {
		t.Fatalf("unlisted: known=%v err=%v", known, err)
	}
}
