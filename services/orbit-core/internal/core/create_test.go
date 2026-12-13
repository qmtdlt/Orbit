package core

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type newArchive struct {
	Archive
	calls            int
	failure          error
	writer           *defaultsWriter
	started, proceed chan struct{}
}

func (a *newArchive) NewWriter(_ context.Context, project string) (string, history.Writer, error) {
	a.calls++
	if a.failure != nil {
		return "", nil, a.failure
	}
	if project != "project" {
		return "", nil, history.ErrMissingProject
	}
	if a.started != nil {
		close(a.started)
		<-a.proceed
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
	a.failure = acp.ProtocolError("agent closed stdout before response")
	if w := post("project", token); w.Code != 502 || !strings.Contains(w.Body.String(), "codex-acp") ||
		strings.Contains(w.Body.String(), a.failure.Error()) {
		t.Fatalf("expected a safe adapter diagnostic: %s", w.Body.String())
	}
	a.failure = nil
	// Saturated history reads must not prevent a new writer from opening.
	for range cap(s.slots) {
		s.slots <- struct{}{}
	}
	a.started, a.proceed = make(chan struct{}), make(chan struct{})
	first, retry := make(chan *httptest.ResponseRecorder, 1), make(chan *httptest.ResponseRecorder, 1)
	go func() { first <- post("project", token) }()
	select {
	case <-a.started:
	case <-time.After(time.Second):
		close(a.proceed)
		t.Fatal("creation waited for a read slot")
	}
	go func() { retry <- post("project", token) }()
	select {
	case <-retry:
		close(a.proceed)
		t.Fatal("retry returned before the original creation completed")
	case <-time.After(30 * time.Millisecond):
	}
	close(a.proceed)
	w := <-first
	if dup := <-retry; dup.Code != 200 || dup.Body.String() != w.Body.String() {
		t.Fatal("concurrent retry did not receive the original result")
	}
	for range cap(s.slots) {
		<-s.slots
	}
	var row history.Session
	if w.Code != 201 || json.Unmarshal(w.Body.Bytes(), &row) != nil || row.ID != "new-id" || row.Project != "project" {
		t.Fatalf("bad session: %s", w.Body.String())
	}
	if dup := post("project", token); dup.Code != 200 || dup.Body.String() != w.Body.String() || a.calls != 3 {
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
	if known, empty := s.newSessionState(row.ID); known || !empty {
		t.Fatal("released blank session would attempt to read missing history")
	}
	s.writeMu.Lock()
	s.creates["agy-key"] = &creation{row: history.Session{ID: "agy-new"}, attempted: true, until: time.Now().Add(time.Minute)}
	s.writeMu.Unlock()
	if known, empty := s.newSessionState("agy-new"); known || empty {
		t.Fatal("attempted Antigravity session should fall through to HasSession lookup")
	}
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
