package core

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type archiveStub struct {
	Archive
	calls int
	err   error
}

func (a *archiveStub) HasSession(_ context.Context, id string) (bool, error) {
	return id == "chat", nil
}

func (a *archiveStub) ArchiveSession(_ context.Context, id string) error {
	a.calls++
	return a.err
}

func TestArchiveSession(t *testing.T) {
	const origin = "https://orbit.example"
	a := &archiveStub{}
	s, err := New(a, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, phone, ok := s.p.claim(s.p.inviteNew(), "phone")
	if !ok || s.p.decide(phone.ID, true) != nil {
		t.Fatal("pair")
	}
	api := s.Public()
	post := func(path string, want int) {
		t.Helper()
		r := httptest.NewRequest("POST", origin+"/v1/sessions/"+path, strings.NewReader("{}"))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		api.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("%s: got %d, want %d: %s", path, w.Code, want, w.Body.String())
		}
	}
	post("chat/archive", 403)
	if err := s.p.allowPrompt(phone.ID, true); err != nil {
		t.Fatal(err)
	}
	post("agy-chat/archive", 400)
	post("unknown/archive", 404)
	client := &stubWriter{}
	client.busy.Store(true)
	s.writers["chat"] = &writeSession{owner: phone.ID, client: client}
	post("chat/archive", 409)
	delete(s.writers, "chat")
	s.archiving["chat"] = true
	post("chat/takeover", 409)
	post("chat/archive", 409)
	delete(s.archiving, "chat")
	d, _ := s.p.device(token)
	box, err := s.loadOutbox("chat", d)
	if err != nil {
		t.Fatal(err)
	}
	box.Items = []queuedMessage{{ID: "pending", Failed: true}}
	if err := box.save(); err != nil {
		t.Fatal(err)
	}
	post("chat/archive", 409)
	if a.calls != 0 {
		t.Fatal("blocked request reached Codex")
	}
	box.Items = nil
	if err := box.save(); err != nil {
		t.Fatal(err)
	}
	s.creates["key"] = &creation{row: history.Session{ID: "chat"}, sent: true, until: time.Now().Add(time.Minute)}
	a.err = errors.New("unavailable")
	post("chat/archive", 502)
	if len(s.includeNewRows(nil, "", &history.Catalog{})) != 1 {
		t.Fatal("failed archive hid the new session")
	}
	a.err = nil
	post("chat/archive", 200)
	if a.calls != 2 || len(s.includeNewRows(nil, "", &history.Catalog{})) != 0 || s.creates["key"] == nil {
		t.Fatal("archived session reappeared or lost its creation key")
	}
}
