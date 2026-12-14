package core

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"maps"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const lifetime = 30 * 24 * time.Hour

func secret(n int) string {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(buf)
}
func digest(s string) string { d := sha256.Sum256([]byte(s)); return hex.EncodeToString(d[:]) }

type Device struct {
	// A fresh claim may recover an expired member's data only if its
	// write grant has been continuous throughout this ticket's lifetime.
	GrantChanged  bool      `json:"grantChanged,omitempty"`
	RenewedFrom   string    `json:"renewedFrom,omitempty"`
	WorkspaceRoot string    `json:"workspaceRoot,omitempty"`
	WorkspaceKey  string    `json:"workspaceKey,omitempty"`
	PushToken     string    `json:"pushToken,omitempty"`
	PushDetails   bool      `json:"pushDetails,omitempty"`
	Grant         string    `json:"grant,omitempty"`
	CanPrompt     bool      `json:"canPrompt,omitempty"`
	CanShare      bool      `json:"canShare,omitempty"` // One-time permission to bind a workspace.
	CanManage     bool      `json:"canManage,omitempty"`
	SharePrompt   bool      `json:"sharePrompt,omitempty"`
	ID            string    `json:"id"`
	Name          string    `json:"name"`
	Until         time.Time `json:"until"`
}
type request struct {
	ID    string    `json:"id"`
	Name  string    `json:"name"`
	Code  string    `json:"code"`
	Until time.Time `json:"until"`
	hash  string
}
type pairs struct {
	space   workspaceStore
	mu      sync.Mutex
	path    string
	devices map[string]Device // keys are hashes of browser credentials
	invite  string
	until   time.Time
	pending *request
}

func loadPairs(path string) (*pairs, error) {
	p := &pairs{path: path, devices: map[string]Device{}}
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return p, nil
	}
	if err != nil {
		return nil, err
	}
	if err = json.Unmarshal(data, &p.devices); err != nil || p.devices == nil {
		return nil, errors.New("invalid paired device file")
	}
	return p, nil
}

// Persist before publishing a new authorization state to concurrent requests.
func (p *pairs) save(next map[string]Device) error {
	// Most changes start with live() so expired cookies are never considered
	// authenticated. Retain one inactive binding per still-authorized member
	// through unrelated changes (e.g. another device registering for push).
	replaced := make(map[string]bool)
	for _, d := range next {
		replaced[d.WorkspaceKey] = true
	}
	for key, d := range p.devices {
		if !replaced[d.WorkspaceKey] && !time.Now().Before(d.Until) && p.renewable(d) {
			next[key] = d
		}
	}
	if err := savePrivate(p.path, next); err != nil {
		return err
	}
	p.devices = next
	p.pruneQuickPromptPulls()
	return nil
}

func savePrivate(path string, next any) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".orbit-devices-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(next)
	if err == nil {
		err = f.Sync()
	}
	cerr := f.Close()
	if err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	if err = os.Rename(f.Name(), path); err != nil {
		return err
	}
	return nil
}
func (p *pairs) live() map[string]Device {
	next := map[string]Device{}
	for k, d := range p.devices {
		if p.active(d) {
			next[k] = d
		}
	}
	return next
}
func (p *pairs) valid(token string) bool {
	_, ok := p.device(token)
	return ok
}
func (p *pairs) device(token string) (Device, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	d, ok := p.devices[digest(token)]
	return d, ok && p.active(d)
}

func (p *pairs) allowPrompt(id string, allow bool) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.allowPromptLocked(id, allow, false)
}
func (p *pairs) allowPromptLocked(id string, allow, remote bool) error {
	next := p.live()
	for key, d := range next {
		if d.ID == id {
			if allow && !p.space.canPrompt(d) {
				return errors.New("workspace is read-only")
			}
			if d.WorkspaceKey != "" {
				t := p.space.trust
				if remote && allow && t.ReadOnly[d.WorkspaceKey] {
					return errors.New("restricted on computer")
				}
				if !remote {
					t.ReadOnly = maps.Clone(t.ReadOnly)
					if t.ReadOnly == nil {
						t.ReadOnly = map[string]bool{}
					}
					t.ReadOnly[d.WorkspaceKey] = !allow
				}
				t.ManagedReadOnly = maps.Clone(t.ManagedReadOnly)
				if t.ManagedReadOnly == nil {
					t.ManagedReadOnly = map[string]bool{}
				}
				t.ManagedReadOnly[d.WorkspaceKey] = remote && !allow
				if err := p.saveWorkspace(t); err != nil {
					return err
				}
			}
			d.setPrompt(allow)
			next[key] = d
			return p.save(next)
		}
	}
	return errors.New("unknown device")
}
func (p *pairs) inviteNew() string {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.invite = secret(24)
	p.until = time.Now().Add(5 * time.Minute)
	p.pending = nil
	return p.invite
}
func (p *pairs) claim(invite, name string) (string, *request, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.invite == "" || !time.Now().Before(p.until) || subtle.ConstantTimeCompare([]byte(p.invite), []byte(invite)) != 1 {
		return "", nil, false
	}
	name = strings.TrimSpace(name)
	if len([]rune(name)) > 48 || name == "" {
		return "", nil, false
	}
	token := secret(32)
	r := &request{ID: secret(12), Name: name, Code: strings.ToUpper(digest(token)[:6]), Until: time.Now().Add(5 * time.Minute), hash: digest(token)}
	p.pending = r
	p.invite = ""
	return token, r, true
}

// The icon follows the latest signed roster, without changing stored pairings.
type adminDevice struct {
	Device
	DeviceKind string `json:"deviceKind,omitempty"`
}

func (p *pairs) state() ([]adminDevice, *request) {
	p.mu.Lock()
	defer p.mu.Unlock()
	list := []adminDevice{}
	trust := &p.space.trust
	for _, d := range p.live() {
		d.PushToken = ""
		d.RenewedFrom = ""
		row := adminDevice{Device: d}
		if d.WorkspaceKey != "" {
			member, _ := trust.roster.member(d.WorkspaceKey)
			row.DeviceKind = member.DeviceKind
		} else if trust.Owner != "" && d.ID == trust.Owner {
			row.DeviceKind = trust.roster.OwnerDeviceKind
		}
		list = append(list, row)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Until.Before(list[j].Until) })
	if p.pending != nil && time.Now().Before(p.pending.Until) {
		return list, p.pending
	}
	return list, nil
}
func (p *pairs) decide(id string, approve bool) error {
	return p.decideWithPermissions(id, approve, false, false)
}
func (p *pairs) decideWithPermissions(id string, approve, prompt, manage bool) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	r := p.pending
	if r == nil || id != r.ID || !time.Now().Before(r.Until) {
		return errors.New("request expired")
	}
	if approve {
		next := p.live()
		d := Device{ID: r.ID, Name: r.Name, Until: time.Now().Add(lifetime), CanPrompt: prompt, CanShare: manage, SharePrompt: manage && prompt}
		d.CanManage = manage
		if p.space.trust.Owner != "" {
			d.CanShare, d.SharePrompt = false, false
		}
		if prompt {
			d.Grant = secret(12)
		}
		next[r.hash] = d
		if err := p.save(next); err != nil {
			return err
		}
	}
	p.pending = nil
	return nil
}
func (p *pairs) waiting(token string) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.pending != nil && time.Now().Before(p.pending.Until) && digest(token) == p.pending.hash
}
func (p *pairs) revoke(id string) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.revokeLocked(id)
}
func (p *pairs) revokeLocked(id string) error {
	next := p.live()
	for key, d := range p.devices {
		if d.ID == id && (p.active(d) || p.renewable(d)) {
			if err := p.blockWorkspaceDevice(d); err != nil {
				return err
			}
			delete(next, key)
			return p.save(next)
		}
	}
	return errors.New("unknown device")
}
