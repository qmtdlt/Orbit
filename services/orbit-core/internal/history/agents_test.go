package history

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

func TestAntigravityTurnStatus(t *testing.T) {
	w := agySession{client: &acp.Client{}, phase: "idle", changed: make(chan struct{})}
	w.turn.Start()
	w.setPhase("working")
	if running, _ := w.Snapshot(); running.TurnID != 1 || running.ActiveTurn != 0 || running.ElapsedMS != nil || running.Outcome != "" {
		t.Fatalf("unexpected Antigravity status: %+v", running)
	}
	w.turn.Finish(agyOutcome("end_turn", nil))
	w.setPhase("idle")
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
			Params struct{ ProtocolVersion int }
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
