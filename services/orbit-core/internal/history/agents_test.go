package history

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

func TestAntigravityNegotiatedSlashCommands(t *testing.T) {
	w := agySession{id: "s", client: &acp.Client{CanFork: true}}
	event := func(body string) {
		w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":`+body+`}`))
	}
	event(`{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"compact"},{"name":"goal"},{"name":"logout"}]}`)
	event(`{"sessionUpdate":"config_option_update","configOptions":[{"id":"mode","type":"select","currentValue":"default","options":[{"value":"default","name":"Default"},{"value":"plan","name":"Plan"}]}]}`)
	first, _ := w.Snapshot()
	if !slices.Equal(first.Commands, []string{"compact", "goal", "plan", "btw"}) || first.Goal != nil || len(first.GoalActions) > 0 {
		t.Fatalf("invalid AGY capabilities: %+v", first)
	}
	event(`{"sessionUpdate":"available_commands_update","availableCommands":[]}`)
	event(`{"sessionUpdate":"current_mode_update","currentModeId":"plan"}`)
	second, _ := w.Snapshot()
	if !slices.Equal(second.Commands, []string{"plan", "btw"}) || second.Options[0].Current != "plan" || first.Options[0].Current != "default" {
		t.Fatalf("stale AGY command or mode: %+v", second)
	}
}

func TestAntigravityTurnStatus(t *testing.T) {
	w := agySession{client: &acp.Client{}}
	w.live.Start("prompt")
	if running, _ := w.Snapshot(); running.TurnID != 1 || running.ActiveTurn != 1 || running.ElapsedMS != nil || running.Outcome != "" {
		t.Fatalf("unexpected Antigravity status: %+v", running)
	}
	w.live.Finish(agyOutcome("end_turn", nil))
	if done, _ := w.Snapshot(); done.TurnID != 1 || done.Outcome != "completed" || done.ElapsedMS == nil || done.ActiveTurn != 0 {
		t.Fatalf("missing completion: %+v", done)
	}
	if agyOutcome("cancelled", nil) != "stopped" || agyOutcome("end_turn", errors.New("rpc")) != "failed" || agyOutcome("unknown", nil) != "" {
		t.Fatal("incorrect Antigravity stop reason")
	}
}

func TestAgentsCatalogIsolation(t *testing.T) {
	root := t.TempDir()
	cmd := []string{os.Args[0], "-test.run=^TestCatalogAdapter$"}
	t.Setenv("ORBIT_TEST_CATALOG_ROOT", root)
	t.Setenv("CODEX_HOME", root)
	agents := NewAgents(&Reader{Command: cmd}, "")
	t.Cleanup(func() { closeTestReaders(agents.primary) })
	agents.agy.Command = cmd
	store, err := LoadProjectStore(filepath.Join(root, "projects.json"))
	if err != nil {
		t.Fatal(err)
	}
	agents.SetProjects(store)
	codexSaved, err := store.Add(filepath.Join(root, "codex-saved"), false)
	if err != nil {
		t.Fatal(err)
	}
	agySaved, err := store.Add(filepath.Join(root, "agy-saved"), true)
	if err != nil {
		t.Fatal(err)
	}

	shared := folderProject(filepath.Join(root, "shared"))
	scratch := folderProject(filepath.Join(root, "scratch"))
	state, err := json.Marshal(map[string]any{"thread-projectless-output-directories": map[string]string{
		"scratch-chat": filepath.Join(scratch.Path, "outputs"),
	}})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, ".codex-global-state.json"), state, 0600); err != nil {
		t.Fatal(err)
	}

	cat, err := agents.Catalog(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	codexOnly := folderProject(filepath.Join(root, "codex-only"))
	wantProjects := map[string]int{
		codexSaved.ID: 0, agySaved.ID: 0, codexOnly.ID: 1,
		shared.ID: 2, agyPrefix + shared.ID: 1, agyPrefix + scratch.ID: 1,
	}
	counts := map[string]int{}
	for _, p := range cat.Projects {
		counts[p.ID] = p.Count
	}
	if len(cat.Projects) != len(wantProjects) || !reflect.DeepEqual(counts, wantProjects) {
		t.Fatalf("project counts = %v, want %v", counts, wantProjects)
	}
	wantSessions := map[string]string{
		"shared": shared.ID, "second": shared.ID, "codex-only": codexOnly.ID,
		"agy-shared": agyPrefix + shared.ID, "agy-scratch": agyPrefix + scratch.ID,
	}
	if len(cat.Sessions) != len(wantSessions) {
		t.Fatalf("unexpected sessions: %v", cat.Sessions)
	}
	for id, project := range wantSessions {
		if s := cat.Sessions[id]; s.ID != id || s.Project != project {
			t.Errorf("session %q = %+v, want project %q", id, s, project)
		}
	}
}

// Both adapters list the same Codex-projectless workspace and shared session ID.
func TestCatalogAdapter(t *testing.T) {
	root := os.Getenv("ORBIT_TEST_CATALOG_ROOT")
	if root == "" {
		return
	}
	in, out := json.NewDecoder(os.Stdin), json.NewEncoder(os.Stdout)
	var version int
	for {
		var req struct {
			ID     int
			Method string
			Params struct {
				ProtocolVersion int
				SessionID       string
				ReplayFrom      struct{ CursorID string }
			}
		}
		if err := in.Decode(&req); err != nil {
			return
		}
		var result map[string]any
		switch req.Method {
		case "initialize":
			version = req.Params.ProtocolVersion
			result = map[string]any{"protocolVersion": version}
			if version == 1 {
				result["agentCapabilities"] = map[string]bool{"loadSession": true}
			} else {
				result["capabilities"] = map[string]any{"session": struct{}{}}
				result["_meta"] = map[string]any{"sessionRead": map[string]bool{"supported": true}}
			}
		case "session/list":
			rows := []acp.SessionInfo{
				{ID: "shared", Cwd: filepath.Join(root, "shared")},
				{ID: "scratch", Cwd: filepath.Join(root, "scratch")},
			}
			if version == 1 {
				rows = append(rows, acp.SessionInfo{ID: "relative", Cwd: "relative"})
			} else {
				rows = append(rows, acp.SessionInfo{ID: "codex-only", Cwd: filepath.Join(root, "codex-only")},
					acp.SessionInfo{ID: "second", Cwd: filepath.Join(root, "shared")})
			}
			result = map[string]any{"sessions": rows}
		case "_session/read":
			result = map[string]any{"cursorId": "next"}
			if req.Params.ReplayFrom.CursorID != "" {
				switch req.Params.SessionID {
				case "missing-cursor":
					result = map[string]any{}
				case "frozen-cursor":
					result["cursorId"] = req.Params.ReplayFrom.CursorID
					_ = out.Encode(map[string]any{
						"jsonrpc": "2.0", "method": "session/update",
						"params": map[string]any{"sessionId": req.Params.SessionID, "update": map[string]any{
							"sessionUpdate": "agent_message_chunk", "messageId": "m",
							"content": map[string]string{"type": "text", "text": "must not append twice"},
						}},
					})
				}
			}
		default:
			t.Fatalf("unexpected method %q", req.Method)
		}
		if err := out.Encode(map[string]any{"jsonrpc": "2.0", "id": req.ID, "result": result}); err != nil {
			t.Fatal(err)
		}
	}
}

func TestAgentsCatalogEmptyAntigravity(t *testing.T) {
	agents := NewAgents(&Reader{}, "")
	p := folderProject(t.TempDir())
	agents.primary.catalog.Store(&Catalog{Projects: []Project{p}})
	agents.agy.catalog.Store(&Catalog{})
	for _, r := range []*Reader{agents.primary, agents.agy} {
		r.expires = time.Now().Add(time.Minute)
	}
	cat, err := agents.Catalog(t.Context())
	if err != nil || !reflect.DeepEqual(cat.Projects, []Project{p}) {
		t.Fatalf("unexpected catalog: %+v, error: %v", cat, err)
	}
	_, _, err = agents.NewWriter(t.Context(), agyPrefix+p.ID)
	if !errors.Is(err, ErrMissingProject) {
		t.Fatalf("new writer for stale mirrored project: got %v, want ErrMissingProject", err)
	}
}

func TestPartialCatalogRetainsSavedFolders(t *testing.T) {
	for _, failed := range []string{"Codex", "Antigravity"} {
		t.Run(failed, func(t *testing.T) {
			root := t.TempDir()
			store, err := LoadProjectStore(filepath.Join(root, "projects.json"))
			if err != nil {
				t.Fatal(err)
			}
			saved, err := store.Add(filepath.Join(root, "测试"), failed == "Antigravity")
			if err != nil {
				t.Fatal(err)
			}
			agents := NewAgents(&Reader{}, "")
			agents.SetProjects(store)
			healthy, unavailable := agents.agy, agents.primary
			sessionID := "agy-live"
			if failed == "Antigravity" {
				healthy, unavailable = agents.primary, agents.agy
				sessionID = "live"
			}
			unavailable.Command = nil
			// Both providers use the same folder. Only the healthy one has a session.
			p := folderProject(saved.Path)
			p.Count = 1
			_, revision := store.snapshot()
			healthy.catalog.Store(&Catalog{
				source:   catalogSource{store, revision},
				Projects: []Project{p},
				Sessions: map[string]Session{"live": {ID: "live", Project: p.ID}},
			})
			healthy.expires = time.Now().Add(time.Minute)
			cat, err := agents.Catalog(t.Context())
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(cat.UnavailableAgents, []string{failed}) || unavailable.catalog.Load() != nil {
				t.Fatal("partial catalog marked healthy or cached")
			}
			if len(cat.Projects) != 2 || !slices.Contains(cat.Projects, saved) || len(cat.Sessions) != 1 ||
				cat.Sessions[sessionID].ID != sessionID || cat.Sessions[sessionID].Project == saved.ID {
				t.Fatalf("incorrect partial catalog: %+v", cat)
			}
			if err := store.Remove(saved.ID); err != nil {
				t.Fatal(err)
			}
			listed, removed := store.SplitByVisibility(cat.Projects)
			if len(listed) != 1 || !reflect.DeepEqual(removed, []Project{saved}) {
				t.Fatalf("removed folder became visible: %v", listed)
			}
		})
	}
}

func TestAntigravityLiveAndTranscript(t *testing.T) {
	w := agySession{id: "s", client: &acp.Client{}, transcript: transcript{positions: map[string]int{}}}
	event := func(update string) acp.Live {
		w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":`+update+`}`))
		live, _ := w.Snapshot()
		return live
	}
	w.live.Wake()
	if h := event(`{"sessionUpdate":"tool_call","toolCallId":"past","title":"Past"}`); len(h.Activity) != 0 {
		t.Fatal("replay leaked historic tools")
	}
	w.busy = true
	w.live.Start("user")
	_, changed := w.Snapshot()
	thought := event(`{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"private"}}`)
	if thought.Phase != "thinking" || thought.Text != "" || thought.Thought != "private" {
		t.Fatal("thought should update phase and thought preview without leaking into answer text")
	}
	select {
	case <-changed:
	default:
		t.Fatal("thought did not wake live reader")
	}
	started := event(`{"sessionUpdate":"tool_call","toolCallId":"x","title":"Read","kind":"read","status":"in_progress"}`)
	done := event(`{"sessionUpdate":"tool_call_update","toolCallId":"x","status":"completed"}`)
	if started.Phase != "working" || started.ActivityVersion == 0 || done.ActivityVersion <= started.ActivityVersion ||
		len(done.Activity) != 1 || done.Activity[0].Status != "completed" || done.Activity[0].Kind != "read" {
		t.Fatal("tool delta lost its presentation fields")
	}
	event(`{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"a"}}`)
	reply := event(`{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"b"}}`)
	full := event(`{"sessionUpdate":"agent_message","content":[{"type":"text","text":"abc"}]}`)
	batch, err := w.batch("")
	if err != nil || len(batch.Changes) != 1 || reply.Text != "ab" || reply.Phase != "answering" ||
		full.ID != reply.ID || full.Text != "abc" || full.Epoch == reply.Epoch ||
		batch.Changes[0].ID != full.ID || batch.Changes[0].Text != full.Text {
		t.Fatal("preview and transcript disagree")
	}
}

// Synthetic v1 server. The first two attempts fail without a user echo.
// Only a session/cancel notification completes the third prompt.
func TestV1RetryAdapter(t *testing.T) {
	if os.Getenv("ORBIT_TEST_V1_RETRY") != "1" {
		return
	}
	in, out := json.NewDecoder(os.Stdin), json.NewEncoder(os.Stdout)
	for i := 0; i < 3; i++ {
		var req struct {
			ID     int
			Method string
		}
		if in.Decode(&req) != nil || req.Method != "session/prompt" {
			return
		}
		response := map[string]any{"jsonrpc": "2.0", "id": req.ID}
		switch i {
		case 0:
			response["error"] = map[string]int{"code": -32602}
		case 1:
			response["result"] = struct{}{}
		case 2:
			var cancel struct {
				ID     *int
				Method string
				Params struct{ SessionID string }
			}
			if in.Decode(&cancel) != nil || cancel.ID != nil || cancel.Method != "session/cancel" || cancel.Params.SessionID != "s" {
				return
			}
			response["result"] = map[string]string{"stopReason": "cancelled"}
		}
		if out.Encode(response) != nil {
			return
		}
	}
	// Keep the child alive until the parent has consumed the last response.
	_ = in.Decode(&struct{}{})
}

func TestAntigravityRetryAndStop(t *testing.T) {
	t.Setenv("ORBIT_TEST_V1_RETRY", "1")
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	c, err := acp.Start(ctx, []string{os.Args[0], "-test.run=^TestV1RetryAdapter$"})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	w := agySession{id: "s", client: c, transcript: transcript{positions: map[string]int{}}}
	w.live.Wake()
	for range 2 {
		if _, err := w.Prompt("hello", "key"); err == nil {
			t.Fatal("missing prompt failure")
		}
		if b, err := w.batch(""); err != nil || len(b.Changes) != 0 {
			t.Fatal("failed prompt remained in transcript")
		}
	}
	_, changed := w.Snapshot()
	result := make(chan error, 1)
	go func() { _, err := w.Prompt("hello", "key"); result <- err }()
	select {
	case <-changed:
	case <-ctx.Done():
		t.Fatal("prompt did not start")
	}
	live, _ := w.Snapshot()
	if live.ActiveTurn == 0 || w.CancelTurn(ctx, live.ActiveTurn) != nil {
		t.Fatal("cancel failed")
	}
	if err := <-result; err != nil {
		t.Fatal(err)
	}
	ended, _ := w.Snapshot()
	b, err := w.batch("")
	if ended.ActiveTurn != 0 || ended.Outcome != "stopped" || err != nil || len(b.Changes) != 1 || b.Changes[0].ID != live.PromptMessageID {
		t.Fatal("retry or cancellation lost the single user row")
	}
}

func TestAntigravityModeOptions(t *testing.T) {
	w := agySession{id: "s", client: &acp.Client{}, transcript: transcript{positions: map[string]int{}}}
	w.live.Wake()
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"config_option_update","configOptions":[{"id":"model","type":"select","currentValue":"gemini-4-neon","options":[{"value":"gemini-4-neon","name":"Gemini 4 Neon"}]},{"id":"mode","type":"select","currentValue":"default","options":[{"value":"default","name":"Default"},{"value":"auto","name":"Auto"}]}]}}`))
	snap, _ := w.Snapshot()
	if len(snap.Options) != 2 || snap.Options[1].ID != "mode" || snap.Options[1].Current != "default" {
		t.Fatalf("unexpected mode options: %+v", snap.Options)
	}
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"current_mode_update","currentModeId":"auto"}}`))
	updated, _ := w.Snapshot()
	if updated.Options[1].Current != "auto" || snap.Options[1].Current != "default" {
		t.Fatalf("current_mode_update did not clone and update mode: before=%+v after=%+v", snap.Options[1], updated.Options[1])
	}
	// Grouped select options should be flattened cleanly.
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"config_option_update","configOptions":[{"id":"model","type":"select","currentValue":"g4","options":[{"group":"Gemini","name":"Gemini","options":[{"value":"g4","name":"Gemini 4"}]}]}]}}`))
	grouped, _ := w.Snapshot()
	if len(grouped.Options) != 1 || len(grouped.Options[0].Choices) != 1 || grouped.Options[0].Choices[0].Value != "g4" {
		t.Fatalf("grouped options not flattened: %+v", grouped.Options)
	}
}

func TestAntigravitySplitsRepliesAcrossToolsAndBatchesIncrementally(t *testing.T) {
	w := agySession{id: "s", client: &acp.Client{}, transcript: transcript{positions: map[string]int{}}}
	w.live.Wake()
	w.busy = true
	w.live.Start("agy/1/user")
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"先看文件。"}}}`))
	firstBatch, err := w.batch("")
	if err != nil || !firstBatch.Reset || len(firstBatch.Changes) != 1 || firstBatch.Changes[0].Text != "先看文件。" {
		t.Fatalf("unexpected first batch: %+v, %v", firstBatch, err)
	}
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Read a.go","kind":"read","status":"in_progress"}}`))
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"tool_call_update","toolCallId":"t1","status":"completed"}}`))
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"### 结论"}}}`))
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":" 已定位"}}}`))
	snap, _ := w.Snapshot()
	if len(snap.Activity) != 1 || snap.Activity[0].BeforeMessageID != snap.ID || snap.Text != "### 结论 已定位" {
		t.Fatalf("tool boundary did not split assistant reply: %+v", snap)
	}
	delta, err := w.batch(firstBatch.Cursor)
	if err != nil || delta.Reset || len(delta.Changes) != 1 || delta.Changes[0].Append || delta.Changes[0].Text != "### 结论 已定位" {
		t.Fatalf("expected incremental new-message delta: %+v, %v", delta, err)
	}
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"！"}}}`))
	tail, err := w.batch(delta.Cursor)
	if err != nil || tail.Reset || len(tail.Changes) != 1 || !tail.Changes[0].Append || tail.Changes[0].Text != "！" {
		t.Fatalf("expected incremental append delta: %+v, %v", tail, err)
	}
}

func TestAntigravityReplaySeparatesConsecutiveUserTurns(t *testing.T) {
	w := agySession{id: "s", client: &acp.Client{}, transcript: transcript{positions: map[string]int{}}}
	w.live.Wake()
	// Replay two user prompts where the first turn stopped after thinking/tool with no reply text.
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"第一问"}}}`))
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"思考中"}}}`))
	w.observe("session/update", json.RawMessage(`{"sessionId":"s","update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"第二问"}}}`))
	batch, err := w.batch("")
	if err != nil || len(batch.Changes) != 2 || batch.Changes[0].Text != "第一问" || batch.Changes[1].Text != "第二问" {
		t.Fatalf("consecutive replayed user prompts merged: %+v, %v", batch, err)
	}
}
