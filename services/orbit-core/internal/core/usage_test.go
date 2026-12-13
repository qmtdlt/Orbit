package core

import (
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
)

func TestOrganizationUsagePermissions(t *testing.T) {
	const origin = "https://orbit.test"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	handler := s.Public()
	check := func(token string, want int) {
		t.Helper()
		req := httptest.NewRequest("GET", origin+"/v1/usage/openai", nil)
		req.Header.Set("Origin", origin)
		req.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != want {
			t.Fatalf("got %d, want %d", w.Code, want)
		}
	}
	check("", 401)
	for _, tc := range []struct {
		prompt, manage bool
		want           int
	}{
		{false, true, 403},
		{true, false, 403},
		{true, true, 503}, // authorized, but no reporting credential
	} {
		token, d, ok := s.p.claim(s.p.inviteNew(), "phone")
		if !ok || s.p.decideWithPermissions(d.ID, true, tc.prompt, tc.manage) != nil {
			t.Fatal("pair")
		}
		check(token, tc.want)
	}
}
