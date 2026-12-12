package core

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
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
	PushToken   string    `json:"pushToken,omitempty"`
	PushDetails bool      `json:"pushDetails,omitempty"`
	Grant       string    `json:"grant,omitempty"`
	CanPrompt   bool      `json:"canPrompt,omitempty"`
	ID          string    `json:"id"`
	Name        string    `json:"name"`
	Until       time.Time `json:"until"`
}
type request struct {
	ID    string    `json:"id"`
	Name  string    `json:"name"`
	Code  string    `json:"code"`
	Until time.Time `json:"until"`
	hash  string
}
type pairs struct {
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
	dir := filepath.Dir(p.path)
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
	if err = os.Rename(f.Name(), p.path); err != nil {
		return err
	}
	p.devices = next
	return nil
}
func (p *pairs) live() map[string]Device {
	next := map[string]Device{}
	for k, d := range p.devices {
		if time.Now().Before(d.Until) {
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
	return d, ok && time.Now().Before(d.Until)
}

func (p *pairs) allowPrompt(id string, allow bool) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	next := p.live()
	for key, d := range next {
		if d.ID == id {
			if allow && !d.CanPrompt {
				d.Grant = secret(12)
			}
			d.CanPrompt = allow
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
func (p *pairs) state() ([]Device, *request) {
	p.mu.Lock()
	defer p.mu.Unlock()
	list := []Device{}
	for _, d := range p.live() {
		d.PushToken = ""
		list = append(list, d)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Until.Before(list[j].Until) })
	if p.pending != nil && time.Now().Before(p.pending.Until) {
		return list, p.pending
	}
	return list, nil
}
func (p *pairs) decide(id string, approve bool) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	r := p.pending
	if r == nil || id != r.ID || !time.Now().Before(r.Until) {
		return errors.New("request expired")
	}
	if approve {
		next := p.live()
		next[r.hash] = Device{ID: r.ID, Name: r.Name, Until: time.Now().Add(lifetime)}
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
	next := p.live()
	for key, d := range next {
		if d.ID == id {
			delete(next, key)
			return p.save(next)
		}
	}
	return errors.New("unknown device")
}
