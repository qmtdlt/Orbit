package media

import (
	"encoding/hex"
	"errors"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"
)

const MaxAttachmentBytes = 20 << 20

type FileUpload struct {
	Name string `json:"name"`
	Data []byte `json:"data"`
}

type FileRef struct {
	Name string `json:"name"`
	ID   string `json:"id"`
}

func (f FileUpload) Reference() (FileRef, error) {
	if f.Data == nil || len(f.Data) > MaxAttachmentBytes || strings.TrimSpace(f.Name) == "" ||
		utf8.RuneCountInString(f.Name) > 255 || strings.ContainsAny(f.Name, `/\`) || strings.IndexFunc(f.Name, unicode.IsControl) >= 0 {
		return FileRef{}, errors.New("文件名无效或文件超过 20 MiB")
	}
	return FileRef{Name: f.Name, ID: ID(f.Data)}, nil
}

// Only a content hash and a simple extension enter the host path. The original
// display name may contain characters reserved by a different operating system.
func (s Store) filePath(session string, ref FileRef) (string, error) {
	if len(ref.ID) != 64 {
		return "", os.ErrInvalid
	}
	if _, err := hex.DecodeString(ref.ID); err != nil {
		return "", os.ErrInvalid
	}
	ext := filepath.Ext(ref.Name)
	if len(ext) > 20 || strings.IndexFunc(strings.TrimPrefix(ext, "."), func(r rune) bool {
		return !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9')
	}) >= 0 || ext == "." {
		ext = ""
	}
	return filepath.Abs(filepath.Join(s.dir(session), "files", ref.ID, "attachment"+ext))
}

func (s Store) PutFile(session string, ref FileRef, data []byte) error {
	path, err := s.filePath(session, ref)
	if err != nil {
		return err
	}
	if _, err = os.Stat(path); os.IsNotExist(err) {
		return AtomicWrite(path, data)
	}
	return err
}

func (s Store) FileBlock(session string, ref FileRef) (Block, error) {
	path, err := s.filePath(session, ref)
	if err != nil {
		return Block{}, err
	}
	if _, err = os.Stat(path); err != nil {
		return Block{}, err
	}
	return Block{Type: "resource_link", Name: ref.Name, URI: fileURI(path)}, nil
}

func fileURI(local string) string {
	local = filepath.ToSlash(local)
	uri := url.URL{Scheme: "file", Path: local}
	if rest, unc := strings.CutPrefix(local, "//"); unc {
		host, share, _ := strings.Cut(rest, "/")
		uri.Host, uri.Path = host, "/"+share
	} else if !strings.HasPrefix(local, "/") { // Windows drive letter
		uri.Path = "/" + local
	}
	return uri.String()
}

// Codex replays a resource_link as a text mention. Preserve ordinary Markdown
// in the user's prompt and recognize only Orbit's file links for this session.
func (s Store) MentionedFile(session, text string) (string, bool) {
	if s == "" || !strings.HasPrefix(text, "[@") || !strings.HasSuffix(text, ")") {
		return "", false
	}
	end := strings.LastIndex(text, "](file://")
	if end <= 2 {
		return "", false
	}
	name, link := text[2:end], text[end+2:len(text)-1]
	uri, err := url.Parse(link)
	if err != nil {
		return "", false
	}
	local, err := s.filePath(session, FileRef{Name: name, ID: path.Base(path.Dir(uri.Path))})
	return name, err == nil && fileURI(local) == link
}
