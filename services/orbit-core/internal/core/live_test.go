package core

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

type previewWriter struct {
	stubWriter
	read       chan struct{}
	once       sync.Once
	configured string
	stopped    uint64
}

func (v *previewWriter) Snapshot() (acp.Live, <-chan struct{}) {
	v.once.Do(func() { close(v.read) })
	speed := "off"
	if v.configured == "fast-mode=on" {
		speed = "on"
	}
	return acp.Live{Epoch: 2, Version: 7, ID: "a", Text: "你好",
		ActivityVersion: 3, Activity: []acp.Activity{{ID: "read", Status: "completed"}},
		ThoughtVersion: 4, Thought: "正在分析代码",
		PlanVersion: 5, Plan: []acp.PlanStep{{Content: "检查路由", Status: "in_progress"}},
		Options: []acp.Option{{ID: "fast-mode", Current: speed, Choices: []acp.Choice{{Value: "on"}, {Value: "off"}}}}}, nil
}
func (v *previewWriter) Configure(id, value string) error {
	v.configured = id + "=" + value
	return nil
}
func (v *previewWriter) CancelTurn(_ context.Context, turn uint64) error {
	v.stopped = turn
	return nil
}

func TestConfigAndLiveLease(t *testing.T) {
	const origin = "https://orbit.example"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	pair := func() (string, string) {
		token, d, ok := s.p.claim(s.p.inviteNew(), "phone")
		if !ok || s.p.decide(d.ID, true) != nil || s.p.allowPrompt(d.ID, true) != nil {
			t.Fatal("pair")
		}
		return token, d.ID
	}
	token, id := pair()
	other, _ := pair()
	device := &previewWriter{read: make(chan struct{})}
	_, cancel := context.WithCancel(context.Background())
	defer cancel()
	session := &writeSession{owner: id, lease: "current", client: device, stop: make(chan struct{}), cancel: cancel}
	s.writers["chat"] = session
	post := func(path, token, payload string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", origin+path, strings.NewReader(payload))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, r)
		return w
	}
	const live = "/v1/sessions/chat/live"
	const cfg = "/v1/sessions/chat/config"
	const stop = "/v1/sessions/chat/stop"
	for _, tc := range []struct {
		path, token, body string
		want              int
	}{
		{live, other, `{"lease":"current"}`, 409},
		{live, token, `{"lease":"expired"}`, 409},
		{stop, other, `{"lease":"current","turn":3}`, 409},
		{stop, token, `{"lease":"expired","turn":3}`, 409},
		{stop, token, `{"lease":"current"}`, 400},
		{stop, token, `{"lease":"current","turn":3}`, 200},
		{cfg, token, `{"lease":"current","configId":"mode","value":"other"}`, 400},
		{cfg, token, `{"lease":"current","configId":"fast-mode","value":"on"}`, 200},
	} {
		if w := post(tc.path, tc.token, tc.body); w.Code != tc.want {
			t.Fatalf("unexpected %s: %d", tc.path, w.Code)
		}
	}
	if device.stopped != 3 {
		t.Fatal("stop did not target the selected turn")
	}
	session.operating, session.delivering = true, "waiting"
	if w := post(stop, token, `{"lease":"current","turn":4}`); w.Code != 200 || device.stopped != 4 ||
		!session.operating || session.stopping || session.delivering != "waiting" {
		t.Fatal("cancel blocked on or released a pending delivery")
	}
	session.operating, session.delivering = false, ""
	if device.configured != "fast-mode=on" {
		t.Fatal("setting not submitted")
	}
	for _, tc := range []struct {
		body    string
		count   int
		thought string
		plan    int
	}{
		{`{"lease":"current"}`, 1, "正在分析代码", 1},
		{`{"lease":"current","activityVersion":2,"thoughtVersion":3,"planVersion":4}`, 1, "正在分析代码", 1},
		{`{"lease":"current","activityVersion":3,"thoughtVersion":4,"planVersion":5}`, 0, "", 0},
	} {
		var result acp.Live
		w := post(live, token, tc.body)
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil || result.ActivityVersion != 3 || len(result.Activity) != tc.count ||
			result.ThoughtVersion != 4 || result.Thought != tc.thought || result.PlanVersion != 5 || len(result.Plan) != tc.plan {
			t.Fatal("incorrect activity/thought/plan snapshot", w.Body.String())
		}
	}
	for _, tc := range []struct {
		body, expected string
		append         bool
	}{
		{`{"lease":"current","epoch":2,"offset":3}`, "好", true},
		{`{"lease":"current","epoch":2,"offset":1}`, "你好", false},
		{`{"lease":"current","epoch":1,"offset":3}`, "你好", false},
	} {
		var result acp.Live
		w := post(live, token, tc.body)
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil || result.Text != tc.expected || result.Append != tc.append {
			t.Fatal("incorrect UTF-8 replay")
		}
	}
	device.read = make(chan struct{})
	device.once = sync.Once{}
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() { done <- post(live, token, `{"lease":"current","after":7}`) }()
	<-device.read
	s.writeMu.Lock()
	if err := s.p.revoke(id); err != nil {
		t.Fatal(err)
	}
	s.dropDeviceWriters(id)
	s.writeMu.Unlock()
	select {
	case w := <-done:
		if w.Code != 401 || strings.Contains(w.Body.String(), "你好") {
			t.Fatal("waiting stream survived revocation")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("waiting reader did not wake on revocation")
	}
}
