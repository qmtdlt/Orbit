package core

import (
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"errors"
	"maps"
	"net/http"
	"os"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// Only the workspace owner signs the roster. Verify the original bytes: Swift
// and Go do not have identical JSON escaping or dictionary ordering rules.
type signedRoster struct {
	Payload   []byte `json:"payload"`
	Signature []byte `json:"signature"`
}
type workspaceMember struct {
	Key        string            `json:"key"`
	Name       string            `json:"name"`
	DeviceKind string            `json:"deviceKind,omitempty"`
	Prompt     bool              `json:"prompt"`
	Access     map[string]string `json:"access,omitempty"`
}

func (m workspaceMember) permission(host string) string {
	switch m.Access[host] {
	case "", "inherit":
		if m.Prompt {
			return "prompt"
		}
		return "read"
	case "prompt", "read":
		return m.Access[host]
	default:
		return "deny"
	}
}

type workspaceRoster struct {
	Root            string            `json:"root"`
	OwnerDeviceKind string            `json:"ownerDeviceKind,omitempty"`
	Revision        int64             `json:"revision"`
	Clients         []workspaceMember `json:"clients"`
	Hosts           []struct {
		ID       string `json:"id"`
		Nickname string `json:"nickname"`
		Removed  bool   `json:"removed"`
	} `json:"hosts"`
}

func publicKey(value string) ed25519.PublicKey {
	b, err := base64.StdEncoding.DecodeString(value)
	if err != nil || len(b) != ed25519.PublicKeySize || base64.StdEncoding.EncodeToString(b) != value {
		return nil
	}
	return ed25519.PublicKey(b)
}
func (e signedRoster) verify() (r workspaceRoster, ok bool) {
	if len(e.Payload) > 96<<10 || json.Unmarshal(e.Payload, &r) != nil || r.Revision < 1 || len(r.Hosts) > 64 || len(r.Clients) > 64 {
		return
	}
	key := publicKey(r.Root)
	if key == nil || !ed25519.Verify(key, e.Payload, e.Signature) {
		return
	}
	ids := map[string]bool{}
	for _, host := range r.Hosts {
		if host.ID == "" || ids[host.ID] {
			return
		}
		ids[host.ID] = true
	}
	seen := map[string]bool{r.Root: true}
	for _, c := range r.Clients {
		if publicKey(c.Key) == nil || seen[c.Key] || strings.TrimSpace(c.Name) == "" || len([]rune(c.Name)) > 48 {
			return
		}
		for id, mode := range c.Access {
			if !ids[id] || (mode != "inherit" && mode != "read" && mode != "prompt" && mode != "deny") {
				return
			}
		}
		seen[c.Key] = true
	}
	return r, true
}
func (r workspaceRoster) includes(id string) bool {
	for _, h := range r.Hosts {
		if h.ID == id {
			return !h.Removed
		}
	}
	return false
}
func (r workspaceRoster) member(key string) (workspaceMember, bool) {
	for _, m := range r.Clients {
		if key == m.Key {
			return m, true
		}
	}
	return workspaceMember{}, false
}

type workspaceTrust struct {
	Owner           string
	Prompt          bool
	Envelope        signedRoster
	Blocked         map[string]bool
	ReadOnly        map[string]bool
	ManagedReadOnly map[string]bool
	ComputerName    *computerName `json:",omitempty"`
	HostOrder       *hostOrder    `json:",omitempty"`
	roster          workspaceRoster
}

// This Core is the only writer for its own display name. The name has no
// authority over the owner's signed roster or the client's pairing.
type computerName struct {
	Host     string `json:"host"`
	Version  int64  `json:"version"`
	Nickname string `json:"nickname"`
}

type renameComputer struct {
	Host     string  `json:"host"`
	Version  int64   `json:"version"`
	Nickname *string `json:"nickname"`
}

type hostOrder struct {
	Version int64    `json:"version"`
	Hosts   []string `json:"hosts"`
}

func (s *workspaceStore) computerName() *computerName {
	for _, h := range s.trust.roster.Hosts {
		if h.ID == s.hostID && !h.Removed {
			if s.trust.ComputerName != nil {
				return s.trust.ComputerName
			}
			// Existing workspaces start with the owner's original nickname.
			return &computerName{Host: h.ID, Nickname: h.Nickname}
		}
	}
	return nil
}

func (s *workspaceStore) hostOrder() *hostOrder {
	if !s.trust.roster.includes(s.hostID) {
		return nil
	}
	if s.trust.HostOrder != nil {
		return s.trust.HostOrder
	}
	ids := make([]string, 0, len(s.trust.roster.Hosts))
	for _, h := range s.trust.roster.Hosts {
		if !h.Removed {
			ids = append(ids, h.ID)
		}
	}
	return &hostOrder{Version: 0, Hosts: ids}
}

// Called with p.mu held, only after verifying the pairing and workspace membership.
func (p *pairs) workspaceReply(w http.ResponseWriter, device Device, bound bool, rename *renameComputer, order *hostOrder) {
	t := p.space.trust
	name := p.space.computerName()
	currentOrder := p.space.hostOrder()
	changed := false
	if rename != nil {
		if name == nil || rename.Host != name.Host {
			problem(w, 409, "该电脑未共享或身份已变化")
			return
		}
		if rename.Nickname == nil || rename.Version < 0 {
			problem(w, 400, "缺少电脑名称或版本无效")
			return
		}
		nickname := strings.TrimSpace(*rename.Nickname)
		if utf8.RuneCountInString(nickname) > 50 || strings.IndexFunc(nickname, unicode.IsControl) >= 0 {
			problem(w, 400, "电脑名称最多 50 个字符，不能包含控制字符")
			return
		}
		// Lost acknowledgments and stale offline edits both get the current value.
		if rename.Version == name.Version && nickname != name.Nickname {
			name = &computerName{Host: name.Host, Version: name.Version + 1, Nickname: nickname}
			t.ComputerName = name
			changed = true
		}
	}
	if order != nil {
		if currentOrder == nil {
			problem(w, 409, "该电脑未共享或身份已变化")
			return
		}
		if order.Version < 1 || len(order.Hosts) == 0 || len(order.Hosts) > 64 {
			problem(w, 400, "设备顺序无效")
			return
		}
		known := make(map[string]bool, len(t.roster.Hosts))
		for _, h := range t.roster.Hosts {
			known[h.ID] = true
		}
		seen := make(map[string]bool, len(order.Hosts))
		clean := make([]string, 0, len(order.Hosts))
		for _, id := range order.Hosts {
			if id == "" || seen[id] || !known[id] {
				problem(w, 400, "设备顺序包含重复或无效项")
				return
			}
			seen[id] = true
			clean = append(clean, id)
		}
		if order.Version > currentOrder.Version {
			currentOrder = &hostOrder{Version: order.Version, Hosts: clean}
			t.HostOrder = currentOrder
			changed = true
		}
	}
	if changed {
		if err := p.saveWorkspace(t); err != nil {
			problem(w, 500, "工作空间配置保存失败，请重新同步")
			return
		}
	}
	reply := map[string]any{"envelope": t.Envelope, "bound": bound, "computerName": name, "hostOrder": currentOrder}
	p.addQuickPromptRequest(device, reply)
	send(w, 200, reply)
}

type workspaceRequest struct {
	ID, Owner string
	Until     time.Time
	Envelope  signedRoster
}
type workspaceStore struct {
	hostID     string
	trust      workspaceTrust
	pending    *workspaceRequest
	challenges map[string]time.Time
	invite     *workspaceInvitation
	pulls      map[string]*quickPromptPull
}

func (p *pairs) loadWorkspace() error {
	path := p.path + ".workspace"
	var saved struct {
		HostID string
		Trust  workspaceTrust
	}
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		p.space.hostID = secret(18)
		return p.saveWorkspace(workspaceTrust{})
	}
	if err != nil {
		return err
	}
	if json.Unmarshal(b, &saved) != nil || saved.HostID == "" {
		return errors.New("invalid workspace file")
	}
	if saved.Trust.Owner != "" {
		r, ok := saved.Trust.Envelope.verify()
		if !ok {
			return errors.New("invalid workspace signature")
		}
		saved.Trust.roster = r
	}
	p.space.hostID, p.space.trust = saved.HostID, saved.Trust
	return p.reconcileWorkspace()
}
func (p *pairs) saveWorkspace(t workspaceTrust) error {
	if err := savePrivate(p.path+".workspace", struct {
		HostID string
		Trust  workspaceTrust
	}{p.space.hostID, t}); err != nil {
		return err
	}
	if t.Owner != p.space.trust.Owner || t.roster.Root != p.space.trust.roster.Root {
		p.space.invite = nil
	}
	p.space.trust = t
	p.pruneQuickPromptPulls()
	return nil
}
func (p *pairs) active(d Device) bool {
	if !time.Now().Before(d.Until) {
		return false
	}
	if d.WorkspaceKey == "" {
		return true
	}
	t := p.space.trust
	if d.WorkspaceRoot != t.roster.Root || !p.space.permits(d.WorkspaceKey) {
		return false
	}
	return !d.CanPrompt || p.space.effectivePrompt(d)
}

func (d *Device) setPrompt(allow bool) {
	if allow == d.CanPrompt {
		return
	}
	if d.CanPrompt {
		d.GrantChanged = true
		d.RenewedFrom = ""
	}
	d.CanPrompt = allow
	d.Grant = ""
	if allow {
		d.Grant = secret(12)
	}
}

// Only a verified claim can use this metadata. An expired cookie remains
// invalid for every authenticated API, including workspace sync.
func (p *pairs) renewable(d Device) bool {
	return d.WorkspaceKey != "" && d.WorkspaceRoot == p.space.trust.roster.Root &&
		d.CanPrompt && d.Grant != "" && !d.GrantChanged &&
		p.space.permits(d.WorkspaceKey) && p.space.effectivePrompt(d)
}

func (p *pairs) renewal(binding, member string) (Device, bool) {
	if len(binding) != 64 {
		return Device{}, false
	}
	for key, d := range p.devices {
		// A claim response can be lost after rotating the cookie. Allow the
		// same signed member to finish renewal from the old binding again.
		if (key == binding && !time.Now().Before(d.Until) || d.RenewedFrom == binding) &&
			d.WorkspaceKey == member && p.renewable(d) {
			return d, true
		}
	}
	return Device{}, false
}
func (s *workspaceStore) permits(key string) bool {
	t := s.trust
	m, ok := t.roster.member(key)
	return ok && t.roster.includes(s.hostID) && !t.Blocked[key] && m.permission(s.hostID) != "deny"
}
func (s *workspaceStore) effectivePrompt(d Device) bool {
	return s.canPrompt(d) && !s.trust.ReadOnly[d.WorkspaceKey] && !s.trust.ManagedReadOnly[d.WorkspaceKey]
}
func (s *workspaceStore) canPrompt(d Device) bool {
	if d.WorkspaceKey == "" {
		return true
	}
	m, ok := s.trust.roster.member(d.WorkspaceKey)
	return ok && s.trust.Prompt && m.permission(s.hostID) == "prompt"
}
func (p *pairs) blockWorkspaceDevice(d Device) error {
	t := p.space.trust
	if t.Owner == d.ID {
		return p.saveWorkspace(workspaceTrust{})
	}
	if d.WorkspaceKey == "" {
		return nil
	}
	t.Blocked = maps.Clone(t.Blocked)
	if t.Blocked == nil {
		t.Blocked = map[string]bool{}
	}
	t.Blocked[d.WorkspaceKey] = true
	return p.saveWorkspace(t)
}
func checkCode(root string) string { return strings.ToUpper(digest(root)[:10]) }
func (p *pairs) workspaceStatus() map[string]any {
	p.mu.Lock()
	defer p.mu.Unlock()
	if t := p.space.trust; t.Owner != "" {
		return map[string]any{"id": t.Owner, "code": checkCode(t.roster.Root), "trusted": true, "prompt": t.Prompt}
	}
	if a := p.space.pending; a != nil && time.Now().Before(a.Until) {
		r, _ := a.Envelope.verify()
		return map[string]any{"id": a.ID, "code": checkCode(r.Root)}
	}
	return nil
}

// Lock order is the same as /revoke: writeMu before pairs.mu.
func (s *Server) stopInactiveWriters() {
	p := s.p
	p.mu.Lock()
	valid := map[string]bool{}
	for _, d := range p.live() {
		if d.CanPrompt {
			valid[d.ID] = true
		}
	}
	p.mu.Unlock()
	for id, v := range s.writers {
		if !valid[v.owner] {
			s.stopWriter(id, v)
		}
	}
}
func (s *Server) workspaceDecision(w http.ResponseWriter, r *http.Request) {
	var b struct {
		ID                          string
		Approve, Prompt, Disconnect bool
	}
	if !body(w, r, &b) {
		return
	}
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	defer s.stopInactiveWriters()
	p := s.p
	p.mu.Lock()
	defer p.mu.Unlock()
	var next workspaceTrust
	if b.Disconnect {
		if b.ID == "" || p.space.trust.Owner != b.ID {
			problem(w, 409, "请刷新工作空间")
			return
		}
	} else {
		a := p.space.pending
		if a == nil || a.ID != b.ID || !time.Now().Before(a.Until) || p.space.trust.Owner != "" {
			problem(w, 409, "申请已失效")
			return
		}
		p.space.pending = nil
		if !b.Approve {
			send(w, 200, true)
			return
		}
		valid := false
		for _, d := range p.live() {
			if d.ID == a.Owner && d.WorkspaceKey == "" {
				valid = true
			}
		}
		if !valid {
			problem(w, 409, "原配对已失效")
			return
		}
		roster, _ := a.Envelope.verify()
		next = workspaceTrust{Owner: a.Owner, Prompt: b.Prompt, Envelope: a.Envelope, roster: roster}
	}
	if next.Owner != "" && p.consumeSharing() != nil {
		problem(w, 500, "无法保存配对权限")
		return
	}
	if p.saveWorkspace(next) != nil {
		problem(w, 500, "无法保存工作空间")
		return
	}
	// Remove stale tickets even if the same workspace is later trusted again.
	if err := p.save(p.live()); err != nil {
		problem(w, 500, "无法清理旧凭证")
		return
	}
	send(w, 200, true)
}

// Consume before establishing trust. Disconnecting must never silently re-enroll.
// Caller holds p.mu.
func (p *pairs) consumeSharing() error {
	next := p.live()
	changed := false
	for k, d := range next {
		if d.CanShare {
			d.CanShare = false
			d.SharePrompt = false
			next[k] = d
			changed = true
		}
	}
	if changed {
		return p.save(next)
	}
	return nil
}

// A newer signed roster may be carried by any member. A stale Core cannot
// restore a removed client. A local revocation also survives roster changes.
func (p *pairs) advance(e signedRoster, r workspaceRoster) error {
	t := p.space.trust
	if r.Root != t.roster.Root {
		return errors.New("工作空间不匹配")
	}
	if r.Revision <= t.roster.Revision {
		return p.reconcileWorkspace()
	}
	// Supersede only the old remote switch when the owner explicitly edits
	// this host. Local restrictions are independent of the signed roster.
	t.ManagedReadOnly = maps.Clone(t.ManagedReadOnly)
	for _, member := range r.Clients {
		old, _ := t.roster.member(member.Key)
		if member.Access[p.space.hostID] != old.Access[p.space.hostID] {
			delete(t.ManagedReadOnly, member.Key)
		}
	}
	t.roster, t.Envelope = r, e
	if !r.includes(p.space.hostID) {
		t.ComputerName = nil
		t.HostOrder = nil
	}
	if err := p.saveWorkspace(t); err != nil {
		return err
	}
	return p.reconcileWorkspace()
}

// A change to prompt permission should not invalidate a member's read ticket.
// Apply it before filtering active devices, also after an interrupted disk write.
func (p *pairs) reconcileWorkspace() error {
	next := maps.Clone(p.devices)
	changed := false
	for k, d := range next {
		if d.WorkspaceKey == "" {
			continue
		}
		canPrompt := p.space.effectivePrompt(d)
		if canPrompt != d.CanPrompt {
			d.setPrompt(canPrompt)
			next[k] = d
			changed = true
		}
		if !p.active(d) && !p.renewable(d) {
			delete(next, k)
			changed = true
		}
	}
	if changed {
		return p.save(next)
	}
	return nil
}

// A cheap conditional read avoids transferring a snapshot on every foreground
// poll. A proof of the private root key is required to rebind a renewed pairing.
func (s *Server) workspaceRevision(w http.ResponseWriter, req *http.Request) {
	cookie, _ := req.Cookie(cookieName)
	p := s.p
	p.mu.Lock()
	defer p.mu.Unlock()
	d, ok := p.devices[digest(cookie.Value)]
	t := p.space.trust
	if !ok || !p.active(d) || (t.Owner != d.ID && d.WorkspaceKey == "") {
		problem(w, 403, "请同步工作空间授权")
		return
	}
	reply := map[string]any{"root": t.roster.Root, "revision": t.roster.Revision, "computerName": p.space.computerName(), "hostOrder": p.space.hostOrder()}
	p.addQuickPromptRequest(d, reply)
	send(w, 200, reply)
}

func (s *Server) syncWorkspace(w http.ResponseWriter, req *http.Request) {
	var b struct {
		Envelope    signedRoster
		Enroll      bool
		OwnerProof  []byte
		MemberKey   string
		MemberProof []byte
		Adopt       bool
		Rename      *renameComputer
		Order       *hostOrder
	}
	if !readBody(w, req, &b, 160<<10) {
		return
	}
	r, ok := b.Envelope.verify()
	if !ok {
		problem(w, 400, "工作空间签名无效")
		return
	}
	cookie, _ := req.Cookie(cookieName)
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	defer s.stopInactiveWriters()
	p := s.p
	p.mu.Lock()
	defer p.mu.Unlock()
	d, ok := p.devices[digest(cookie.Value)]
	if !ok || !p.active(d) {
		problem(w, 403, "设备已失效")
		return
	}
	t := p.space.trust
	if b.Adopt && (b.MemberKey == "" || d.ID == t.Owner || d.CanManage ||
		(d.WorkspaceKey != "" && d.WorkspaceKey != b.MemberKey)) {
		problem(w, 403, "不能合并此配对")
		return
	}
	if t.Owner == "" {
		if !b.Enroll || d.WorkspaceKey != "" || !r.includes(p.space.hostID) {
			problem(w, 403, "请先在电脑上信任工作空间")
			return
		}
		if d.CanShare {
			message := []byte("orbit-rebind-v1:" + p.space.hostID + ":" + digest(cookie.Value))
			if !ed25519.Verify(publicKey(r.Root), message, b.OwnerProof) {
				problem(w, 403, "无法验证管理端身份")
				return
			}
			next := workspaceTrust{Owner: d.ID, Prompt: d.SharePrompt && d.CanPrompt, Envelope: b.Envelope, roster: r}
			if p.consumeSharing() != nil || p.saveWorkspace(next) != nil {
				problem(w, 500, "无法保存工作空间")
				return
			}
			p.space.pending = nil
			p.workspaceReply(w, d, false, b.Rename, b.Order)
			return
		}
		a := p.space.pending
		if a == nil || !time.Now().Before(a.Until) || a.Owner != d.ID {
			a = &workspaceRequest{ID: secret(12), Owner: d.ID, Until: time.Now().Add(5 * time.Minute)}
		} else if old, _ := a.Envelope.verify(); old.Root != r.Root {
			a.ID = secret(12)
		}
		a.Envelope = b.Envelope
		p.space.pending = a
		send(w, 200, map[string]bool{"pending": true})
		return
	}
	if d.ID != t.Owner && d.WorkspaceKey == "" && b.MemberKey != "" {
		key := publicKey(b.MemberKey)
		message := []byte("orbit-rebind-v1:" + p.space.hostID + ":" + digest(cookie.Value))
		if b.Adopt {
			message = []byte("orbit-adopt-v1:" + p.space.hostID + ":" + r.Root + ":" + digest(cookie.Value))
		}
		if key == nil || !ed25519.Verify(key, message, b.MemberProof) {
			problem(w, 403, "无法验证工作空间身份")
			return
		}
		if err := p.advance(b.Envelope, r); err != nil {
			problem(w, 409, "工作空间不匹配")
			return
		}
		if b.Adopt {
			if err := p.adoptPairing(digest(cookie.Value), b.MemberKey); err != nil {
				problem(w, 409, err.Error())
				return
			}
		}
		if !p.space.permits(b.MemberKey) {
			workspaceDenied(w)
			return
		}
		p.workspaceReply(w, p.devices[digest(cookie.Value)], b.Adopt, b.Rename, b.Order)
		return
	}
	if d.ID != t.Owner && d.WorkspaceKey == "" {
		message := []byte("orbit-rebind-v1:" + p.space.hostID + ":" + digest(cookie.Value))
		if !b.Enroll || r.Root != t.roster.Root || !ed25519.Verify(publicKey(r.Root), message, b.OwnerProof) {
			problem(w, 403, "请用原管理端重新申请信任")
			return
		}
		t.Owner = d.ID
		if p.saveWorkspace(t) != nil {
			problem(w, 500, "无法保存管理端")
			return
		}
	}
	if err := p.advance(b.Envelope, r); err != nil {
		problem(w, 409, "请核对工作空间或检查电脑存储")
		return
	}
	if current, exists := p.devices[digest(cookie.Value)]; !exists || !p.active(current) {
		workspaceDenied(w)
		return
	}
	p.workspaceReply(w, d, d.WorkspaceKey != "", b.Rename, b.Order)
}

// Unlike /pair/request, this cannot create trust. It requires an existing
// administrator-approved root and a one-use proof bound to this specific Core.
func (s *Server) workspaceClaim(w http.ResponseWriter, req *http.Request) {
	var b struct {
		Key, Nonce      string
		PreviousBinding string
		Proof           []byte
		Envelope        signedRoster
	}
	if !readBody(w, req, &b, 160<<10) {
		return
	}
	key := publicKey(b.Key)
	if key == nil {
		problem(w, 400, "客户端公钥无效")
		return
	}
	p := s.p
	if b.Nonce == "" {
		p.mu.Lock()
		defer p.mu.Unlock()
		if p.space.trust.Owner == "" {
			problem(w, 403, "等待电脑信任工作空间")
			return
		}
		if p.space.challenges == nil {
			p.space.challenges = map[string]time.Time{}
		}
		now := time.Now()
		for n, t := range p.space.challenges {
			if !now.Before(t) {
				delete(p.space.challenges, n)
			}
		}
		if len(p.space.challenges) >= 256 {
			problem(w, 429, "请稍后重试")
			return
		}
		n := secret(24)
		p.space.challenges[n] = now.Add(time.Minute)
		send(w, 200, map[string]string{"nonce": n, "host": p.space.hostID, "renewal": "1"})
		return
	}
	r, ok := b.Envelope.verify()
	if !ok || !ed25519.Verify(key, []byte("orbit-claim-v1:"+p.space.hostID+":"+r.Root+":"+b.Nonce), b.Proof) {
		problem(w, 403, "无法验证设备身份")
		return
	}
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	defer s.stopInactiveWriters()
	p.mu.Lock()
	defer p.mu.Unlock()
	until := p.space.challenges[b.Nonce]
	delete(p.space.challenges, b.Nonce)
	if !time.Now().Before(until) || p.advance(b.Envelope, r) != nil {
		problem(w, 403, "申请过期或工作空间不匹配")
		return
	}
	t := p.space.trust
	m, ok := t.roster.member(b.Key)
	if !ok || !p.space.permits(b.Key) {
		workspaceDenied(w)
		return
	}
	token := secret(32)
	d := Device{
		ID: secret(12), Name: m.Name, WorkspaceKey: m.Key, WorkspaceRoot: t.roster.Root,
		Until: time.Now().Add(lifetime),
	}
	d.CanPrompt = p.space.effectivePrompt(d)
	if d.CanPrompt {
		d.Grant = secret(12)
	}
	if old, ok := p.renewal(b.PreviousBinding, m.Key); ok {
		d.ID, d.Grant, d.RenewedFrom = old.ID, old.Grant, b.PreviousBinding
	}
	next := p.live()
	for k, old := range next {
		if old.WorkspaceKey == m.Key {
			// Preserve a local permission downgrade when a client retries enrollment.
			if !old.CanPrompt {
				d.CanPrompt = false
				d.Grant = ""
				d.RenewedFrom = ""
			}
			delete(next, k)
		}
	}
	next[digest(token)] = d
	if p.save(next) != nil {
		problem(w, 500, "保存设备失败")
		return
	}
	reply := map[string]any{"ticket": token, "envelope": t.Envelope, "computerName": p.space.computerName(), "hostOrder": p.space.hostOrder()}
	if d.RenewedFrom != "" {
		// The expiry sweep runs every ten seconds. A successful renewal
		// within that interval must also extend the live writer for this
		// exact grant, or its dispatcher will silently ignore new work.
		for id, v := range s.writers {
			if v.owner == d.ID && v.box.path == s.outboxPath(id, d) {
				v.until = d.Until
			}
		}
		reply["renewedFrom"] = d.RenewedFrom
	}
	send(w, 200, reply)
}

func workspaceDenied(w http.ResponseWriter) {
	send(w, 403, map[string]string{"code": "workspace_denied", "error": "此电脑已禁止访问"})
}

// Both the original pairing cookie and a signature from the member key have
// already been checked. Bind the existing ticket in place, never match by name.
func (p *pairs) adoptPairing(hash, key string) error {
	d, ok := p.devices[hash]
	t := p.space.trust
	if !ok || !p.active(d) || d.ID == t.Owner || d.CanManage || d.WorkspaceKey != "" {
		return errors.New("管理端配对不能转为普通客户端")
	}
	m, ok := t.roster.member(key)
	if !ok {
		return errors.New("此客户端已移除")
	}
	next := p.live()
	for k, other := range next {
		if other.WorkspaceKey == key {
			delete(next, k)
		}
	}
	if !p.space.permits(key) {
		delete(next, hash)
	} else {
		// Never turn a read-only independent credential into a writer on import.
		if !d.CanPrompt && !t.ReadOnly[key] && !t.ManagedReadOnly[key] && t.Prompt && m.permission(p.space.hostID) == "prompt" {
			t.ManagedReadOnly = maps.Clone(t.ManagedReadOnly)
			if t.ManagedReadOnly == nil {
				t.ManagedReadOnly = map[string]bool{}
			}
			t.ManagedReadOnly[key] = true
			if err := p.saveWorkspace(t); err != nil {
				return errors.New("无法保留原只读权限")
			}
		}
		d.WorkspaceRoot = t.roster.Root
		d.WorkspaceKey = key
		d.CanShare, d.SharePrompt = false, false
		d.setPrompt(p.space.effectivePrompt(d))
		next[hash] = d
	}
	if err := p.save(next); err != nil {
		return errors.New("无法保存设备授权")
	}
	return nil
}
