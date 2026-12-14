package core

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

const recoveryOrigin = "https://orbit.example"

func recoveryServer(t *testing.T) (*Server, string, Device) {
	t.Helper()
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), recoveryOrigin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, req, ok := s.p.claim(s.p.inviteNew(), "phone")
	if !ok || s.p.decideWithPermissions(req.ID, true, true, false) != nil {
		t.Fatal("pairing failed")
	}
	d, _ := s.p.device(token)
	return s, token, d
}

func TestDetachedOutboxHoldsAndWithdrawsBeforeDispatch(t *testing.T) {
	s, token, d := recoveryServer(t)
	box, _ := s.loadOutbox("chat", d)
	a := queuedMessage{ID: "withdraw-before-1", Mode: "queue", Text: "A"}
	b := queuedMessage{ID: "withdraw-before-2", Mode: "queue", Text: "B"}
	box.Items = []queuedMessage{a, b}
	box.Receipts = []deliveryReceipt{{ID: "earlier", MessageID: "ack"}}
	if err := box.save(); err != nil {
		t.Fatal(err)
	}
	w := httptest.NewRecorder()
	r := httptest.NewRequest("GET", recoveryOrigin+"/v1/sessions/chat/writer", nil)
	r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
	s.Public().ServeHTTP(w, r)
	var status writerStatus
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &status) != nil ||
		status.State != "available" || status.Lease != "" || len(status.Outbox) != 2 ||
		!status.Outbox[0].Failed || status.Receipts["earlier"] != "ack" || status.OutboxVersion == "" {
		t.Fatalf("read should not acquire or resume: %s", w.Body.String())
	}
	client := &stubWriter{}
	v := &writeSession{box: box, owner: d.ID, client: client, until: d.Until}
	v.holdRecovered()
	s.writers["chat"] = v
	s.dispatch("chat", v)
	if v.operating || client.calls != 0 {
		t.Fatal("settings takeover dispatched a recovered item")
	}
	edit := func(id, action string) {
		t.Helper()
		s.lockOutbox("chat")
		defer s.writeMu.Unlock()
		if code, reason := s.updateOutbox("chat", v, id, action); code != 200 {
			t.Fatalf("%s: %s", action, reason)
		}
	}
	edit(a.ID, "remove")
	edit(a.ID, "remove")
	s.dispatch("chat", v)
	if v.operating || !v.box.Items[0].Failed || v.held != 1 {
		t.Fatal("withdrawal started the next recovered message")
	}
	loaded, err := s.loadOutbox("chat", d)
	if err != nil {
		t.Fatal(err)
	}
	for _, writer := range []*writeSession{v, {box: loaded}} {
		code, body := writer.enqueueResult(a.ID, a.hash())
		if code != 409 || body.(map[string]string)["code"] != "request_withdrawn" {
			t.Fatal("late retry resurrected a withdrawn item")
		}
		if code, _ := writer.enqueueResult("new-message-after-edit", a.hash()); code != 0 {
			t.Fatal("new request id was blocked")
		}
	}
	edit(b.ID, "retry")
	if v.held != 0 || v.box.Items[0].Failed {
		t.Fatal("manual retry did not lift the hold")
	}
}

func TestLegacyAntigravityReceiptSurvivesRestart(t *testing.T) {
	s, token, d := recoveryServer(t)
	const id = "agy-chat"
	submit := func(lease string, want int) string {
		t.Helper()
		body, _ := json.Marshal(submission{Lease: lease, RequestID: "legacy-prompt-0123", Text: "one"})
		req := httptest.NewRequest("POST", recoveryOrigin+"/v1/sessions/"+id+"/prompts", bytes.NewReader(body))
		req.Header.Set("Origin", recoveryOrigin)
		req.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, req)
		if w.Code != want {
			t.Fatalf("got %d: %s", w.Code, w.Body.String())
		}
		return w.Body.String()
	}
	open := func(lease string) *stubWriter {
		t.Helper()
		box, err := s.loadOutbox(id, d)
		if err != nil {
			t.Fatal(err)
		}
		client := &stubWriter{}
		s.writers[id] = &writeSession{box: box, owner: d.ID, client: client, until: d.Until, lease: lease}
		return client
	}
	first := open("one")
	ack := submit("one", 200)
	again := open("two")
	if submit("two", 200) != ack || first.calls != 1 || again.calls != 0 {
		t.Fatal("takeover executed a confirmed request twice")
	}
	s.lockOutbox(id)
	v := s.writers[id]
	next := v.box
	next.Receipts = append(next.Receipts, make([]deliveryReceipt, 128)...)
	err := s.saveOutbox(id, v, next)
	s.writeMu.Unlock()
	if err != nil || len(v.box.Receipts) != 128 || v.box.Older["legacy-prompt-0123"].MessageID == "" {
		t.Fatal("displaced receipt lost before the retry window ended", err)
	}
	restarted, err := New(nil, s.p.path, recoveryOrigin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	s = restarted
	after := open("three")
	if submit("three", 200) != ack || after.calls != 0 {
		t.Fatal("restart lost the durable receipt")
	}
}

func TestFailedSettingsDoNotReachNextMessage(t *testing.T) {
	for _, missingFile := range []bool{true, false} {
		client := &queuedSettingsWriter{options: []acp.Option{
			{ID: "fast-mode", Current: "off", Choices: []acp.Choice{{Value: "off"}, {Value: "on"}}},
			{ID: "mode", Current: "read-only", Choices: []acp.Choice{{Value: "read-only"}}},
		}}
		m := queuedMessage{ID: "B", Text: "fail", Mode: "queue", Settings: map[string]string{"fast-mode": "on", "mode": "missing"}}
		if missingFile {
			m.Files = []media.FileRef{{Name: "gone.txt", ID: media.ID([]byte("missing"))}}
		}
		c := queuedMessage{ID: "C", Text: "continue", Mode: "queue"}
		v := &writeSession{client: client, until: time.Now().Add(time.Hour),
			box: outbox{path: filepath.Join(t.TempDir(), "queue"), Items: []queuedMessage{m, c}}}
		s := &Server{writers: map[string]*writeSession{"chat": v}, media: media.Store(t.TempDir())}
		s.deliver("chat", v, m)
		if !v.box.Items[0].Failed || client.calls != 0 || v.promptSettings()["fast-mode"] != "off" ||
			(missingFile && len(client.changes) != 0) || (!missingFile && len(client.changes) != 2) {
			t.Fatal("attachment check or rollback failed", client.changes)
		}
		s.lockOutbox("chat")
		code, _ := s.updateOutbox("chat", v, m.ID, "remove")
		s.writeMu.Unlock()
		s.deliver("chat", v, c)
		if code != 200 || client.calls != 1 || len(v.box.Items) != 0 || v.promptSettings()["fast-mode"] != "off" {
			t.Fatal("successor inherited failed settings")
		}
	}
}
