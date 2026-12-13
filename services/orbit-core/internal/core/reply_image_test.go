package core

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type galleryCatalog struct {
	Archive
	root string
}

func (a galleryCatalog) Catalog(context.Context) (*history.Catalog, error) {
	return &history.Catalog{
		Projects: []history.Project{
			{ID: "project", Path: a.root},
			{ID: "agy-project", Path: a.root},
		},
		Sessions: map[string]history.Session{
			"thread":   {ID: "thread", Project: "project"},
			"agy-conv": {ID: "agy-conv", Project: "agy-project"},
		},
	}, nil
}

func TestReplyImage(t *testing.T) {
	const origin = "https://orbit.test"
	root := t.TempDir()
	s, err := New(galleryCatalog{root: root}, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, device, ok := s.p.claim(s.p.inviteNew(), "reader")
	if !ok || s.p.decide(device.ID, true) != nil {
		t.Fatal("pair")
	}
	var pngBytes bytes.Buffer
	if err := png.Encode(&pngBytes, image.NewRGBA(image.Rect(0, 0, 2, 4))); err != nil {
		t.Fatal(err)
	}
	write := func(path string, data []byte) {
		t.Helper()
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(root, "preview.png"), pngBytes.Bytes())
	write(filepath.Join(root, "broken.jpg"), []byte("not an image"))
	other := filepath.Join(t.TempDir(), "private.png")
	write(other, pngBytes.Bytes())
	handler := s.Public()
	check := func(sid, name, credential string, status int) {
		t.Helper()
		body, _ := json.Marshal(map[string]string{"path": name})
		r := httptest.NewRequest("POST", origin+"/v1/sessions/"+sid+"/reply-image", bytes.NewReader(body))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: credential})
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != status {
			t.Fatalf("%q got %d, want %d", name, w.Code, status)
		}
		if status == 200 && (w.Header().Get("Content-Type") != "image/png" || !bytes.Equal(w.Body.Bytes(), pngBytes.Bytes())) {
			t.Fatal("image mismatch")
		}
	}
	check("thread", "preview.png", "", 401)
	check("thread", "preview.png", token, 200)
	check("missing", "preview.png", token, 404)
	check("thread", "broken.jpg", token, 422)
	check("thread", other, token, 404)
	if os.Symlink(other, filepath.Join(root, "alias.png")) == nil {
		check("thread", "alias.png", token, 404)
	}

	userHome := t.TempDir()
	t.Setenv("HOME", userHome)
	t.Setenv("USERPROFILE", userHome)
	agyDir := filepath.Join(userHome, ".gemini", "antigravity-cli", "brain", "conv")
	if err := os.MkdirAll(agyDir, 0700); err != nil {
		t.Fatal(err)
	}
	agyImage := filepath.Join(agyDir, "render.png")
	write(agyImage, pngBytes.Bytes())
	otherAgyDir := filepath.Join(userHome, ".gemini", "antigravity-cli", "brain", "other")
	if err := os.MkdirAll(otherAgyDir, 0700); err != nil {
		t.Fatal(err)
	}
	otherAgyImage := filepath.Join(otherAgyDir, "secret.png")
	write(otherAgyImage, pngBytes.Bytes())
	check("agy-conv", agyImage, token, 200)
	check("agy-conv", otherAgyImage, token, 404)
	check("thread", agyImage, token, 404)
}
