package core

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

func TestSessionSettingsSurviveTakeoverWithoutSharingApproval(t *testing.T) {
	const origin = "https://orbit.example"
	file := filepath.Join(t.TempDir(), "devices.json")
	var current *queuedSettingsWriter
	archive := &stubArchive{open: func(context.Context, string) (history.Writer, error) {
		current = &queuedSettingsWriter{
			stubWriter: stubWriter{done: make(chan struct{})},
			options: []acp.Option{
				{ID: "model", Current: "A", Choices: []acp.Choice{{Value: "A"}, {Value: "B"}}},
				{ID: "mode", Current: "read-only", Choices: []acp.Choice{{Value: "workspace-write"}}},
				{ID: "fast-mode", Current: "off", Choices: []acp.Choice{{Value: "off"}, {Value: "on"}}},
			},
		}
		return current, nil
	}}
	start := func() *Server {
		s, err := New(archive, file, origin, "localhost")
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	s := start()
	pair := func(name string) string {
		token, d, ok := s.p.claim(s.p.inviteNew(), name)
		if !ok || s.p.decide(d.ID, true) != nil || s.p.allowPrompt(d.ID, true) != nil {
			t.Fatal("pair")
		}
		return token
	}
	one, two := pair("phone"), pair("desktop")
	post := func(token, id, action string, payload map[string]string) string {
		t.Helper()
		data, _ := json.Marshal(payload)
		req := httptest.NewRequest(http.MethodPost, origin+"/v1/sessions/"+id+"/"+action, bytes.NewReader(data))
		req.Header.Set("Origin", origin)
		req.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("%s: %s", action, w.Body.String())
		}
		var status writerStatus
		if action == "takeover" && (json.Unmarshal(w.Body.Bytes(), &status) != nil || status.Lease == "") {
			t.Fatal("missing lease")
		}
		return status.Lease
	}
	// An incomplete record must not prevent opening the chat to fix it.
	if err := os.MkdirAll(filepath.Dir(s.settingsPath("chat")), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(s.settingsPath("chat"), []byte(`{"model":"B",`), 0600); err != nil {
		t.Fatal(err)
	}
	lease := post(one, "chat", "takeover", map[string]string{})
	if len(current.changes) != 0 {
		t.Fatal("partial settings applied")
	}
	for _, change := range [][2]string{{"model", "B"}, {"mode", "workspace-write"}, {"reasoning_effort", "high"}, {"fast-mode", "on"}} {
		post(one, "chat", "config", map[string]string{"lease": lease, "configId": change[0], "value": change[1]})
	}
	post(one, "chat", "release", map[string]string{"lease": lease})

	s = start()
	other := post(two, "other", "takeover", map[string]string{})
	if len(current.changes) != 0 {
		t.Fatalf("unrelated conversation changed: %v", current.changes)
	}
	post(two, "other", "release", map[string]string{"lease": other})
	lease = post(two, "chat", "takeover", map[string]string{})
	if !slices.Equal(current.changes, []string{"model", "reasoning_effort", "fast-mode"}) {
		t.Fatalf("wrong settings or approval leaked: %v", current.changes)
	}
	post(two, "chat", "release", map[string]string{"lease": lease})
}

type unchangedOptions struct{ *queuedSettingsWriter }

func (unchangedOptions) Configure(string, string) error { return nil }

func TestUnconfirmedSettingAndWithdrawnRollback(t *testing.T) {
	client := &queuedSettingsWriter{options: []acp.Option{
		{ID: "fast-mode", Current: "on", Choices: []acp.Choice{{Value: "off"}, {Value: "on"}}},
	}}
	if _, err := configureChecked(unchangedOptions{client}, "fast-mode", "off"); err == nil {
		t.Fatal("acknowledgement without the selected value was accepted")
	}
	restore := map[string]string{"fast-mode": "off"}
	v := &writeSession{client: client, box: outbox{path: filepath.Join(t.TempDir(), "queue.json"), Restore: restore}}
	s := &Server{writers: map[string]*writeSession{"chat": v}}
	if err := s.recoverBeforeConfig("chat", v, restore); err != nil {
		t.Fatal(err)
	}
	if len(v.box.Restore) != 0 || client.options[0].Current != "off" {
		t.Fatal("withdrawn prompt did not retire its rollback")
	}
	if _, err := configureChecked(client, "fast-mode", "on"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.prepareSettings("chat", v, nil); err != nil || client.options[0].Current != "on" {
		t.Fatal("next message undid the later choice")
	}
}
