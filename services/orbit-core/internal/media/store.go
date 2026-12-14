// Package media stores chat images in session-scoped directories.
package media

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

const MaxBytes = 8 << 20

type Block struct {
	Type string `json:"type"`
	Name string `json:"name,omitempty"`
	Text string `json:"text,omitempty"`
	MIME string `json:"mimeType,omitempty"`
	Data string `json:"data,omitempty"`
	URI  string `json:"uri,omitempty"`
}
type Store string

func (s Store) dir(session string) string {
	return filepath.Join(string(s), fmt.Sprintf("%x", sha256.Sum256([]byte(session))))
}
func AtomicWrite(path string, data []byte) error {
	return atomicWrite(path, func(f *os.File) error {
		_, err := f.Write(data)
		return err
	})
}

func atomicWrite(path string, write func(*os.File) error) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".orbit-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = write(f)
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}
func Decode(b Block) ([]byte, error) {
	if len(b.Data) > base64.StdEncoding.EncodedLen(MaxBytes) {
		return nil, errors.New("图片超过 8 MB")
	}
	data, err := base64.StdEncoding.DecodeString(b.Data)
	if err != nil {
		return nil, errors.New("图片编码无效")
	}
	if err = Validate(data, b.MIME); err != nil {
		return nil, err
	}
	return data, nil
}

func Validate(data []byte, mime string) error {
	if len(data) > MaxBytes {
		return errors.New("图片超过 8 MB")
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || mime != "image/"+format || cfg.Width <= 0 || cfg.Height <= 0 || int64(cfg.Width)*int64(cfg.Height) > 40000000 {
		return errors.New("请选择有效的 JPEG、PNG 或 GIF 图片（最多 4000 万像素）")
	}
	return nil
}

func ID(data []byte) string { return fmt.Sprintf("%x", sha256.Sum256(data)) }

func (s Store) Save(session string, b Block) (string, error) {
	data, err := Decode(b)
	if err != nil {
		return "", err
	}
	id := ID(data)
	return id, s.put(session, id, data)
}

// Put records bytes already checked by Decode, at their content hash.
func (s Store) Put(session string, data []byte) error { return s.put(session, ID(data), data) }
func (s Store) put(session, id string, data []byte) error {
	path := filepath.Join(s.dir(session), id)
	_, err := os.Stat(path)
	if os.IsNotExist(err) {
		return AtomicWrite(path, data)
	}
	return err
}

func (s Store) Read(session, id string) ([]byte, error) {
	if len(id) != 64 {
		return nil, os.ErrNotExist
	}
	if _, err := hex.DecodeString(id); err != nil {
		return nil, os.ErrNotExist
	}
	return os.ReadFile(filepath.Join(s.dir(session), id))
}

// Generated reads only regular images inside the active session's generated
// output directory (Codex generated_images or Antigravity brain). Other local
// links stay on the computer.
func (s Store) Generated(session, path string) (string, error) {
	if strings.HasPrefix(strings.ToLower(path), "file:") {
		u, err := url.Parse(path)
		if err != nil || (u.Host != "" && !strings.EqualFold(u.Host, "localhost")) || u.User != nil || u.RawQuery != "" || u.Fragment != "" || u.Opaque != "" || strings.HasPrefix(u.Path, "//") {
			return "", os.ErrNotExist
		}
		path = filepath.FromSlash(u.Path)
		if runtime.GOOS == "windows" && len(u.Path) >= 4 && u.Path[0] == '/' && u.Path[2] == ':' {
			path = filepath.FromSlash(u.Path[1:])
		}
	}
	if session == "" || session == "." || filepath.Base(session) != session || !filepath.IsLocal(session) || !filepath.IsAbs(path) {
		return "", os.ErrNotExist
	}
	path = filepath.Clean(path)
	var (
		data []byte
		err  error
	)
	if native, ok := strings.CutPrefix(session, "agy-"); ok {
		data, err = readAntigravityGenerated(native, path)
	} else {
		data, err = readCodexGenerated(session, path)
	}
	if err != nil {
		return "", err
	}
	if err := Validate(data, http.DetectContentType(data)); err != nil {
		return "", err
	}
	id := ID(data)
	return id, s.put(session, id, data)
}

func readCodexGenerated(session, path string) ([]byte, error) {
	home := os.Getenv("CODEX_HOME")
	if home == "" {
		dir, err := os.UserHomeDir()
		if err != nil {
			return nil, err
		}
		home = filepath.Join(dir, ".codex")
	}
	parent := filepath.Join(home, "generated_images")
	dir := filepath.Join(parent, session)
	if filepath.Dir(path) != dir {
		return nil, os.ErrNotExist
	}
	for _, folder := range []string{parent, dir} {
		info, err := os.Lstat(folder)
		if err != nil || !info.IsDir() {
			return nil, os.ErrNotExist
		}
	}
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > MaxBytes {
		return nil, os.ErrNotExist
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) {
		return nil, os.ErrNotExist
	}
	data, err := io.ReadAll(io.LimitReader(f, MaxBytes+1))
	if err != nil || len(data) > MaxBytes {
		return nil, os.ErrInvalid
	}
	return data, nil
}

func readAntigravityGenerated(conversation, path string) ([]byte, error) {
	if conversation == "" || conversation == "." || filepath.Base(conversation) != conversation || !filepath.IsLocal(conversation) {
		return nil, os.ErrNotExist
	}
	userHome, err := os.UserHomeDir()
	if err != nil {
		return nil, err
	}
	for _, appDir := range []string{"antigravity-cli", "antigravity"} {
		parent := filepath.Join(userHome, ".gemini", appDir, "brain")
		dir := filepath.Join(parent, conversation)
		rel, err := filepath.Rel(dir, path)
		if err != nil || rel == "." || !filepath.IsLocal(rel) || strings.Contains(rel, ":") {
			continue
		}
		for _, folder := range []string{parent, dir} {
			info, err := os.Lstat(folder)
			if err != nil || !info.IsDir() {
				return nil, os.ErrNotExist
			}
		}
		root, err := os.OpenRoot(dir)
		if err != nil {
			return nil, os.ErrNotExist
		}
		defer root.Close()
		info, err := root.Lstat(rel)
		if err != nil || !info.Mode().IsRegular() || info.Size() > MaxBytes {
			return nil, os.ErrNotExist
		}
		f, err := root.Open(rel)
		if err != nil {
			return nil, os.ErrNotExist
		}
		defer f.Close()
		opened, err := f.Stat()
		if err != nil || !os.SameFile(info, opened) {
			return nil, os.ErrNotExist
		}
		data, err := io.ReadAll(io.LimitReader(f, MaxBytes+1))
		if err != nil || len(data) > MaxBytes {
			return nil, os.ErrInvalid
		}
		return data, nil
	}
	return nil, os.ErrNotExist
}
