package core

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type newArchive struct {
	Archive
	calls  int
	writer *defaultsWriter
}

func (a *newArchive) NewWriter(_ context.Context, project string) (string, history.Writer, error) {
	a.calls++
	if project != "project" {
		return "", nil, history.ErrMissingProject
	}
	a.writer = &defaultsWriter{stubWriter: stubWriter{done: make(chan struct{})}}
	return "new-id", a.writer, nil
}

func TestCreateSessionPermissionAndRetry(t *testing.T) {
	const origin = "https://orbit.example"
	a := &newArchive{}
	s, err := New(a, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, d, ok := s.p.claim(s.p.inviteNew(), "phone")
	if !ok || s.p.decide(d.ID, true) != nil {
		t.Fatal("pair")
	}
	post := func(project, token string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", origin+"/v1/projects/"+project+"/sessions", strings.NewReader(`{"requestId":"repeat-create-1234","model":"Pro","reasoning_effort":"high"}`))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, r)
		return w
	}
	if post("project", "unpaired").Code != 401 || post("project", token).Code != 403 || a.calls != 0 {
		t.Fatal("unauthorized creation")
	}
	if err := s.p.allowPrompt(d.ID, true); err != nil {
		t.Fatal(err)
	}
	if post("unknown", token).Code != 404 {
		t.Fatal("unknown project accepted")
	}
	w := post("project", token)
	var row history.Session
	if w.Code != 201 || json.Unmarshal(w.Body.Bytes(), &row) != nil || row.ID != "new-id" || row.Project != "project" {
		t.Fatalf("bad session: %s", w.Body.String())
	}
	if dup := post("project", token); dup.Code != 200 || dup.Body.String() != w.Body.String() || a.calls != 2 {
		t.Fatal("duplicate session")
	}
	if post("different", token).Code != 409 {
		t.Fatal("request id reused across projects")
	}
	if strings.Join(a.writer.applied, ",") != "model=Pro,reasoning_effort=high" {
		t.Fatalf("settings before first message: %v", a.writer.applied)
	}
	s.writeMu.Lock()
	session := s.writers[row.ID]
	s.stopWriter(row.ID, session)
	s.writeMu.Unlock()
	<-session.closed
}

type defaultsWriter struct {
	stubWriter
	applied []string
}

func (v *defaultsWriter) Snapshot() (acp.Live, <-chan struct{}) {
	choices := []acp.Option{{ID: "model", Choices: []acp.Choice{{Value: "Pro"}}}}
	if len(v.applied) > 0 {
		choices = append(choices, acp.Option{ID: "reasoning_effort", Choices: []acp.Choice{{Value: "high"}}})
	}
	return acp.Live{Options: choices}, nil
}
func (v *defaultsWriter) Configure(id, value string) error {
	v.applied = append(v.applied, id+"="+value)
	return nil
}
