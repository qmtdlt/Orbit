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

	userHome := t.TempDir()
	t.Setenv("HOME", userHome)
	t.Setenv("USERPROFILE", userHome)
	agyPath := filepath.Join(userHome, ".gemini", "antigravity-cli", "brain", "conv-1", "mockup.png")
	if err := AtomicWrite(agyPath, raw.Bytes()); err != nil {
		t.Fatal(err)
	}
	if ref, err := s.Generated("agy-conv-1", agyPath); err != nil || ref != id {
		t.Fatal("antigravity generated image not recovered", err)
	}
	agyNested := filepath.Join(userHome, ".gemini", "antigravity", "brain", "conv-1", "scratch", "nested.png")
	if err := AtomicWrite(agyNested, raw.Bytes()); err != nil {
		t.Fatal(err)
	}
	if ref, err := s.Generated("agy-conv-1", agyNested); err != nil || ref != id {
		t.Fatal("antigravity nested image not recovered", err)
	}
	if _, err := s.Generated("agy-other", agyPath); err == nil {
		t.Fatal("read another antigravity session's file")
	}
	if _, err := s.Generated("conv-1", agyPath); err == nil {
		t.Fatal("read antigravity file from non-antigravity session")
	}
	agyLink := filepath.Join(filepath.Dir(agyPath), "alias.png")
	if os.Symlink(agyPath, agyLink) == nil {
		if _, err := s.Generated("agy-conv-1", agyLink); err == nil {
			t.Fatal("followed antigravity image symlink")
		}
	}
}

func TestTaskFilesAreVerifiedAndIsolated(t *testing.T) {
	s := Store(t.TempDir())
	original := []byte("original")
	ref := FileRef{Name: "example.txt", ID: ID(original)}
	if err := s.PutFile("chat", ref, original); err != nil {
		t.Fatal(err)
	}
	first, err := s.FileBlock("chat", ref, "first")
	if err != nil {
		t.Fatal(err)
	}
	second, err := s.FileBlock("chat", ref, "second")
	if err != nil || second.URI == first.URI {
		t.Fatal("tasks share an editable file", err)
	}
	if retry, err := s.FileBlock("chat", ref, "first"); err != nil || retry.URI != first.URI {
		t.Fatal("retry changed the input URI", err)
	}
	mention := "[@example.txt](" + first.URI + ")"
	if name, ok := s.MentionedFile("chat", mention); !ok || name != ref.Name {
		t.Fatal("lost the original attachment name")
	}
	if _, ok := s.MentionedFile("other", mention); ok {
		t.Fatal("cross-session mention")
	}
	cache, err := s.filePath("chat", ref)
	if err != nil {
		t.Fatal(err)
	}
	if err := AtomicWrite(cache, []byte("modified")); err != nil {
		t.Fatal(err)
	}
	if _, err := s.FileBlock("chat", ref, "third"); err == nil {
		t.Fatal("sent a modified attachment")
	}
	if err := s.PutFile("chat", ref, []byte("modified")); err == nil {
		t.Fatal("accepted an incorrect upload digest")
	}
	if err := s.PutFile("chat", ref, original); err != nil {
		t.Fatal(err)
	}
	if data, err := s.ReadFile("chat", ref); err != nil || !bytes.Equal(data, original) {
		t.Fatal("upload did not repair cache", err)
	}
}
