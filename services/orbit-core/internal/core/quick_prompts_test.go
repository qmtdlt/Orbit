package core

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestQuickPromptCopyIsTargetedAndTemporary(t *testing.T) {
	const origin = "https://orbit.example"
	const path = "/v1/workspace/quick-prompts"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	p := s.p
	const root, member, other = "phone-key", "android-key", "desktop-key"
	roster := workspaceRoster{Root: root, Clients: []workspaceMember{{Key: member}, {Key: other}}}
	if err := json.Unmarshal([]byte(`[{"id":"host"}]`), &roster.Hosts); err != nil {
		t.Fatal(err)
	}
	p.space.hostID = "host"
	p.space.trust = workspaceTrust{Owner: "phone", roster: roster}
	for token, key := range map[string]string{"phone": "", "android": member, "desktop": other, "unbound": ""} {
		p.devices[digest(token)] = Device{ID: token, WorkspaceKey: key, WorkspaceRoot: root, Until: time.Now().Add(time.Hour)}
	}
	h := s.Public()
	call := func(token string, payload map[string]any, want int) map[string]any {
		t.Helper()
		method, url := http.MethodPost, origin+path
		if payload == nil {
			method, url = http.MethodGet, origin+"/v1/workspace"
		}
		data, _ := json.Marshal(payload)
		req := httptest.NewRequest(method, url, bytes.NewReader(data))
		req.Header.Set("Origin", origin)
		req.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		var result map[string]any
		if w.Code != want || json.Unmarshal(w.Body.Bytes(), &result) != nil {
			t.Fatalf("%s: got %d, want %d: %s", token, w.Code, want, w.Body.String())
		}
		return result
	}
	const id = "request-one-123456"
	request := map[string]any{"action": "request", "id": id, "root": root, "peer": root}
	poll := map[string]any{"action": "poll", "id": id, "root": root}
	cancel := map[string]any{"action": "cancel", "id": id, "root": root}
	reject := map[string]any{"action": "reject", "id": id, "root": root, "peer": member}
	reply := map[string]any{"action": "reply", "id": id, "root": root, "peer": member,
		"items": []quickPrompt{{"标题", "第一行\n第二行"}, {"标题", "保留同名与顺序"}}}
	call("unbound", request, 403)
	call("phone", request, 400)
	call("android", request, 200)
	if call("android", poll, 200)["state"] != "pending" || call("desktop", nil, 200)["quickPromptRequest"] != nil {
		t.Fatal("request not scoped to the source")
	}
	if pending := call("phone", nil, 200)["quickPromptRequest"].(map[string]any); pending["peer"] != member || pending["id"] != id {
		t.Fatal("wrong peer or request")
	}
	call("desktop", reply, 403)
	call("phone", reply, 200)
	call("phone", reply, 200)
	call("phone", reject, 409)
	call("desktop", poll, 410)
	if call("phone", nil, 200)["quickPromptRequest"] != nil {
		t.Fatal("answered pull prompted again")
	}
	res := call("android", poll, 200)
	got, _ := json.Marshal(res["items"])
	want, _ := json.Marshal(reply["items"])
	if res["state"] != "ready" || !bytes.Equal(got, want) {
		t.Fatalf("wrong copy: %s", got)
	}
	call("android", cancel, 200)
	call("android", poll, 410)
	call("phone", reply, 410)

	call("android", request, 200)
	call("phone", reject, 200)
	if call("android", poll, 200)["state"] != "rejected" {
		t.Fatal("lost rejection")
	}
	call("android", cancel, 200)
	call("android", request, 200)
	reply["items"] = []quickPrompt{{"标题", strings.Repeat("x", 512<<10)}}
	call("phone", reply, 413)
	p.mu.Lock()
	p.space.pulls[member].until = time.Now().Add(-time.Second)
	p.mu.Unlock()
	call("android", poll, 410)

	call("android", request, 200)
	reply["items"] = []quickPrompt{{"标题", "正文"}}
	call("phone", reply, 200)
	p.mu.Lock()
	p.space.trust.Blocked = map[string]bool{member: true}
	p.pruneQuickPromptPulls()
	p.space.trust.Blocked = nil
	p.mu.Unlock()
	call("android", poll, 410)
}
