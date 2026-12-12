package core

import (
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const maxHTMLBytes = 8 << 20

var errPreviewTooLarge = errors.New("preview file too large")

func (s *Server) htmlPreview(w http.ResponseWriter, r *http.Request) {
	var request struct{ Path string }
	if !readBody(w, r, &request, 32<<10) {
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
	defer cancel()
	catalog, err := s.archive.Catalog(ctx)
	if err != nil {
		problem(w, 503, "读取项目目录失败，请重试")
		return
	}
	for _, project := range catalog.Projects {
		if project.ID != r.PathValue("id") {
			continue
		}
		data, err := readProjectHTML(project.Path, request.Path)
		switch {
		case errors.Is(err, errPreviewTooLarge):
			problem(w, 413, "HTML 文件超过 8 MiB")
		case err != nil:
			problem(w, 404, "找不到当前项目中的 HTML 文件")
		default:
			// Only the isolated app preview should interpret these bytes as HTML.
			w.Header().Set("Content-Type", "application/octet-stream")
			w.Header().Set("Content-Disposition", "attachment")
			w.Write(data)
		}
		return
	}
	problem(w, 404, "找不到当前项目")
}

func readProjectHTML(directory, name string) ([]byte, error) {
	ext := strings.ToLower(filepath.Ext(name))
	if ext != ".html" && ext != ".htm" {
		return nil, os.ErrNotExist
	}
	return readProjectFile(directory, name, maxHTMLBytes)
}

func readProjectFile(directory, name string, limit int64) ([]byte, error) {
	if !filepath.IsAbs(directory) {
		return nil, os.ErrNotExist
	}
	if filepath.IsAbs(name) {
		var err error
		name, err = filepath.Rel(directory, name)
		if err != nil {
			return nil, os.ErrNotExist
		}
	}
	if !filepath.IsLocal(name) || strings.Contains(name, ":") {
		return nil, os.ErrNotExist
	}
	root, err := os.OpenRoot(directory)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	// Root confines intermediate links and platform-specific path resolution.
	// Reject a final symlink so a renamed link cannot expose an unrelated file.
	info, err := root.Lstat(name)
	if err != nil || !info.Mode().IsRegular() {
		return nil, os.ErrNotExist
	}
	file, err := root.Open(name)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	opened, err := file.Stat()
	if err != nil || !os.SameFile(info, opened) {
		return nil, os.ErrNotExist
	}
	if opened.Size() > limit {
		return nil, errPreviewTooLarge
	}
	data, err := io.ReadAll(io.LimitReader(file, limit+1))
	if int64(len(data)) > limit {
		return nil, errPreviewTooLarge
	}
	return data, err
}
