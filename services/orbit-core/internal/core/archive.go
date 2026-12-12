package core

import (
	"context"
	"net/http"
	"strings"
	"time"
)

func (s *Server) archiveSession(w http.ResponseWriter, r *http.Request) {
	if !body(w, r, &struct{}{}) {
		return
	}
	d, ok := s.authorized(w, r)
	if !ok {
		return
	}
	id := r.PathValue("sid")
	if strings.HasPrefix(id, "agy-") {
		problem(w, 400, "仅支持归档 Codex 对话")
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 45*time.Second)
	defer cancel()
	if !waitForSlot(ctx, s.catalogSlots, w) {
		return
	}
	defer func() { <-s.catalogSlots }()

	// Serialize with takeover for this session only. Other writers can keep
	// running while we wait for ACP to release its lock and Codex to respond.
	s.writeMu.Lock()
	if s.archiving[id] {
		s.writeMu.Unlock()
		problem(w, 409, "这个对话正在归档")
		return
	}
	if s.archiving == nil {
		s.archiving = make(map[string]bool)
	}
	s.archiving[id] = true
	s.writeMu.Unlock()
	defer func() {
		s.writeMu.Lock()
		delete(s.archiving, id)
		s.writeMu.Unlock()
	}()

	known, err := s.archive.HasSession(ctx, id)
	if err != nil {
		archiveProblem(w, ctx, "session_lookup", err, "会话目录读取失败")
		return
	}
	if !known {
		sessionUnlisted(w)
		return
	}
	closed, ok := s.releaseForArchive(w, r, id, d)
	if !ok {
		return
	}
	if closed != nil {
		select {
		case <-closed:
		case <-ctx.Done():
			problem(w, 504, "等待对话交还超时，请稍后重试")
			return
		}
		if !s.archiveAuthorized(w, r, d) {
			return
		}
	}
	if err := s.archive.ArchiveSession(ctx, id); err != nil {
		archiveProblem(w, ctx, "session_archive", err, "Codex 未确认归档，请检查电脑上的对话状态并刷新列表。")
		return
	}
	// Suppress the temporary row but keep its creation key for late retries.
	s.writeMu.Lock()
	for _, c := range s.creates {
		if c.row.ID == id {
			c.archived = true
		}
	}
	s.writeMu.Unlock()
	send(w, 200, true)
}

func (s *Server) archiveAuthorized(w http.ResponseWriter, r *http.Request, d Device) bool {
	fresh, ok := s.authorized(w, r)
	if ok && (fresh.ID != d.ID || fresh.Grant != d.Grant) {
		problem(w, 403, "设备授权已变化")
		return false
	}
	return ok
}

func (s *Server) releaseForArchive(w http.ResponseWriter, r *http.Request, id string, d Device) (<-chan struct{}, bool) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	if !s.archiveAuthorized(w, r, d) {
		return nil, false
	}
	v := s.writers[id]
	if v != nil && (v.owner != d.ID || v.client == nil || v.operating || v.stopping || v.delivering != "" || v.client.Busy() || len(v.box.Items) > 0) {
		problem(w, 409, "对话正在使用或有待发送消息，请处理完后再归档。")
		return nil, false
	}
	// A failed queue can survive an idle writer or a Core restart.
	devices, _ := s.p.state()
	for _, device := range devices {
		if !device.CanPrompt {
			continue
		}
		box, err := s.loadOutbox(id, device)
		if err != nil {
			problem(w, 500, "无法确认待发送消息的状态")
			return nil, false
		}
		if len(box.Items) > 0 {
			problem(w, 409, "请先处理这个对话的待发送消息。")
			return nil, false
		}
	}
	if v == nil {
		return nil, true
	}
	s.stopWriter(id, v)
	return v.closed, true
}
