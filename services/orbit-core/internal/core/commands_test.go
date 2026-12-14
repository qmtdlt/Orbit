package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

type commandWriter struct {
	stubWriter
	plan                   bool
	lastPrompt, controlled string
	sideStarted            chan context.Context
	fail                   bool
}

func (w *commandWriter) Snapshot() (acp.Live, <-chan struct{}) {
	current := w.plan
	return acp.Live{
		PlanMode: &current, Commands: []string{"btw", "goal", "plan", "compact", "status"},
		Goal: &acp.Goal{Objective: "ship", Status: "active"}, GoalActions: []string{"pause"},
	}, nil
}
func (w *commandWriter) Configure(id, value string) error {
	if id != acp.CollaborationMode {
		return errors.New("bad option")
	}
	w.plan = value == "plan"
	return nil
}
func (w *commandWriter) Prompt(text, key string) (string, error) {
	w.calls++
	w.lastPrompt = text
	if w.fail {
		return "", errors.New("delivery failed")
	}
	return "receipt-" + key, nil
}
func (w *commandWriter) ControlGoal(action string) error { w.controlled = action; return nil }
func (w *commandWriter) OpenSide(ctx context.Context) (acp.SideChat, error) {
	w.sideStarted <- ctx
	return waitingSide{ctx}, nil
}

type waitingSide struct{ ctx context.Context }

func (c waitingSide) Ask(_ string, update func(string)) error {
	update("partial")
	<-c.ctx.Done()
	update("late")
	return c.ctx.Err()
}

func TestCommandAdmissionAndPlanDelivery(t *testing.T) {
	w := &commandWriter{}
	v := &writeSession{owner: "phone", client: w, box: outbox{path: filepath.Join(t.TempDir(), "outbox.json")}}
	s := &Server{writers: map[string]*writeSession{"chat": v}}
	for _, text := range []string{"/btw question", " / BTW\tquestion", "/goal", "/goal clear", "/goal RESUME", "/compact next", "/review", "/plan /logout", "/status text", "/goal " + strings.Repeat("🌙", 2001)} {
		if v.validateCommand("chat", text, false) == nil {
			t.Fatalf("should reject %q", text)
		}
	}
	for _, text := range []string{"tell me about /goal", "/plan/path", "/$skill", "/Users/me/code", "/compact", "/goal ship"} {
		if err := v.validateCommand("chat", text, false); err != nil {
			t.Fatalf("%q: %v", text, err)
		}
	}
	if v.validateCommand("agy-chat", "/compact now", false) != nil || v.validateCommand("chat", "/compact", true) == nil {
		t.Fatal("wrong argument or attachment policy")
	}
	deliver := func(request, text, target string) {
		m := queuedMessage{ID: request, Mode: "queue", Text: text, PlanTarget: target}
		v.box.Items = []queuedMessage{m}
		s.deliver("chat", v, m)
		if w.fail {
			return
		}
		if code, _ := v.enqueueResult(request, m.hash()); code != 200 {
			t.Fatal("lost original receipt")
		}
	}
	deliver("switch", "/plan", "")
	if !w.plan || w.calls != 0 || v.box.Receipts[0].MessageID != "orbit-plan-switch" {
		t.Fatal("toggle generated a turn")
	}
	deliver("retry", "/plan", "plan")
	if !w.plan {
		t.Fatal("retry inverted toggle")
	}
	deliver("off", "/plan", "")
	if w.plan {
		t.Fatal("toggle did not return to default")
	}
	w.fail = true
	deliver("failed", "/plan task", "")
	if w.plan || len(v.box.Items) != 1 || !v.box.Items[0].Failed {
		t.Fatal("failed planning request did not restore mode")
	}
	w.fail = false
	deliver("task", " /plan\n review the route ", "")
	if !w.plan || w.lastPrompt != "review the route" {
		t.Fatal("inline prompt not delivered in plan mode")
	}
}

func TestSideIsIndependentOfBusyMainTurn(t *testing.T) {
	const origin = "https://orbit.example"
	s, err := New(nil, filepath.Join(t.TempDir(), "pair.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, d, ok := s.p.claim(s.p.inviteNew(), "phone")
	if !ok || s.p.decide(d.ID, true) != nil || s.p.allowPrompt(d.ID, true) != nil {
		t.Fatal("pair")
	}
	w := &commandWriter{sideStarted: make(chan context.Context, 2)}
	w.busy.Store(true)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	v := &writeSession{owner: d.ID, lease: "lease", client: w, cancel: cancel, until: time.Now().Add(time.Hour)}
	s.writers["main"] = v
	handler := s.Public()
	post := func(path, body string, want int) sideSnapshot {
		t.Helper()
		req := httptest.NewRequest("POST", origin+"/v1/sessions/main/"+path, strings.NewReader(body))
		req.Header.Set("Origin", origin)
		req.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != want {
			t.Fatalf("%s: %d %s", path, rec.Code, rec.Body.String())
		}
		var out sideSnapshot
		if path == "side" && want == 200 && json.Unmarshal(rec.Body.Bytes(), &out) != nil {
			t.Fatal("bad side response")
		}
		return out
	}
	post("goal", `{"lease":"lease","action":"clear"}`, 409)
	post("goal", `{"lease":"lease","action":"pause"}`, 200)
	post("side", `{"lease":"wrong","action":"read"}`, 409)
	const ask = `{"lease":"lease","action":"ask","requestId":"question-0000001","text":"why?"}`
	if !post("side", ask, 200).Running {
		t.Fatal("missing side start")
	}
	var child context.Context
	select {
	case child = <-w.sideStarted:
	case <-time.After(time.Second):
		t.Fatal("no fork")
	}
	post("side", ask, 200)
	post("side", `{"lease":"lease","action":"cancel","requestId":"different"}`, 409)
	post("side", `{"lease":"lease","action":"ask","requestId":"question-0000002","text":"other"}`, 409)
	stopped := post("side", `{"lease":"lease","action":"cancel","requestId":"question-0000001"}`, 200)
	if stopped.Running || child.Err() == nil || ctx.Err() != nil || !w.Busy() || w.controlled != "pause" || w.calls != 0 || len(v.box.Items) != 0 {
		t.Fatal("side task interfered with main")
	}
	empty := post("side", `{"lease":"lease","action":"clear","requestId":"question-0000001"}`, 200)
	if empty.Messages == nil || len(empty.Messages) != 0 {
		t.Fatalf("bad clear: %+v", empty)
	}
	post("side", ask, 409)
}
