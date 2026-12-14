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

func TestWriterReleaseWaitsForWork(t *testing.T) {
	client := &timedTurnWriter{}
	for _, v := range []writeSession{
		{operating: true}, {stopping: true}, {delivering: "submitted"}, {pendingWrites: 1},
		{box: outbox{Items: []queuedMessage{{ID: "queued"}}}},
	} {
		v.client = client
		if v.canRelease(true) || v.canRelease(false) {
			t.Fatal("released a writer with pending work")
		}
	}
	v := writeSession{client: client}
	client.permissions = []acp.Permission{{ID: "approval"}}
	if v.canRelease(true) || v.canRelease(false) {
		t.Fatal("released before approval")
	}
	client.permissions = nil
	v.box.Items = []queuedMessage{{ID: "retry", Failed: true}}
	if !v.canRelease(true) || v.canRelease(false) {
		t.Fatal("only automatic cleanup may leave the failed queue on disk")
	}
}

type echoWriter struct {
	stubWriter
	since       time.Time
	permissions []acp.Permission
}

func (w *echoWriter) AwaitingStartSince() time.Time                        { return w.since }
func (w *echoWriter) PendingPermissions() []acp.Permission                 { return w.permissions }
func (w *echoWriter) ClaimPermission(string, string) (func() error, error) { panic("unused") }

func TestEchoTimeoutWithAndWithoutReceipt(t *testing.T) {
	now := time.Now()
	c := &echoWriter{since: now}
	c.busy.Store(true)
	for _, delivering := range []string{"unconfirmed", ""} {
		v := writeSession{client: c, delivering: delivering}
		if delivering != "" {
			v.deliverySince = now
		}
		if v.deliveryExpired(now.Add(74*time.Second)) || !v.deliveryExpired(now.Add(75*time.Second)) {
			t.Fatalf("stalled turn had no independent timeout for delivering=%q", delivering)
		}
		c.permissions = []acp.Permission{{ID: "waiting"}}
		if v.deliveryExpired(now.Add(time.Hour)) {
			t.Fatal("stopped before permission was answered")
		}
		c.permissions = nil
	}
}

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
	occupied := post(public, origin, path+"takeover", other, empty, 409)
	if json.Unmarshal(occupied.Body.Bytes(), &conflictBody) != nil || conflictBody.Code != "session_occupied" {
		t.Fatal("other device conflict should be distinct from an external writer")
	}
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
	nextLease := take()
	if nextLease == lease {
		t.Fatal("reused released lease")
	}
	post(public, origin, path+"release", token, giveBack, 409)
	deferClose := map[string]any{"lease": nextLease, "whenIdle": true}
	post(public, origin, path+"release", other, deferClose, 409)
	current.busy.Store(true)
	const queued = "close-while-busy-1"
	post(public, origin, path+"prompts", token, map[string]string{
		"lease": nextLease, "text": "later", "mode": "queue", "requestId": queued,
	}, 202)
	post(public, origin, path+"release", token, deferClose, 200)
	post(public, origin, path+"release", token, deferClose, 200)
	post(public, origin, path+"takeover", other, empty, 409)
	current.busy.Store(false)
	owner, _ := s.p.device(token)
	deadline := time.Now().Add(3 * time.Second)
	for {
		state := s.writerState("test", owner)
		if state.State != "busy" || state.Lease != nextLease {
			t.Fatal("page close interrupted the queue or its final reply")
		}
		if state.Receipts[queued] != "" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("queue did not drain")
		}
		time.Sleep(10 * time.Millisecond)
	}
	current.busy.Store(false)
	select {
	case <-current.Done():
	case <-time.After(3 * time.Second):
		t.Fatal("polling canceled deferred release")
	}
	freshLease := take()
	post(public, origin, path+"release", token, deferClose, 409)
	post(public, origin, path+"release", token, map[string]any{"lease": freshLease, "whenIdle": true}, 200)
	select {
	case <-current.Done():
	default:
		t.Fatal("idle writer was not released immediately")
	}
	take()
	grant(id, false)
	<-current.Done()
	post(public, origin, path+"prompts", token, msg, 403)
	post(pc, "http://"+admin, "/revoke", "", map[string]string{"id": id}, 200)
	post(public, origin, path+"prompts", token, msg, 401)
}
