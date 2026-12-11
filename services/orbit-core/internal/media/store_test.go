package media

import (
	"bytes"
	"encoding/base64"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

func TestSessionImages(t *testing.T) {
	s := Store(t.TempDir())
	var raw bytes.Buffer
	if err := png.Encode(&raw, image.NewRGBA(image.Rect(0, 0, 2, 3))); err != nil {
		t.Fatal(err)
	}
	b := Block{Type: "image", MIME: "image/png", Data: base64.StdEncoding.EncodeToString(raw.Bytes())}
	id, err := s.Save("thread", b)
	if err != nil {
		t.Fatal(err)
	}
	data, err := s.Read("thread", id)
	if err != nil || !bytes.Equal(data, raw.Bytes()) {
		t.Fatal("image not restored", err)
	}
	if _, err := s.Read("different", id); err == nil {
		t.Fatal("cross-session image")
	}
	b.MIME = "image/jpeg"
	if _, err := s.Save("thread", b); err == nil {
		t.Fatal("accepted wrong type")
	}
	home := t.TempDir()
	t.Setenv("CODEX_HOME", home)
	path := filepath.Join(home, "generated_images", "thread", "one.png")
	if err := AtomicWrite(path, raw.Bytes()); err != nil {
		t.Fatal(err)
	}
	if ref, err := s.Generated("thread", path); err != nil || ref != id {
		t.Fatal("generated image not recovered", err)
	}
	if _, err := s.Generated("other", path); err == nil {
		t.Fatal("read another session's file")
	}
	link := filepath.Join(filepath.Dir(path), "alias.png")
	if os.Symlink(path, link) == nil {
		if _, err := s.Generated("thread", link); err == nil {
			t.Fatal("followed generated image symlink")
		}
	}
}
