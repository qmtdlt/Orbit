package core

import (
	"context"
	"errors"
	"net/http"
	"path/filepath"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

// Resolve Markdown references against the session's generated output or its project.
func (s *Server) replyImage(w http.ResponseWriter, r *http.Request) {
	var request struct{ Path string }
	if !readBody(w, r, &request, 32<<10) {
		return
	}
	switch strings.ToLower(filepath.Ext(request.Path)) {
	case ".png", ".jpg", ".jpeg", ".gif":
	default:
		problem(w, 404, "找不到回复中的图片")
		return
	}
	sid := r.PathValue("sid")
	ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
	defer cancel()
	cat, err := s.archive.Catalog(ctx)
	if err != nil {
		problem(w, 503, "读取会话目录失败，请重试")
		return
	}
	session, found := cat.Sessions[sid]
	if !found {
		for _, fresh := range s.includeNewRows(nil, "", cat) {
			if fresh.ID == sid {
				session = fresh
				break
			}
		}
	}
	if session.ID == "" {
		problem(w, 404, "找不到该会话")
		return
	}
	if ref, err := s.media.Generated(sid, request.Path); err == nil {
		data, err := s.media.Read(sid, ref)
		if err != nil {
			problem(w, 500, "无法读取图片")
			return
		}
		w.Header().Set("Content-Type", http.DetectContentType(data))
		w.Write(data)
		return
	}
	for _, project := range cat.Projects {
		if project.ID != session.Project {
			continue
		}
		data, err := readProjectFile(project.Path, request.Path, media.MaxBytes)
		if errors.Is(err, errPreviewTooLarge) {
			problem(w, 413, "图片超过 8 MiB")
			return
		}
		if err != nil {
			break
		}
		mime := http.DetectContentType(data)
		if err := media.Validate(data, mime); err != nil {
			problem(w, 422, "图片格式无效")
			return
		}
		w.Header().Set("Content-Type", mime)
		w.Write(data)
		return
	}
	problem(w, 404, "找不到回复中的图片")
}
