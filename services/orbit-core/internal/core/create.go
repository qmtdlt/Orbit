package core

import (
	"context"
	"errors"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

// A retry with the same device-scoped request ID recovers the original session.
// Keep its row visible while the adapter waits for the first prompt to be saved.
type creation struct {
	done      chan struct{}
	attempted bool
	sent      bool
	archived  bool
	lease     string
	project   string
	failure   string
	row       history.Session
	until     time.Time
}

func (s *Server) createSession(w http.ResponseWriter, r *http.Request) {
	var b struct {
		RequestID, Model string
		Effort           string `json:"reasoning_effort"`
	}
	if !body(w, r, &b) {
		return
	}
	if !requestKey.MatchString(b.RequestID) {
		problem(w, 400, "缺少有效的创建编号")
		return
	}
	project := r.PathValue("id")
	s.writeMu.Lock()
	d, ok := s.authorized(w, r)
	if !ok {
		s.writeMu.Unlock()
		return
	}
	key := d.ID + "/" + b.RequestID
	now := time.Now()
	for k, c := range s.creates {
		if c.row.ID != "" && now.After(c.until) && s.writers[c.row.ID] == nil {
			delete(s.creates, k)
		}
	}
	if c := s.creates[key]; c != nil {
		s.writeMu.Unlock()
		if c.project != project {
			problem(w, 409, "同一创建编号不能更换项目")
			return
		}
		select {
		case <-r.Context().Done():
			return
		case <-c.done:
		}
		s.writeMu.Lock()
		fresh, allowed := s.authorized(w, r)
		row, archived := c.row, c.archived
		s.writeMu.Unlock()
		if !allowed {
			return
		}
		if fresh.ID != d.ID || fresh.Grant != d.Grant {
			problem(w, 403, "设备授权已变化")
			return
		}
		if archived {
			problem(w, 409, "该对话已归档")
			return
		}
		if row.ID == "" {
			problem(w, 502, c.failure)
			return
		}
		send(w, 200, row)
		return
	}
	record := &creation{project: project, until: now.Add(15 * time.Minute), done: make(chan struct{}), failure: "创建会话失败，请重试"}
	defer close(record.done)
	s.creates[key] = record
	s.writeMu.Unlock()

	if !waitForSlot(r.Context(), s.createSlots, w) {
		s.writeMu.Lock()
		delete(s.creates, key)
		s.writeMu.Unlock()
		return
	}
	defer func() { <-s.createSlots }()
	ctx, cancel := context.WithCancel(context.Background())
	timer := time.AfterFunc(75*time.Second, cancel)
	id, client, err := s.archive.NewWriter(ctx, project)
	if live, ok := client.(liveWriter); err == nil && ok {
		for _, pref := range []struct{ id, value string }{{"model", b.Model}, {"reasoning_effort", b.Effort}} {
			if pref.value == "" {
				continue
			}
			// Setting the model may replace the available reasoning levels.
			snapshot, _ := live.Snapshot()
			if current, supported := optionValue(snapshot, pref.id, pref.value); supported && current != pref.value {
				if err = live.Configure(pref.id, pref.value); err != nil {
					break
				}
			}
		}
	}
	timer.Stop()
	s.lockOutbox(id)
	var box outbox
	var readErr error
	if err == nil {
		box, readErr = s.readOutboxLocked(id, d)
	}
	fresh, allowed := s.authorized(w, r)
	if err != nil || !allowed || ctx.Err() != nil || fresh.ID != d.ID || fresh.Grant != d.Grant {
		delete(s.creates, key)
		s.writeMu.Unlock()
		if allowed {
			var protocol acp.ProtocolError
			if errors.As(err, &protocol) || errors.Is(err, exec.ErrNotFound) || errors.Is(err, os.ErrNotExist) {
				record.failure = "无法连接 Codex，请检查目标电脑上的 codex-acp 安装路径和登录状态"
				if strings.HasPrefix(project, "agy-") {
					record.failure = "无法连接 Antigravity，请检查目标电脑上的 agy 安装路径和登录状态"
				}
			}
			if errors.Is(err, history.ErrMissingProject) {
				problem(w, 404, "找不到该项目")
			} else {
				archiveProblem(w, ctx, "session_create", err, record.failure)
			}
		}
		cancel()
		if client != nil {
			client.Close()
		}
		return
	}
	row := history.Session{ID: id, Project: project, Title: "新会话", Updated: time.Now().UTC().Format(time.RFC3339Nano)}
	if readErr != nil || s.writers[id] != nil || s.archiving[id] {
		delete(s.creates, key)
		s.writeMu.Unlock()
		cancel()
		client.Close()
		problem(w, 500, "无法打开待发送消息")
		return
	}
	record.row = row
	v := &writeSession{box: box, owner: d.ID, lease: secret(18), client: client, cancel: cancel, stop: make(chan struct{}), closed: make(chan struct{}), wake: make(chan struct{}, 1), lastSeen: time.Now(), until: fresh.Until}
	v.holdRecovered()
	record.lease = v.lease
	enablePermissionUI(r, v)
	s.attachNotifications(id, v)
	s.writers[id] = v
	s.writeMu.Unlock()
	go s.watchWriter(id, v)
	send(w, 201, row)
}

func (s *Server) newSessionState(id string) (known, empty bool) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	for _, c := range s.creates {
		if !c.archived && c.row.ID == id {
			v := s.writers[id]
			if !c.sent && v == nil {
				// Both adapters may commit the first prompt before the
				// acknowledgement arrives. Let the actual catalog decide.
				if c.attempted {
					return false, false
				}
				// No writer and no durable history. Keep the phone's draft.
				return false, true
			}
			empty := v != nil && v.lease == c.lease && !c.sent && v.lastKey == "" && (!c.attempted || v.delivering != "")
			// Antigravity reads the open writer directly, including its first turn.
			if empty && strings.HasPrefix(id, "agy-") {
				empty = false
			}
			return v != nil || time.Now().Before(c.until), empty
		}
	}
	return false, false
}

func (s *Server) includeNewRows(rows []history.Session, project string, cat *history.Catalog) []history.Session {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	for _, c := range s.creates {
		if !c.archived && (project == "" || c.project == project) && c.row.ID != "" && (s.writers[c.row.ID] != nil || (c.sent && time.Now().Before(c.until))) {
			if _, listed := cat.Sessions[c.row.ID]; !listed {
				rows = append(rows, c.row)
			}
		}
	}
	return rows
}
