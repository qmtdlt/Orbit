package core

import (
	"net/http"
	"strings"
)

// Opening settings also takes over a writer. Require an explicit retry
// before dispatching any messages recovered from a previous writer.
func (v *writeSession) holdRecovered() {
	v.held = len(v.box.Items)
	if v.held != 0 {
		v.box.Items[0].Failed = true
	}
}

// This endpoint does not read history, open an adapter, or start delivery.
func (s *Server) readWriter(w http.ResponseWriter, r *http.Request) {
	cookie, _ := r.Cookie(cookieName)
	d, valid := s.p.device(cookie.Value)
	if !valid {
		problem(w, 401, "请重新配对这台设备")
		return
	}
	if state, ok := s.readWriterState(w, r, d, ""); ok {
		send(w, 200, state)
	}
}

func (s *Server) readWriterState(w http.ResponseWriter, r *http.Request, d Device, known string) (writerStatus, bool) {
	id := r.PathValue("sid")
	state := s.writerStateSince(id, d, known)
	if state.State != "available" {
		return state, true
	}

	s.lockOutbox(id)
	if s.writers[id] != nil {
		s.writeMu.Unlock()
		return s.writerStateSince(id, d, known), true
	}
	defer s.writeMu.Unlock()
	// Only the owner of this exact grant can consult its saved queue. Cache
	// opaque versions, never attachment data or messages, between polls.
	path := s.outboxPath(id, d)
	version := s.diskVersions[path]
	var box outbox
	if version == "" || known != version {
		var err error
		box, err = s.readOutboxLocked(id, d)
		if err != nil {
			problem(w, 500, "无法读取此会话的待发送消息")
			return writerStatus{}, false
		}
		if version == "" {
			if s.diskVersions == nil || len(s.diskVersions) >= 512 {
				s.diskVersions = make(map[string]string)
			}
			version = "saved." + secret(18)
			s.diskVersions[path] = version
		}
	}
	if !s.sameWriteGrant(w, r, d) {
		return writerStatus{}, false
	}
	state.OutboxVersion = version
	state.SerialDelivery = strings.HasPrefix(id, "agy-")
	if known != version {
		v := writeSession{box: box}
		v.holdRecovered()
		state.Outbox = v.box.Items
		state.Receipts = make(map[string]string, len(box.Receipts))
		for _, receipt := range box.Receipts {
			state.Receipts[receipt.ID] = receipt.MessageID
		}
	}
	return state, true
}
