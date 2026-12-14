// Package history reads Codex sessions without resuming or acquiring a writer lock.
package history

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"runtime"
	"slices"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/codexapp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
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
	Projects          []Project
	Sessions          map[string]Session
	UnavailableAgents []string
	// Published together so display fallbacks can check the project set
	// without waiting for a slow reader holding the catalog gate.
	source catalogSource
}
type Message struct {
	Role   string   `json:"role"`
	Text   string   `json:"text"`
	Images []string `json:"images,omitempty"`
	Files  []string `json:"files,omitempty"`
}

type Reader struct {
	Projects        *ProjectStore
	display         displayRefresh
	antigravity     bool
	Media           media.Store
	Command         []string
	gateOnce        sync.Once
	gate            chan struct{}
	catalog         atomic.Pointer[Catalog]
	expires         time.Time
	nextMissRefresh time.Time
	listReader      adapterSlot
	followReader    adapterSlot
}

type Writer interface {
	Prompt(text, key string) (string, error)
	Busy() bool
	Done() <-chan struct{}
	Close()
}

var ErrMissingSession = errors.New("session missing from catalog")

var ErrMissingProject = errors.New("project missing from catalog")

var ErrHistoryLimit = errors.New("history exceeds replay limit")

func (r *Reader) NewWriter(ctx context.Context, projectID string) (string, Writer, error) {
	cat, err := r.Catalog(ctx)
	if err != nil {
		return "", nil, err
	}
	for _, project := range cat.Projects {
		if project.ID != projectID {
			continue
		}
		c, err := r.openAdapter(ctx, true)
		if err != nil {
			return "", nil, err
		}
		w, id, err := c.Create(project.Path)
		if err != nil {
			c.Close()
			return "", nil, err
		}
		r.invalidateCatalog()
		return id, w, nil
	}
	return "", nil, ErrMissingProject
}

// Serialize refreshes, but let disconnected callers leave the queue immediately.
func (r *Reader) catalogGate() chan struct{} {
	r.gateOnce.Do(func() { r.gate = make(chan struct{}, 1) })
	return r.gate
}

func (r *Reader) invalidateCatalog() {
	gate := r.catalogGate()
	gate <- struct{}{}
	r.expires = time.Time{}
	<-gate
}

// A successful listing publishes an immutable snapshot. A follow request for a
// listed session need not wait for another request to finish refreshing it.
func (r *Reader) catalogForSession(ctx context.Context, id string) (*Catalog, error) {
	if cat := r.catalog.Load(); cat != nil {
		if _, ok := cat.Sessions[id]; ok {
			return cat, nil
		}
	}
	return r.catalogSnapshot(ctx, id)
}

func (r *Reader) HasSession(ctx context.Context, id string) (bool, error) {
	cat, err := r.catalogForSession(ctx, id)
	if err != nil {
		return false, err
	}
	_, ok := cat.Sessions[id]
	return ok, nil
}

func (r *Reader) ArchiveSession(ctx context.Context, id string) error {
	if r.antigravity || strings.HasPrefix(id, agyPrefix) {
		return ErrMissingSession
	}
	// Serialize with listing so no earlier refresh can republish the thread.
	gate := r.catalogGate()
	select {
	case gate <- struct{}{}:
		defer func() { <-gate }()
	case <-ctx.Done():
		return ctx.Err()
	}
	err := codexapp.Call(ctx, "thread/archive", map[string]string{"threadId": id}, &struct{}{})
	// Invalidate OpenWriter's fast path even if the response was lost.
	r.catalog.Store(nil)
	return err
}

func (r *Reader) OpenWriter(ctx context.Context, id string) (Writer, error) {
	cat, err := r.catalogForSession(ctx, id)
	if err != nil {
		return nil, err
	}
	session, ok := cat.Sessions[id]
	if !ok {
		return nil, ErrMissingSession
	}
	for _, project := range cat.Projects {
		if project.ID == session.Project {
			c, err := r.openAdapter(ctx, true)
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
	return r.openAdapter(ctx, false)
}

func (r *Reader) openAdapter(ctx context.Context, promptSuggestions bool) (*acp.Client, error) {
	c, err := acp.Start(ctx, r.Command)
	if err != nil {
		return nil, err
	}
	if r.antigravity {
		var hello struct {
			Protocol int `json:"protocolVersion"`
			Caps     struct {
				Load    bool                     `json:"loadSession"`
				Session struct{ Fork *struct{} } `json:"sessionCapabilities"`
			} `json:"agentCapabilities"`
		}
		err = c.Call("initialize", map[string]any{"protocolVersion": 1, "clientInfo": map[string]string{"name": "orbit-core", "version": "1"}, "clientCapabilities": struct{}{}}, &hello, nil)
		if err == nil && (hello.Protocol != 1 || !hello.Caps.Load) {
			err = errors.New("Antigravity requires ACP v1 session/load")
		}
		if err != nil {
			c.Close()
			return nil, err
		}
		c.CanFork = hello.Caps.Session.Fork != nil
		return c, nil
	}
	var hello struct {
		Protocol int `json:"protocolVersion"`
		Meta     struct {
			Read      struct{ Supported bool } `json:"sessionRead"`
			JetBrains struct {
				Air struct {
					Goal struct {
						ControlMethod string
						Actions       []string
					}
				}
			}
		} `json:"_meta"`
		Caps struct{ Session json.RawMessage } `json:"capabilities"`
	}
	caps := map[string]any{"session": map[string]any{"cursors": struct{}{}}}
	if promptSuggestions {
		caps["session"] = map[string]any{"cursors": struct{}{}, "compaction": struct{}{}}
		// codex-acp 2.13 enables predicted follow-ups for the Air extension.
		caps["_meta"] = map[string]any{"jetbrains": map[string]any{"air": struct{}{}}}
	}
	err = c.Call("initialize", map[string]any{"protocolVersion": 2, "info": map[string]string{"name": "orbit-core", "version": "0.1.0"}, "capabilities": caps}, &hello, nil)
	if err == nil && (hello.Protocol != 2 || !hello.Meta.Read.Supported || len(hello.Caps.Session) == 0) {
		err = errors.New("Codex adapter does not advertise ACP v2 session/read")
	}
	var session struct{ Fork *struct{} }
	if json.Unmarshal(hello.Caps.Session, &session) == nil {
		c.CanFork = session.Fork != nil
	}
	goal := hello.Meta.JetBrains.Air.Goal
	if goal.ControlMethod == "_session/goal" {
		for _, action := range goal.Actions {
			switch action {
			case "pause", "resume", "clear":
				c.GoalActions = append(c.GoalActions, action)
			}
		}
	}
	if err != nil {
		c.Close()
		return nil, err
	}
	return c, nil
}

func (r *Reader) Catalog(ctx context.Context) (*Catalog, error) {
	return r.catalogSnapshot(ctx, "")
}

// A writer has already looked up its project. Don't start an adapter or
// delay a notification to refresh the catalog when a turn ends.
func (r *Reader) CachedLabels(row Session) (project, title string) {
	cat := r.catalog.Load()
	if cat == nil {
		return "", row.Title
	}
	if listed, ok := cat.Sessions[row.ID]; ok {
		row.Project = listed.Project
		if listed.Title != "" && listed.Title != "未命名会话" && listed.Title != "新会话" {
			row.Title = listed.Title
		}
	}
	for _, p := range cat.Projects {
		if p.ID == row.Project {
			return p.Name, row.Title
		}
	}
	return "", row.Title
}

func (r *Reader) catalogSnapshot(ctx context.Context, missingID string) (*Catalog, error) {
	gate := r.catalogGate()
	select {
	case gate <- struct{}{}:
		defer func() { <-gate }()
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	saved, revision := r.Projects.snapshot()
	now := time.Now()
	source := catalogSource{r.Projects, revision}
	if cat := r.catalog.Load(); cat != nil && cat.source == source && now.Before(r.expires) {
		_, listed := cat.Sessions[missingID]
		if missingID == "" || listed || now.Before(r.nextMissRefresh) {
			return cat, nil
		}
		// Coalesce misses across sessions while the regular listing is fresh.
		r.nextMissRefresh = now.Add(2 * time.Second)
	}
	catalog, err := withReader(ctx, r, &r.listReader, func(c *acp.Client) (*Catalog, error) {
		return r.readCatalog(c, saved)
	})
	if err != nil {
		return nil, err
	}
	catalog.source = source
	r.catalog.Store(catalog)
	r.expires = time.Now().Add(30 * time.Second)
	if missingID != "" {
		r.nextMissRefresh = time.Now().Add(2 * time.Second)
	}
	return catalog, nil
}

// Explicit folders belong to Orbit, even when the agent cannot list sessions.
// Keep native IDs here. Agents.Catalog adds the Antigravity prefix once.
func (r *Reader) savedProjects(saved map[string]string) map[string]Project {
	projects := map[string]Project{}
	for id, path := range saved {
		if strings.HasPrefix(id, agyPrefix) == r.antigravity {
			p := folderProject(path)
			projects[p.ID] = p
		}
	}
	return projects
}

// Each attempt builds a new snapshot. Never merge pages from a failed listing.
func (r *Reader) readCatalog(c *acp.Client, saved map[string]string) (*Catalog, error) {
	catalog := &Catalog{Projects: []Project{}, Sessions: map[string]Session{}}
	projects := r.savedProjects(saved)
	var hidden map[string]bool
	if !r.antigravity {
		hidden = projectlessWorkspaces()
		for _, p := range projects {
			delete(hidden, projectPathKey(p.Path))
		}
	}
	err := c.ListSessions("", func(page []acp.SessionInfo) {
		for _, row := range page {
			if _, seen := catalog.Sessions[row.ID]; seen {
				continue
			}
			cwd := row.Cwd
			if r.antigravity {
				if runtime.GOOS == "windows" && len(cwd) > 3 && cwd[0] == '/' && cwd[2] == ':' {
					cwd = cwd[1:]
				}
				if !filepath.IsAbs(cwd) {
					continue
				}
			}
			path := filepath.Clean(cwd)
			canonical := projectPathKey(path)
			if hidden[canonical] {
				continue
			}
			p := folderProject(path)
			id := p.ID
			p.Count = projects[id].Count + 1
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
	Reset     bool     `json:"reset"`
	Truncated bool     `json:"truncated,omitempty"`
	Cursor    string   `json:"cursor"`
	Changes   []Change `json:"changes"`
}

type transcript struct {
	media     media.Store
	messages  []Change
	positions map[string]int
	builders  map[int]*strings.Builder
	recent    bool // permit a bounded suffix for a reset, never for /events
	window    uint64
	revision  uint64
	size      int
	err       error
}

// Read the selected session's messages and public image attachments. V2 snapshots replace
// prior text for a message ID; chunks append in stream order.
func (t *transcript) observe(target string, method string, raw json.RawMessage) {
	if method != "session/update" || t.err != nil {
		return
	}
	var n struct {
		ID     string `json:"sessionId"`
		Update struct {
			Kind       string `json:"sessionUpdate"`
			ToolCallID string
			Title      string
			ID         string `json:"messageId"`
			Content    json.RawMessage
			RawOutput  json.RawMessage
			Plan       acp.Plan
		}
	}
	if json.Unmarshal(raw, &n) != nil || n.ID != target {
		return
	}
	u := n.Update
	if u.Kind == "plan_update" {
		u.ID, u.Content = u.Plan.Message()
		u.Kind = "agent_message"
	}
	var role string
	var blocks []media.Block
	tool := false
	switch u.Kind {
	case "tool_call", "tool_call_update":
		var content []struct {
			Type    string
			Content media.Block
		}
		if u.ToolCallID == "" || (len(u.Content) != 0 && json.Unmarshal(u.Content, &content) != nil) {
			return
		}
		for _, item := range content {
			if item.Type == "content" && (item.Content.Type == "image" || item.Content.Type == "resource_link") {
				blocks = append(blocks, item.Content)
			}
		}
		// The standard ACP renderer reports saved-path-only output in rawOutput.
		if len(blocks) == 0 && len(u.RawOutput) != 0 {
			var output struct{ SavedPath string }
			if json.Unmarshal(u.RawOutput, &output) == nil && output.SavedPath != "" {
				blocks = append(blocks, media.Block{Type: "resource_link", URI: output.SavedPath})
			}
		}
		if len(blocks) == 0 {
			return
		}
		u.ID = "tool-image/" + u.ToolCallID
		role, tool = "assistant", true
	case "user_message", "user_message_chunk":
		role = "user"
	case "agent_message", "agent_message_chunk":
		role = "assistant"
	default:
		return
	}
	if (!tool && len(u.Content) == 0) || u.ID == "" {
		return
	}

	chunk := strings.HasSuffix(u.Kind, "_chunk")
	if chunk {
		var b media.Block
		if json.Unmarshal(u.Content, &b) != nil {
			return
		}
		blocks = []media.Block{b}
	} else if !tool && json.Unmarshal(u.Content, &blocks) != nil {
		return
	}
	var b strings.Builder
	var images []string
	var files []string
	for _, v := range blocks {
		// Codex v2 can replay a user image as a data URL inside a text link.
		if v.Type == "text" && strings.HasPrefix(v.Text, "[@image](data:image/") && strings.HasSuffix(v.Text, ")") {
			header, data, ok := strings.Cut(strings.TrimSuffix(strings.TrimPrefix(v.Text, "[@image](data:"), ")"), ";base64,")
			if ok {
				v = media.Block{Type: "image", MIME: header, Data: data}
			}
		}
		switch v.Type {
		case "text":
			if role == "user" {
				if name, ok := t.media.MentionedFile(target, v.Text); ok {
					files = append(files, name)
					continue
				}
			}
			b.WriteString(v.Text)
		case "resource_link":
			if role == "user" && v.Name != "" && strings.HasPrefix(v.URI, "file://") {
				files = append(files, v.Name)
			}
			if role == "assistant" && t.media != "" {
				ref, err := t.media.Generated(target, v.URI)
				if err == nil {
					images = append(images, ref)
				} else if u.Title == "Image generation" {
					b.WriteString("〔生成的图片仅在电脑上可用〕")
				}
			}
		case "image":
			if t.media != "" {
				id, err := t.media.Save(target, v)
				if err != nil && role == "assistant" && v.URI != "" {
					id, err = t.media.Generated(target, v.URI)
				}
				if err == nil {
					images = append(images, id)
					continue
				}
			}
			b.WriteString("〔图片无法预览〕")
		}
	}
	if tool && b.Len() == 0 && len(images) == 0 {
		return
	}
	i, exists := t.positions[u.ID]
	if !exists && b.Len() == 0 && len(images) == 0 && len(files) == 0 {
		return
	}
	if !exists {
		if !t.recent && len(t.messages) >= historyMessages {
			t.err = ErrHistoryLimit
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
		delete(t.builders, i)
		msg.Images = nil
		msg.Files = nil
	}
	t.size += b.Len()
	if !t.recent && t.size > historyBytes {
		t.err = ErrHistoryLimit
		return
	}
	t.revision++
	if msg.Text == "" {
		msg.Text = b.String()
	} else if b.Len() != 0 {
		// Only fragmented replies need a persistent builder. String() gives
		// each published batch an immutable prefix, even as more chunks arrive.
		if t.builders == nil {
			t.builders = make(map[int]*strings.Builder)
		}
		buf := t.builders[i]
		if buf == nil {
			buf = new(strings.Builder)
			buf.Grow(len(msg.Text) + b.Len())
			buf.WriteString(msg.Text)
			t.builders[i] = buf
		}
		buf.WriteString(b.String())
		msg.Text = buf.String()
	}
	msg.Files = append(msg.Files, files...)
	for _, id := range images {
		if role == "user" || !slices.Contains(msg.Images, id) {
			msg.Images = append(msg.Images, id)
		}
	}
	if t.recent {
		t.trimHistory()
	}
}

func (r *Reader) Read(ctx context.Context, id string) ([]Message, error) {
	c, err := r.open(ctx)
	if err != nil {
		return nil, err
	}
	defer c.Close()
	t := transcript{media: r.Media, positions: map[string]int{}}
	err = c.Call("_session/read", map[string]string{"sessionId": id}, &struct{}{}, func(m string, p json.RawMessage) { t.observe(id, m, p) })
	if err != nil {
		return nil, err
	}
	if t.err != nil {
		return nil, t.err
	}
	out := make([]Message, 0, len(t.messages))
	for _, m := range t.messages {
		if m.Text != "" || len(m.Images) > 0 || len(m.Files) > 0 {
			out = append(out, m.Message)
		}
	}
	return out, nil
}
