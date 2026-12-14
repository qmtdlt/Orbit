package core

import (
	"bytes"
	"net/http"
	"time"
)

// One short-lived, opaque exchange per Core. Only the paired owner can
// open an exchange, reject a request or supply a reply.
type workspaceInvitation struct {
	id             string
	until          time.Time
	request, reply []byte
	rejected       bool
}

func (p *pairs) invitation(id string) *workspaceInvitation {
	i := p.space.invite
	t := p.space.trust
	if i == nil || !time.Now().Before(i.until) || !t.roster.includes(p.space.hostID) {
		p.space.invite = nil
		return nil
	}
	if id != i.id {
		return nil
	}
	return i
}

func (s *Server) manageInvitation(w http.ResponseWriter, req *http.Request) {
	var b struct {
		ID, Action string
		Reply      []byte
	}
	if !readBody(w, req, &b, 260<<10) {
		return
	}
	cookie, err := req.Cookie(cookieName)
	if err != nil || publicKey(b.ID) == nil {
		problem(w, 400, "邀请格式无效")
		return
	}
	p := s.p
	p.mu.Lock()
	d, ok := p.devices[digest(cookie.Value)]
	t := p.space.trust
	if !ok || !p.active(d) || d.WorkspaceKey != "" || d.ID != t.Owner || !t.roster.includes(p.space.hostID) {
		p.mu.Unlock()
		problem(w, 403, "仅管理端可以发出邀请")
		return
	}
	// Replaying open must not clear an existing decision or extend its deadline.
	if b.Action == "open" && (p.space.invite == nil || p.space.invite.id != b.ID) {
		p.space.invite = &workspaceInvitation{id: b.ID, until: time.Now().Add(2 * time.Minute)}
	}
	i := p.invitation(b.ID)
	if i == nil {
		p.mu.Unlock()
		problem(w, 410, "邀请已失效，请重新生成")
		return
	}
	switch b.Action {
	case "open", "poll":
		if i.rejected {
			p.mu.Unlock()
			problem(w, 410, "已拒绝加入申请，请重新生成邀请。")
			return
		}
	case "reject":
		if i.request == nil || i.reply != nil || len(b.Reply) != 0 {
			p.mu.Unlock()
			problem(w, 409, "邀请状态已改变")
			return
		}
		// Keep the original request until expiry so only its retries see the rejection.
		i.rejected = true
		p.mu.Unlock()
		send(w, 200, struct{}{})
		return
	case "reply":
		if i.rejected || i.request == nil || len(b.Reply) < 60 || len(b.Reply) > 180<<10 || (i.reply != nil && !bytes.Equal(b.Reply, i.reply)) {
			p.mu.Unlock()
			problem(w, 409, "邀请状态已改变")
			return
		}
		i.reply = b.Reply
	default:
		p.mu.Unlock()
		problem(w, 400, "无效的邀请操作")
		return
	}
	packet := i.request
	p.mu.Unlock()
	send(w, 200, map[string]any{"request": packet})
}

// A retry must present the exact same sealed request. Another recipient
// cannot replace it, read its reply, or cause a second authorization.
func (s *Server) receiveInvitation(w http.ResponseWriter, req *http.Request) {
	var b struct {
		ID      string
		Request []byte
	}
	if !body(w, req, &b) {
		return
	}
	if len(b.Request) < 28 || len(b.Request) > 2048 {
		problem(w, 400, "邀请请求无效")
		return
	}
	p := s.p
	p.mu.Lock()
	i := p.invitation(b.ID)
	if i == nil {
		p.mu.Unlock()
		problem(w, 410, "邀请已失效，请让管理端重新生成")
		return
	}
	if i.request != nil && !bytes.Equal(i.request, b.Request) {
		p.mu.Unlock()
		problem(w, 409, "此邀请已被使用")
		return
	}
	if i.rejected {
		p.mu.Unlock()
		problem(w, 410, "管理端已拒绝加入申请，请重新获取邀请。")
		return
	}
	i.request = b.Request
	reply := i.reply
	p.mu.Unlock()
	send(w, 200, map[string]any{"reply": reply})
}
