package core

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestPairingBoundary(t *testing.T) {
	const origin = "https://orbit.example"
	const local = "127.0.0.1:47822"
	file := filepath.Join(t.TempDir(), "devices.json")
	s, err := New(nil, file, origin, local)
	if err != nil {
		t.Fatal(err)
	}
	call := func(h http.Handler, method, path, origin, cookie string, payload any) *httptest.ResponseRecorder {
		b, _ := json.Marshal(payload)
		req := httptest.NewRequest(method, path, strings.NewReader(string(b)))
		if origin != "" {
			req.Header.Set("Origin", origin)
		}
		if cookie != "" {
			req.AddCookie(&http.Cookie{Name: cookieName, Value: cookie})
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		return w
	}
	for _, p := range []string{"/v1/host", "/v1/conversations", "/v1/projects", "/v1/projects/p/sessions", "/v1/sessions/s/events"} {
		if w := call(s.Public(), "GET", origin+p, "", "", nil); w.Code != 401 {
			t.Fatalf("unpaired %s: %d", p, w.Code)
		}
	}
	updates := func(cookie string) int {
		return call(s.Public(), "POST", origin+"/v1/sessions/s/updates", origin, cookie, map[string]string{"cursor": "previous"}).Code
	}
	if updates("") != 401 {
		t.Fatal("unpaired device could poll for updates")
	}
	if w := call(s.Admin(), "POST", "http://"+local+"/invite", "https://unrelated.example", "", nil); w.Code != 403 {
		t.Fatal("admin accepted cross-origin post")
	}
	if w := call(s.Admin(), "GET", "http://other.example/state", "", "", nil); w.Code != 403 {
		t.Fatal("admin allowed foreign host")
	}
	invite := s.p.inviteNew()
	claim := func() *httptest.ResponseRecorder {
		return call(s.Public(), "POST", origin+"/pair/request", origin, "", map[string]string{"invite": invite, "name": "mobile"})
	}
	w := claim()
	if w.Code != 200 || claim().Code != 403 {
		t.Fatal("single-use invitation failed")
	}
	var r struct{ Ticket, Code string }
	if json.Unmarshal(w.Body.Bytes(), &r) != nil || r.Ticket == "" {
		t.Fatal("no pairing ticket")
	}
	poll := func() *httptest.ResponseRecorder {
		return call(s.Public(), "POST", origin+"/pair/status", origin, "", map[string]string{"ticket": r.Ticket})
	}
	if poll().Code != 202 || s.p.valid(r.Ticket) {
		t.Fatal("access before approval")
	}
	_, pending := s.p.state()
	if pending == nil || pending.Code != r.Code {
		t.Fatal("confirmation mismatch")
	}
	w = call(s.Admin(), "POST", "http://"+local+"/decision", "http://"+local, "", map[string]any{"id": pending.ID, "approve": true})
	if w.Code != 200 {
		t.Fatal("PC approval")
	}
	approved := poll()
	var pairing map[string]string
	if err := json.Unmarshal(approved.Body.Bytes(), &pairing); err != nil || pairing["os"] != runtime.GOOS {
		t.Fatal("approved pairing missing host platform")
	}
	cookies := approved.Result().Cookies()
	if len(cookies) != 1 || !cookies[0].Secure || !cookies[0].HttpOnly || cookies[0].SameSite != http.SameSiteStrictMode {
		t.Fatal("insecure pairing cookie")
	}
	s, err = New(nil, file, origin, local)
	if err != nil {
		t.Fatal(err)
	}
	if w = call(s.Public(), "GET", origin+"/v1/host", "", cookies[0].Value, nil); w.Code != 200 {
		t.Fatal("paired credential did not survive restart")
	}
	var host map[string]string
	if err := json.Unmarshal(w.Body.Bytes(), &host); err != nil || host["os"] != runtime.GOOS || host["conversationIndex"] != "1" || host["releaseWhenIdle"] != "1" {
		t.Fatal("missing paired host capabilities")
	}
	if err = s.p.revoke(pending.ID); err != nil {
		t.Fatal(err)
	}
	if w = call(s.Public(), "GET", origin+"/v1/host", "", cookies[0].Value, nil); w.Code != 401 {
		t.Fatal("revoked device still authorized")
	}
	if updates(cookies[0].Value) != 401 {
		t.Fatal("revoked device could continue polling")
	}
}
