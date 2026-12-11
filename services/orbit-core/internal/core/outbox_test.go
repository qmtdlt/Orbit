package core

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"
)

func TestQueueAndSteer(t *testing.T) {
	const origin = "https://orbit.example"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, req, _ := s.p.claim(s.p.inviteNew(), "phone")
	if err := s.p.decide(req.ID, true); err != nil {
		t.Fatal(err)
	}
	if err := s.p.allowPrompt(req.ID, true); err != nil {
		t.Fatal(err)
	}
	d, _ := s.p.device(token)
	box, err := s.loadOutbox("chat", d)
	if err != nil {
		t.Fatal(err)
	}
	client := &stubWriter{done: make(chan struct{})}
	v := &writeSession{box: box, owner: d.ID, lease: "test-lease", client: client, until: d.Until}
	s.writers["chat"] = v
	client.busy.Store(true)
	const first = "queued-first-0001"
	const second = "queued-second-002"
	const steer = "steer-current-003"
	submit := func(id, mode, text string, want int) {
		t.Helper()
		data, _ := json.Marshal(map[string]string{"lease": v.lease, "text": text, "mode": mode, "requestId": id})
		r := httptest.NewRequest("POST", origin+"/v1/sessions/chat/prompts", bytes.NewReader(data))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("submit %s status %d: %s", id, w.Code, w.Body.String())
		}
	}
	submit(first, "queue", "1", 202)
	submit(second, "queue", "2", 202)
	submit(first, "queue", "1", 202)
	submit(first, "steer", "changed", 409)
	s.dispatch("chat", v)
	if v.delivering != "" {
		t.Fatal("queue joined an active turn")
	}
	submit(steer, "steer", "adjust", 202)
	delivered := func(key string) {
		t.Helper()
		s.dispatch("chat", v)
		deadline := time.Now().Add(3 * time.Second)
		for time.Now().Before(deadline) {
			s.writeMu.Lock()
			finished := !v.operating
			last := v.lastKey
			s.writeMu.Unlock()
			if finished {
				if last != key {
					t.Fatalf("delivered %s, expected %s", last, key)
				}
				return
			}
			time.Sleep(time.Millisecond)
		}
		t.Fatal("delivery did not finish")
	}
	delivered(steer)
	// Reopen the same outbox from disk, including receipts and pending order.
	restored, err := s.loadOutbox("chat", d)
	if err != nil || len(restored.Items) != 2 || restored.Items[0].ID != first {
		t.Fatal("queue not persisted", err)
	}
	v.box = restored
	submit(steer, "steer", "adjust", 200)
	client.busy.Store(false)
	delivered(first)
	s.dispatch("chat", v)
	if len(v.box.Items) != 1 || v.box.Items[0].ID != second || v.delivering != "" {
		t.Fatal("next message did not wait")
	}
	client.busy.Store(false)
	delivered(second)
	if client.calls != 3 || len(v.box.Items) != 0 {
		t.Fatal("delivery duplicated or lost")
	}
	if err := s.p.allowPrompt(d.ID, false); err != nil {
		t.Fatal(err)
	}
	if err := s.p.allowPrompt(d.ID, true); err != nil {
		t.Fatal(err)
	}
	fresh, _ := s.p.device(token)
	next, err := s.loadOutbox("chat", fresh)
	if err != nil || next.path == v.box.path {
		t.Fatal("new grant inherited prior work")
	}
}
