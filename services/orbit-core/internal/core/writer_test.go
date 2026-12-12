package core

import (
	"bytes"
	"context"
	"encoding/json"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type stubWriter struct {
	busy  atomic.Bool
	done  chan struct{}
	calls int
}

func (w *stubWriter) Busy() bool            { return w.busy.Load() }
func (w *stubWriter) Done() <-chan struct{} { return w.done }
func (w *stubWriter) Close()                { close(w.done) }
func (w *stubWriter) Prompt(text, key string) (string, error) {
	w.calls++
	w.busy.Store(true)
	return "receipt-" + key, nil
}

type timedTurnWriter struct {
	stubWriter
	last        time.Time
	permissions []acp.Permission
}

func (w *timedTurnWriter) LastActivity() time.Time                              { return w.last }
func (w *timedTurnWriter) PendingPermissions() []acp.Permission                 { return w.permissions }
func (w *timedTurnWriter) ClaimPermission(string, string) (func() error, error) { panic("unused") }

func TestDeliveryExpiryExcludesActiveTurnsAndApprovalWait(t *testing.T) {
	now := time.Now()
	v := writeSession{client: &stubWriter{}, delivering: "message", deliverySince: now.Add(-2 * time.Minute)}
	if !v.deliveryExpired(now) {
		t.Fatal("missing prompt acknowledgement did not time out")
	}
	codex := &stubWriter{}
	codex.busy.Store(true)
	v.client = codex
	if v.deliveryExpired(now) {
		t.Fatal("pending steer killed a running turn")
	}
	codex.busy.Store(false)
	if v.deliveryExpired(now.Add(time.Minute)) || !v.deliveryExpired(now.Add(76*time.Second)) {
		t.Fatal("post-turn insertion did not receive its own timeout")
	}
	client := &timedTurnWriter{last: now.Add(-time.Minute)}
	v.client = client
	v.deliverySince = now.Add(-time.Hour)
	if v.deliveryExpired(now) {
		t.Fatal("long turn with recent activity timed out")
	}
	client.last = v.deliverySince
	client.permissions = []acp.Permission{{ID: "wait"}}
	if v.deliveryExpired(now) {
		t.Fatal("pending approval timed out")
	}
	client.permissions = nil
	if v.deliveryExpired(now.Add(time.Minute)) || !v.deliveryExpired(now.Add(16*time.Minute)) {
		t.Fatal("silence window did not restart after approval")
	}
}

type stubArchive struct {
	Archive
	open func(context.Context, string) (history.Writer, error)
}

func (a *stubArchive) OpenWriter(ctx context.Context, id string) (history.Writer, error) {
	return a.open(ctx, id)
}

func TestMobileWriter(t *testing.T) {
	const origin = "https://orbit.example"
	const admin = "127.0.0.1:47822"
	const path = "/v1/sessions/test/"
	archive := &stubArchive{}
	s, err := New(archive, filepath.Join(t.TempDir(), "devices.json"), origin, admin)
	if err != nil {
		t.Fatal(err)
	}
	public, pc := s.Public(), s.Admin()
	post := func(handler http.Handler, base, url, token string, payload any, want int) *httptest.ResponseRecorder {
		t.Helper()
		data, _ := json.Marshal(payload)
		r := httptest.NewRequest("POST", base+url, bytes.NewReader(data))
		r.Header.Set("Origin", base)
		if token != "" {
			r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("%s: got %d; want %d: %s", url, w.Code, want, w.Body.String())
		}
		return w
	}
	pair := func() (string, string) {
		t.Helper()
		token, d, ok := s.p.claim(s.p.inviteNew(), "test")
		if !ok || s.p.decide(d.ID, true) != nil {
			t.Fatal("pairing failed")
		}
		return token, d.ID
	}
	token, id := pair()
	other, otherID := pair()
	grant := func(device string, allow bool) {
		post(pc, "http://"+admin, "/prompt-permission", "", map[string]any{"id": device, "allow": allow}, 200)
	}
	empty := struct{}{}
	post(public, origin, path+"takeover", "", empty, 401)
	post(public, origin, path+"takeover", token, empty, 403)
	grant(id, true)
	grant(otherID, true)
	opening := make(chan struct{})
	archive.open = func(ctx context.Context, _ string) (history.Writer, error) {
		close(opening)
		<-ctx.Done()
		return nil, ctx.Err()
	}
	ctx, cancel := context.WithCancel(context.Background())
	r := httptest.NewRequest("POST", origin+path+"takeover", strings.NewReader("{}")).WithContext(ctx)
	r.Header.Set("Origin", origin)
	r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
	done := make(chan struct{})
	go func() { defer close(done); public.ServeHTTP(httptest.NewRecorder(), r) }()
	<-opening
	cancel()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("abandoned takeover kept opening")
	}
	archive.open = func(context.Context, string) (history.Writer, error) { return nil, acp.ErrActiveWriter }
	conflict := post(public, origin, path+"takeover", token, empty, 409)
	var conflictBody struct{ Code string }
	if json.Unmarshal(conflict.Body.Bytes(), &conflictBody) != nil || conflictBody.Code != "thread_active_writer" {
		t.Fatal("missing retryable writer conflict")
	}
	var current *stubWriter
	archive.open = func(context.Context, string) (history.Writer, error) {
		current = &stubWriter{done: make(chan struct{})}
		return current, nil
	}
	take := func() string {
		w := post(public, origin, path+"takeover", token, empty, 200)
		var status writerStatus
		if json.Unmarshal(w.Body.Bytes(), &status) != nil || status.State != "ready" || status.Lease == "" {
			t.Fatal("missing lease")
		}
		return status.Lease
	}
	lease := take()
	post(public, origin, path+"takeover", other, empty, 409)
	msg := map[string]string{"lease": lease, "text": "hello", "requestId": "dedup-test-123456"}
	post(public, origin, path+"prompts", other, msg, 409)
	ack := post(public, origin, path+"prompts", token, msg, 200)
	repeat := post(public, origin, path+"prompts", token, msg, 200)
	if ack.Body.String() != repeat.Body.String() || current.calls != 1 {
		t.Fatal("repeated send")
	}
	msg["text"] = "different"
	post(public, origin, path+"prompts", token, msg, 409)
	giveBack := map[string]string{"lease": lease}
	post(public, origin, path+"release", token, giveBack, 409)
	current.busy.Store(false)
	post(public, origin, path+"release", token, giveBack, 200)
	<-current.Done()
	if take() == lease {
		t.Fatal("reused released lease")
	}
	post(public, origin, path+"release", token, giveBack, 409)
	grant(id, false)
	<-current.Done()
	post(public, origin, path+"prompts", token, msg, 403)
	post(pc, "http://"+admin, "/revoke", "", map[string]string{"id": id}, 200)
	post(public, origin, path+"prompts", token, msg, 401)
}
