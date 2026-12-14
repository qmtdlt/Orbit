package core

import (
	"net/http"
	"slices"
	"strings"
	"time"
)

// A pull exists only while a user is requesting a copy. The workspace heartbeat
// carries a request ID and a verified device identity, never the actual list.
type quickPrompt struct {
	Title string `json:"title"`
	Text  string `json:"text"`
}

// One exchange per requesting workspace member. Guarded by pairs.mu and never
// included in workspaceTrust, the signed roster, or the device file.
type quickPromptPull struct {
	id, root, source string
	requesterID      string
	sourceID         string
	until            time.Time
	timer            *time.Timer
	state            string
	items            []quickPrompt
}

func (p *pairs) quickPromptKey(d Device) string {
	t := p.space.trust
	if d.ID == "" || t.Owner == "" || !t.roster.includes(p.space.hostID) || !p.active(d) {
		return ""
	}
	if d.ID == t.Owner && d.WorkspaceKey == "" {
		return t.roster.Root
	}
	return d.WorkspaceKey
}

func (p *pairs) forgetQuickPromptPull(peer string) {
	if x := p.space.pulls[peer]; x != nil {
		x.timer.Stop()
		delete(p.space.pulls, peer)
	}
}

// Invalidate both ends on removal, re-pairing or revocation. Re-adding a
// device must not bring back an old transfer.
func (p *pairs) pruneQuickPromptPulls() {
	if len(p.space.pulls) == 0 {
		return
	}
	active := make(map[string]string)
	for _, d := range p.devices {
		if key := p.quickPromptKey(d); key != "" {
			active[key] = d.ID
		}
	}
	for peer, x := range p.space.pulls {
		if x.root != p.space.trust.roster.Root || !time.Now().Before(x.until) ||
			active[peer] != x.requesterID || active[x.source] != x.sourceID {
			p.forgetQuickPromptPull(peer)
		}
	}
}

func (p *pairs) addQuickPromptRequest(d Device, reply map[string]any) {
	if len(p.space.pulls) == 0 {
		return
	}
	p.pruneQuickPromptPulls()
	key := p.quickPromptKey(d)
	var first *quickPromptPull
	for peer, x := range p.space.pulls {
		if x.source == key && x.state == "pending" && (first == nil || x.until.Before(first.until)) {
			first = x
			reply["quickPromptRequest"] = map[string]string{"id": x.id, "peer": peer}
		}
	}
}

type quickPromptAction struct {
	Action, ID, Root, Peer string
	Items                  []quickPrompt
}

func (s *Server) quickPromptTransfer(w http.ResponseWriter, r *http.Request) {
	var b quickPromptAction
	// Leave room for JSON escaping. The actual byte limit is on decoded text.
	if !readBody(w, r, &b, 4<<20) {
		return
	}
	if !requestKey.MatchString(b.ID) || (b.Action == "reply") != (b.Items != nil) {
		problem(w, 400, "快捷提示词请求格式无效")
		return
	}
	size := 0
	for _, item := range b.Items {
		size += len(item.Title) + len(item.Text)
		if strings.TrimSpace(item.Title) == "" || strings.TrimSpace(item.Text) == "" {
			problem(w, 400, "快捷提示词的标题和正文不能为空")
			return
		}
	}
	if size > 512<<10 || len(b.Items) > 1000 {
		problem(w, 413, "快捷提示词最多 1000 条，合计不超过 512 KiB")
		return
	}
	cookie, err := r.Cookie(cookieName)
	if err != nil {
		problem(w, 401, "请重新配对")
		return
	}
	p := s.p
	p.mu.Lock()
	status, result := p.quickPromptAction(p.devices[digest(cookie.Value)], b)
	p.mu.Unlock()
	// Lists are immutable once accepted. No network write holds the pairs lock.
	send(w, status, result)
}

func (p *pairs) quickPromptAction(d Device, b quickPromptAction) (int, map[string]any) {
	failure := func(code int, reason string) (int, map[string]any) {
		return code, map[string]any{"error": reason}
	}
	key := p.quickPromptKey(d)
	if key == "" || b.Root != p.space.trust.roster.Root {
		return failure(403, "请先加入同一工作空间")
	}
	p.pruneQuickPromptPulls()
	peer := key
	if b.Action == "reply" || b.Action == "reject" {
		peer = b.Peer
	}
	x := p.space.pulls[peer]
	if b.Action == "request" {
		if key == b.Peer || b.Peer == "" {
			return failure(400, "请选择其他设备")
		}
		if x != nil && x.id == b.ID && x.source != b.Peer {
			return failure(409, "不能更换本次拉取的来源")
		}
		if x == nil || x.id != b.ID {
			var sourceID string
			for _, device := range p.devices {
				if p.quickPromptKey(device) == b.Peer {
					sourceID = device.ID
					break
				}
			}
			if sourceID == "" {
				return failure(403, "来源设备未连接此工作空间电脑")
			}
			if p.space.pulls == nil {
				p.space.pulls = make(map[string]*quickPromptPull)
			}
			p.forgetQuickPromptPull(peer)
			const ttl = 2 * time.Minute
			x = &quickPromptPull{id: b.ID, root: b.Root, source: b.Peer, requesterID: d.ID,
				sourceID: sourceID, until: time.Now().Add(ttl), state: "pending"}
			p.space.pulls[peer] = x
			x.timer = time.AfterFunc(ttl, func() {
				p.mu.Lock()
				defer p.mu.Unlock()
				if p.space.pulls[peer] == x {
					delete(p.space.pulls, peer)
				}
			})
		}
	}
	if x == nil || x.id != b.ID {
		if b.Action == "cancel" {
			return 200, map[string]any{"state": "cancelled"}
		}
		return failure(410, "拉取请求已失效")
	}
	switch b.Action {
	case "request", "poll":
		if x.state == "ready" {
			return 200, map[string]any{"state": x.state, "items": x.items}
		}
	case "cancel":
		p.forgetQuickPromptPull(peer)
		return 200, map[string]any{"state": "cancelled"}
	case "reply", "reject":
		if key != x.source || d.ID != x.sourceID {
			return failure(403, "仅指定来源设备可以回复")
		}
		next := "rejected"
		if b.Action == "reply" {
			next = "ready"
		}
		if x.state != "pending" && (x.state != next || !slices.Equal(x.items, b.Items)) {
			return failure(409, "该拉取请求已处理")
		}
		x.state, x.items = next, b.Items
	default:
		return failure(400, "无效的拉取操作")
	}
	return 200, map[string]any{"state": x.state}
}
