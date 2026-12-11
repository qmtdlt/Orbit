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

var errHTMLTooLarge = errors.New("HTML file too large")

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
		case errors.Is(err, errHTMLTooLarge):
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
	ext := strings.ToLower(filepath.Ext(name))
	if !filepath.IsLocal(name) || (ext != ".html" && ext != ".htm") || strings.Contains(name, ":") {
		return nil, os.ErrNotExist
	}
	root, err := os.OpenRoot(directory)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	// Root confines intermediate links and platform-specific path resolution.
	// Reject a final symlink so a renamed link cannot expose a non-HTML file.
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
	if opened.Size() > maxHTMLBytes {
		return nil, errHTMLTooLarge
	}
	data, err := io.ReadAll(io.LimitReader(file, maxHTMLBytes+1))
	if len(data) > maxHTMLBytes {
		return nil, errHTMLTooLarge
	}
	return data, err
}
