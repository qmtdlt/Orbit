package media

import (
	"encoding/hex"
	"errors"
	"io"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"
)

const MaxAttachmentBytes = 20 << 20

type FileUpload struct {
	Name  string `json:"name"`
	Data  []byte `json:"data"`
	Video *Video `json:"video,omitempty"`
}

type FileRef struct {
	Name      string `json:"name"`
	ID        string `json:"id"`
	VideoSize int64  `json:"videoSize,omitempty"`
}

func (f FileUpload) Reference() (FileRef, error) {
	if (f.Data == nil && f.Video == nil) || len(f.Data) > MaxAttachmentBytes || strings.TrimSpace(f.Name) == "" ||
		utf8.RuneCountInString(f.Name) > 255 || strings.ContainsAny(f.Name, `/\`) || strings.IndexFunc(f.Name, unicode.IsControl) >= 0 {
		return FileRef{}, errors.New("文件名无效或文件超过 20 MiB")
	}
	if f.Video != nil {
		if f.Data != nil || !f.Video.Valid() || !videoExtension(f.Name) {
			return FileRef{}, errors.New("视频附件格式或大小无效")
		}
		return FileRef{Name: f.Name, ID: f.Video.ID, VideoSize: f.Video.Size}, nil
	}
	return FileRef{Name: f.Name, ID: ID(f.Data)}, nil
}

// Only a content hash and a simple extension enter the host path. The original
// display name may contain characters reserved by a different operating system.
func relativeFilePath(ref FileRef) (string, error) {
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
	return filepath.Join("files", ref.ID, "attachment"+ext), nil
}

func (s Store) filePath(session string, ref FileRef) (string, error) {
	name, err := relativeFilePath(ref)
	if err != nil {
		return "", err
	}
	return filepath.Abs(filepath.Join(s.dir(session), name))
}

func (s Store) PutFile(session string, ref FileRef, data []byte) error {
	if len(data) > MaxAttachmentBytes || ID(data) != ref.ID {
		return os.ErrInvalid
	}
	path, err := s.filePath(session, ref)
	if err != nil {
		return err
	}
	if _, err = s.ReadFile(session, ref); err == nil {
		return nil
	}
	// A fresh upload can repair a damaged cache. Do not follow an
	// unexpected non-regular entry or overwrite it as part of a retry.
	if info, statErr := os.Lstat(path); statErr == nil && !info.Mode().IsRegular() {
		return os.ErrInvalid
	} else if statErr != nil && !os.IsNotExist(statErr) {
		return statErr
	}
	return AtomicWrite(path, data)
}

// ReadFile rejects local attachments that have changed since they were queued.
func (s Store) ReadFile(session string, ref FileRef) ([]byte, error) {
	file, err := s.openFile(session, ref, MaxAttachmentBytes)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, MaxAttachmentBytes+1))
	if err != nil || len(data) > MaxAttachmentBytes || ID(data) != ref.ID {
		return nil, os.ErrInvalid
	}
	return data, nil
}

func (s Store) openFile(session string, ref FileRef, limit int64) (*os.File, error) {
	name, err := relativeFilePath(ref)
	if err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(s.dir(session))
	if err != nil {
		return nil, err
	}
	defer root.Close()
	info, err := root.Lstat(name)
	if err != nil || !info.Mode().IsRegular() || info.Size() > limit || (ref.VideoSize > 0 && info.Size() != ref.VideoSize) {
		return nil, os.ErrInvalid
	}
	file, err := root.Open(name)
	if err != nil {
		return nil, err
	}
	opened, err := file.Stat()
	if err != nil || !os.SameFile(info, opened) {
		file.Close()
		return nil, os.ErrInvalid
	}
	return file, nil
}

func (s Store) FileBlock(session string, ref FileRef, requestKey string) (Block, error) {
	path, err := s.filePath(session, ref)
	if err != nil {
		return Block{}, err
	}
	// A tool can edit its input long after the prompt is acknowledged.
	// Never expose the shared content-addressed file to a running task.
	// Repeating the same request must also reproduce the same file URI.
	path = filepath.Join(filepath.Dir(path), "turn-"+ID([]byte(requestKey)), filepath.Base(path))
	if ref.VideoSize > 0 {
		err = s.copyVideo(session, ref, path)
	} else {
		var data []byte
		if data, err = s.ReadFile(session, ref); err == nil {
			err = AtomicWrite(path, data)
		}
	}
	if err != nil {
		return Block{}, err
	}
	return Block{Type: "resource_link", Name: ref.Name, URI: fileURI(path)}, nil
}

var turnDirectory = regexp.MustCompile(`^turn-[a-f0-9]{64}$`)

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
	dir := path.Dir(uri.Path)
	turn := ""
	if candidate := path.Base(dir); turnDirectory.MatchString(candidate) {
		turn = candidate
		dir = path.Dir(dir)
	}
	local, err := s.filePath(session, FileRef{Name: name, ID: path.Base(dir)})
	if err == nil && turn != "" {
		local = filepath.Join(filepath.Dir(local), turn, filepath.Base(local))
	}
	return name, err == nil && fileURI(local) == link
}
