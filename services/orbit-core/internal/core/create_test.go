package core

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type newArchive struct {
	Archive
	calls int
}

func (a *newArchive) NewWriter(_ context.Context, project string) (string, history.Writer, error) {
	a.calls++
	if project != "project" {
		return "", nil, history.ErrMissingProject
	}
	return "new-id", &stubWriter{done: make(chan struct{})}, nil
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
		r := httptest.NewRequest("POST", origin+"/v1/projects/"+project+"/sessions", strings.NewReader(`{"requestId":"repeat-create-1234"}`))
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
	s.writeMu.Lock()
	session := s.writers[row.ID]
	s.stopWriter(row.ID, session)
	s.writeMu.Unlock()
	<-session.closed
}
