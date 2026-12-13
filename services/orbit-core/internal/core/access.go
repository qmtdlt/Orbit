package core

import "net/http"

// Only the loopback admin page can delegate management. Existing pairings and
// workspace membership alone never confer control over independent devices.
func (s *Server) managementPermission(w http.ResponseWriter, r *http.Request) {
	var b struct {
		ID    string
		Allow *bool
	}
	if !body(w, r, &b) {
		return
	}
	if b.Allow == nil {
		problem(w, 400, "缺少权限设置")
		return
	}
	p := s.p
	p.mu.Lock()
	defer p.mu.Unlock()
	next := p.live()
	for k, d := range next {
		if d.ID != b.ID || d.WorkspaceKey != "" {
			continue
		}
		d.CanManage = *b.Allow
		d.CanShare = d.CanManage && p.space.trust.Owner == ""
		d.SharePrompt = d.CanShare && d.CanPrompt
		next[k] = d
		if p.save(next) != nil {
			problem(w, 500, "无法保存管理权限")
			return
		}
		send(w, 200, true)
		return
	}
	problem(w, 409, "请刷新设备列表")
}

type accessEntry struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Prompt    bool   `json:"prompt"`
	Workspace bool   `json:"workspace"`
	CanAllow  bool   `json:"canAllow"`
	Protected bool   `json:"protected"`
	Current   bool   `json:"current"`
	MemberKey string `json:"memberKey,omitempty"`
	Limit     string `json:"limit,omitempty"`
}

func (s *Server) remoteAccess(w http.ResponseWriter, r *http.Request) {
	var b struct {
		ID     string
		Allow  *bool
		Revoke bool
	}
	change := r.Method == http.MethodPost
	if change {
		if !body(w, r, &b) {
			return
		}
		if b.ID == "" || (b.Allow != nil) == b.Revoke {
			problem(w, 400, "请选择一项操作")
			return
		}
		s.writeMu.Lock()
		defer s.writeMu.Unlock()
		defer s.stopInactiveWriters()
	}
	cookie, _ := r.Cookie(cookieName)
	p := s.p
	p.mu.Lock()
	defer p.mu.Unlock()
	manager, ok := p.devices[digest(cookie.Value)]
	owner := manager.ID != "" && manager.ID == p.space.trust.Owner
	if !ok || !p.active(manager) || (!manager.CanManage && !owner) || manager.WorkspaceKey != "" {
		problem(w, 403, "此设备没有远程管理权限")
		return
	}
	protected := func(d Device) bool { return d.ID == manager.ID || d.CanManage || d.ID == p.space.trust.Owner }
	// Existing workspace owners only see their own members, never unrelated pairings.
	visible := func(d Device) bool { return manager.CanManage || d.ID == manager.ID || d.WorkspaceKey != "" }
	canAllow := func(d Device) bool {
		if d.WorkspaceKey == "" {
			return manager.CanManage && manager.CanPrompt
		}
		return (owner || manager.CanPrompt) && p.space.canPrompt(d) && !p.space.trust.ReadOnly[d.WorkspaceKey]
	}
	if change {
		var target Device
		for _, d := range p.live() {
			if d.ID == b.ID {
				target = d
				break
			}
		}
		if target.ID == "" || !visible(target) || protected(target) || (b.Allow != nil && *b.Allow && !canAllow(target)) {
			problem(w, 403, "设备已失效或超出管理权限")
			return
		}
		var err error
		if b.Revoke {
			err = p.revokeLocked(b.ID)
		} else {
			err = p.allowPromptLocked(b.ID, *b.Allow, true)
		}
		if err != nil {
			problem(w, 409, "未能更新授权，请刷新")
			return
		}
	}
	// The owner already signed these public keys. The legacy device
	// endpoint only lists active pairings, without roster metadata.
	policy := owner && r.URL.Path == "/v1/access/policy"
	list := []accessEntry{}
	linked := map[string]bool{}
	for _, d := range p.live() {
		if !visible(d) {
			continue
		}
		entry := accessEntry{ID: d.ID, Name: d.Name, Prompt: d.CanPrompt, Workspace: d.WorkspaceKey != "",
			CanAllow: canAllow(d), Protected: protected(d), Current: d.ID == manager.ID}
		if policy && entry.Workspace {
			entry.MemberKey = d.WorkspaceKey
			entry.Limit = p.space.limit(d.WorkspaceKey)
			linked[d.WorkspaceKey] = true
		}
		list = append(list, entry)
	}
	if policy {
		for _, m := range p.space.trust.roster.Clients {
			if !linked[m.Key] {
				list = append(list, accessEntry{MemberKey: m.Key, Name: m.Name, Workspace: true, Protected: true, Limit: p.space.limit(m.Key)})
			}
		}
	}
	send(w, 200, list)
}

func (s *workspaceStore) limit(key string) string {
	switch {
	case s.trust.Blocked[key]:
		return "blocked"
	case !s.trust.Prompt || s.trust.ReadOnly[key]:
		return "local"
	case s.trust.ManagedReadOnly[key]:
		return "remote"
	}
	return ""
}
