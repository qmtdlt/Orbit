// Package history reads Codex sessions without resuming or acquiring a writer lock.
package history

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

type Project struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Path  string `json:"path"`
	Count int    `json:"count"`
}
type Session struct {
	ID      string `json:"id"`
	Project string `json:"projectId"`
	Title   string `json:"title"`
	Updated string `json:"updatedAt"`
}
type Catalog struct {
	Projects []Project
	Sessions map[string]Session
}
type Message struct {
	Role string `json:"role"`
	Text string `json:"text"`
}

type Reader struct {
	Command []string
	mu      sync.Mutex
	catalog *Catalog
	expires time.Time
	idleMu  sync.Mutex
	idle    *readAdapter
}

type Writer interface {
	Prompt(text, key string) (string, error)
	Busy() bool
	Done() <-chan struct{}
	Close()
}

var ErrMissingSession = errors.New("session missing from catalog")

func (r *Reader) OpenWriter(ctx context.Context, id string) (Writer, error) {
	cat, err := r.Catalog(ctx)
	if err != nil {
		return nil, err
	}
	session, ok := cat.Sessions[id]
	if !ok {
		return nil, ErrMissingSession
	}
	for _, project := range cat.Projects {
		if project.ID == session.Project {
			c, err := r.open(ctx)
			if err != nil {
				return nil, err
			}
			w, err := c.Resume(id, project.Path)
			if err != nil {
				c.Close()
				return nil, err
			}
			return w, nil
		}
	}
	return nil, ErrMissingSession
}

func (r *Reader) open(ctx context.Context) (*acp.Client, error) {
	c, err := acp.Start(ctx, r.Command)
	if err != nil {
		return nil, err
	}
	var hello struct {
		Protocol int `json:"protocolVersion"`
		Meta     struct {
			Read struct{ Supported bool } `json:"sessionRead"`
		} `json:"_meta"`
		Caps struct{ Session json.RawMessage } `json:"capabilities"`
	}
	caps := map[string]any{"session": map[string]any{"cursors": struct{}{}}}
	err = c.Call("initialize", map[string]any{"protocolVersion": 2, "info": map[string]string{"name": "orbit-core", "version": "0.1.0"}, "capabilities": caps}, &hello, nil)
	if err == nil && (hello.Protocol != 2 || !hello.Meta.Read.Supported || len(hello.Caps.Session) == 0) {
		err = errors.New("Codex adapter does not advertise ACP v2 session/read")
	}
	if err != nil {
		c.Close()
		return nil, err
	}
	return c, nil
}
func (r *Reader) Catalog(ctx context.Context) (*Catalog, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.catalog != nil && time.Now().Before(r.expires) {
		return r.catalog, nil
	}
	c, err := r.open(ctx)
	if err != nil {
		return nil, err
	}
	defer c.Close()
	catalog := &Catalog{Projects: []Project{}, Sessions: map[string]Session{}}
	projects := map[string]Project{}
	hidden := projectlessWorkspaces()
	err = c.ListSessions("", func(page []acp.SessionInfo) {
		for _, row := range page {
			if _, seen := catalog.Sessions[row.ID]; seen {
				continue
			}
			path := filepath.Clean(row.Cwd)
			canonical := projectPathKey(path)
			if hidden[canonical] {
				continue
			}
			hash := sha256.Sum256([]byte(canonical))
			id := fmt.Sprintf("%x", hash[:12])
			p := projects[id]
			p.ID = id
			p.Name = filepath.Base(path)
			p.Path = path
			p.Count++
			projects[id] = p
			title := strings.TrimSpace(row.Title)
			if title == "" {
				title = "未命名会话"
			}
			catalog.Sessions[row.ID] = Session{row.ID, id, title, row.Updated}
		}
	})
	if err != nil {
		return nil, err
	}
	for _, p := range projects {
		catalog.Projects = append(catalog.Projects, p)
	}
	sort.Slice(catalog.Projects, func(i, j int) bool { return catalog.Projects[i].Path < catalog.Projects[j].Path })
	r.catalog = catalog
	r.expires = time.Now().Add(30 * time.Second)
	return catalog, nil
}

// Each change combines updates for one message within one successful read.
// Append is true only if no snapshot for that ID occurred in this batch.
type Change struct {
	Message
	ID     string `json:"id"`
	Append bool   `json:"append,omitempty"`
}

type Batch struct {
	Reset   bool     `json:"reset"`
	Cursor  string   `json:"cursor"`
	Changes []Change `json:"changes"`
}

type transcript struct {
	messages  []Change
	positions map[string]int
	size      int
	err       error
}

// Accept only the selected session's user/assistant text. V2 snapshots replace
// prior text for a message ID; chunks append in stream order.
func (t *transcript) observe(target string, method string, raw json.RawMessage) {
	if method != "session/update" || t.err != nil {
		return
	}
	var n struct {
		ID     string `json:"sessionId"`
		Update struct {
			Kind    string `json:"sessionUpdate"`
			ID      string `json:"messageId"`
			Content json.RawMessage
		}
	}
	if json.Unmarshal(raw, &n) != nil || n.ID != target {
		return
	}
	u := n.Update
	var role string
	switch u.Kind {
	case "user_message", "user_message_chunk":
		role = "user"
	case "agent_message", "agent_message_chunk":
		role = "assistant"
	default:
		return
	}
	if len(u.Content) == 0 || u.ID == "" {
		return
	}
	type block struct{ Type, Text string }
	var blocks []block
	chunk := strings.HasSuffix(u.Kind, "_chunk")
	if chunk {
		var b block
		if json.Unmarshal(u.Content, &b) != nil {
			return
		}
		blocks = []block{b}
	} else if json.Unmarshal(u.Content, &blocks) != nil {
		return
	}
	var b strings.Builder
	for _, v := range blocks {
		if v.Type == "text" {
			b.WriteString(v.Text)
		}
	}
	i, exists := t.positions[u.ID]
	if !exists {
		if len(t.messages) >= 50000 {
			t.err = errors.New("history exceeds message limit")
			return
		}
		i = len(t.messages)
		t.positions[u.ID] = i
		t.messages = append(t.messages, Change{Message: Message{Role: role}, ID: u.ID, Append: chunk})
	}
	msg := &t.messages[i]
	if !chunk {
		msg.Append = false
		t.size -= len(msg.Text)
		msg.Text = ""
	}
	t.size += b.Len()
	if t.size > 16<<20 {
		t.err = errors.New("history exceeds 16 MiB text limit")
		return
	}
	msg.Text += b.String()
}

func (r *Reader) Read(ctx context.Context, id string) ([]Message, error) {
	c, err := r.open(ctx)
	if err != nil {
		return nil, err
	}
	defer c.Close()
	t := transcript{positions: map[string]int{}}
	err = c.Call("_session/read", map[string]string{"sessionId": id}, &struct{}{}, func(m string, p json.RawMessage) { t.observe(id, m, p) })
	if err != nil {
		return nil, err
	}
	if t.err != nil {
		return nil, t.err
	}
	out := make([]Message, 0, len(t.messages))
	for _, m := range t.messages {
		if m.Text != "" {
			out = append(out, m.Message)
		}
	}
	return out, nil
}
