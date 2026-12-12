package acp

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"unicode/utf8"
)

type PermissionOption struct {
	ID   string `json:"optionId"`
	Name string `json:"name"`
	Kind string `json:"kind"`
}

type Permission struct {
	ID      string             `json:"id"`
	Title   string             `json:"title"`
	Detail  string             `json:"detail,omitempty"`
	Options []PermissionOption `json:"options"`
	rpcID   json.RawMessage
}

// Each ACP connection has at most one writable session. Read-only clients
// leave session empty and keep declining requests during history replay.
type permissions struct {
	interactive atomic.Bool
	mu          sync.Mutex
	session     string
	changed     func()
	pending     []Permission
}

func (c *Client) BindPermissionSession(session string, changed func()) {
	c.permissions.changed = changed
	c.permissions.session = session // before the writer is published
}

func (c *Client) EnablePermissionUI() { c.permissions.interactive.Store(true) }

func (c *Client) PendingPermissions() []Permission {
	p := &c.permissions
	p.mu.Lock()
	defer p.mu.Unlock()
	return slices.Clone(p.pending)
}

func (c *Client) queuePermission(f frame) bool {
	var tool struct {
		Title     string
		RawInput  json.RawMessage
		Locations []struct{ Path string }
		Content   []struct {
			Type, Path, Text string
			Content          struct{ Type, Text string }
		}
	}
	var req struct {
		SessionID, Title, Description string
		ToolCall                      json.RawMessage
		Subject                       struct {
			ToolCall     json.RawMessage
			Command, Cwd string
		}
		Options []PermissionOption
	}
	p := &c.permissions
	if !p.interactive.Load() || p.session == "" || json.Unmarshal(f.Params, &req) != nil || req.SessionID != p.session || len(req.Options) == 0 {
		return false
	}
	raw := req.ToolCall
	if len(req.Subject.ToolCall) > 0 {
		raw = req.Subject.ToolCall
	}
	_ = json.Unmarshal(raw, &tool)
	title := req.Title
	if title == "" {
		title = tool.Title
	}
	var details []string
	for _, s := range []string{req.Description, req.Subject.Command, req.Subject.Cwd, tool.Title} {
		if s != "" && s != title {
			details = append(details, s)
		}
	}
	for _, l := range tool.Locations {
		if l.Path != "" {
			details = append(details, l.Path)
		}
	}
	for _, block := range tool.Content {
		switch block.Type {
		case "content":
			if block.Content.Type == "text" {
				details = append(details, block.Content.Text)
			}
		case "text":
			details = append(details, block.Text)
		case "diff":
			details = append(details, block.Path)
		}
	}
	if len(tool.RawInput) > 0 && string(tool.RawInput) != "null" {
		details = append(details, string(tool.RawInput))
	}
	seen := make(map[string]bool)
	for _, o := range req.Options {
		if o.ID == "" || o.Name == "" || seen[o.ID] {
			return false
		}
		seen[o.ID] = true
	}
	if title == "" {
		title = "操作请求批准"
	}
	detail := truncatePermissionDetail(strings.Join(details, "\n"), 32<<10)
	p.mu.Lock()
	if len(p.pending) >= 32 {
		p.mu.Unlock()
		return false
	}
	p.pending = append(p.pending, Permission{ID: rand.Text(), Title: title, Detail: detail, Options: req.Options, rpcID: f.ID})
	p.mu.Unlock()
	p.changed()
	return true
}

func truncatePermissionDetail(s string, maxBytes int) string {
	if len(s) <= maxBytes {
		return s
	}
	cut := maxBytes
	for cut > 0 && !utf8.RuneStart(s[cut]) {
		cut--
	}
	return s[:cut] + "\n…（内容过长已截断）"
}

var ErrPermissionExpired = errors.New("permission or choice is no longer available")

// Claim once while the server still holds the writer lease lock. The potentially
// blocking pipe write happens after releasing that lock.
func (c *Client) ClaimPermission(id, option string) (func() error, error) {
	p := &c.permissions
	p.mu.Lock()
	i := slices.IndexFunc(p.pending, func(r Permission) bool { return r.ID == id })
	if i < 0 || (option != "" && !slices.ContainsFunc(p.pending[i].Options, func(o PermissionOption) bool { return o.ID == option })) {
		p.mu.Unlock()
		return nil, ErrPermissionExpired
	}
	rpcID := p.pending[i].rpcID
	p.pending = slices.Delete(p.pending, i, i+1)
	p.mu.Unlock()
	p.changed()
	outcome := map[string]string{"outcome": "cancelled"}
	if option != "" {
		outcome = map[string]string{"outcome": "selected", "optionId": option}
	}
	return func() error {
		return c.write(map[string]any{"jsonrpc": "2.0", "id": rpcID, "result": map[string]any{"outcome": outcome}})
	}, nil
}

func (c *Client) cancelPermission(raw json.RawMessage) error {
	var params struct{ RequestID json.RawMessage }
	if json.Unmarshal(raw, &params) != nil {
		return nil
	}
	for _, r := range c.PendingPermissions() {
		if string(r.rpcID) == string(params.RequestID) {
			send, err := c.ClaimPermission(r.ID, "")
			if errors.Is(err, ErrPermissionExpired) {
				return nil
			}
			if err != nil {
				return err
			}
			return send()
		}
	}
	return nil
}
