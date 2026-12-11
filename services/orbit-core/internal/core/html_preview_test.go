package core

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type previewCatalog struct {
	Archive
	root string
}

func (a previewCatalog) Catalog(context.Context) (*history.Catalog, error) {
	return &history.Catalog{Projects: []history.Project{{ID: "game", Path: a.root}}}, nil
}

func TestProjectHTMLPreview(t *testing.T) {
	root := t.TempDir()
	folder := filepath.Join(root, "games")
	if err := os.Mkdir(folder, 0700); err != nil {
		t.Fatal(err)
	}
	relative := filepath.Join("games", "小 蛇.HTML")
	source := []byte("<canvas></canvas>")
	if err := os.WriteFile(filepath.Join(root, relative), source, 0600); err != nil {
		t.Fatal(err)
	}
	const origin = "https://orbit.test"
	s, err := New(previewCatalog{root: root}, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, device, ok := s.p.claim(s.p.inviteNew(), "reader")
	if !ok || s.p.decide(device.ID, true) != nil {
		t.Fatal("pair")
	}
	handler := s.Public()
	check := func(project, name, credential string, status int) {
		t.Helper()
		payload, _ := json.Marshal(map[string]string{"path": name})
		r := httptest.NewRequest("POST", origin+"/v1/projects/"+project+"/html-preview", bytes.NewReader(payload))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: credential})
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != status {
			t.Fatalf("%q status %d, want %d", name, w.Code, status)
		}
		if status == 200 && (!bytes.Equal(w.Body.Bytes(), source) || w.Header().Get("Content-Type") != "application/octet-stream") {
			t.Fatal("expected inert HTML bytes")
		}
	}
	check("game", relative, "", 401)
	check("game", relative, token, 200)
	check("game", filepath.Join(root, relative), token, 200)
	check("other", relative, token, 404)
	outside := t.TempDir()
	other := filepath.Join(outside, "outside.html")
	if err := os.WriteFile(other, source, 0600); err != nil {
		t.Fatal(err)
	}
	check("game", other, token, 404)
	check("game", "../outside.html", token, 404)
	check("game", "missing.html", token, 404)
	check("game", "secret.txt", token, 404)
	if err := os.Symlink(outside, filepath.Join(root, "linked")); err == nil {
		check("game", "linked/outside.html", token, 404)
	}
	if err := os.Symlink(other, filepath.Join(root, "link.html")); err == nil {
		check("game", "link.html", token, 404)
	}
	if err := os.Truncate(filepath.Join(root, relative), maxHTMLBytes+1); err != nil {
		t.Fatal(err)
	}
	check("game", relative, token, 413)
}
