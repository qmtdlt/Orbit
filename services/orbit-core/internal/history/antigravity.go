package history

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

// ACP v1 streams content blocks without mandatory message IDs. Keep the
// writer's transcript in memory while it owns the session, so a phone poll
// never needs to load the same session in a second adapter during a turn.
type agyCursor struct {
	rewriteEpoch uint64
	window       uint64
	count        int
	lastID       string
	lastTextLen  int
	lastImgLen   int
	lastFileLen  int
}

type agySession struct {
	reader         *Reader
	cwd            string
	commands       []string
	client         *acp.Client
	id             string
	lastActivity   time.Time
	release        func()
	mu             sync.Mutex
	transcript     transcript
	lastRole       string
	lastSourceID   string
	sequence       int
	busy           bool
	live           acp.V1Feed
	turnActivity   bool
	retryKey       string
	retryID        string
	onCompletion   func(acp.Completion)
	pendingID      string
	options        []acp.Option
	modeViaSetMode bool
	rewriteEpoch   uint64

	// Only readers take batchMu. Hashing a snapshot must not hold up
	// streamed events, Busy or the live feed.
	batchMu       sync.Mutex
	batchRevision uint64
	batchKey      string
	cursors       map[string]agyCursor
}

type agyMode struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
}

func (a *Agents) openSession(ctx context.Context, id, cwd string) (*agySession, error) {
	c, err := a.agy.open(ctx)
	if err != nil {
		return nil, err
	}
	w := &agySession{reader: a.agy, client: c, id: id, cwd: cwd, transcript: transcript{media: a.agy.Media, positions: map[string]int{}, recent: true}}
	w.live.Wake()
	method := "session/new"
	params := map[string]any{"cwd": cwd, "mcpServers": []string{}}
	if id != "" {
		method = "session/load"
		params["sessionId"] = id
	}
	var result struct {
		SessionID         string
		AvailableCommands []acp.Command
		ConfigOptions     []agyConfigOption
		Modes             *struct {
			CurrentModeID  string    `json:"currentModeId"`
			AvailableModes []agyMode `json:"availableModes"`
		} `json:"modes"`
	}
	// A new session can announce commands before its ID is known. Keep
	// only that announcement and bind it to the ID in the response.
	var early struct {
		SessionID string
		Update    agyUpdate
	}
	if err = c.Call(method, params, &result, func(method string, raw json.RawMessage) {
		if id == "" && method == "session/update" {
			var event struct {
				SessionID string
				Update    agyUpdate
			}
			if json.Unmarshal(raw, &event) == nil && event.Update.Kind == "available_commands_update" {
				early = event
			}
			return
		}
		w.observe(method, raw)
	}); err != nil {
		c.Close()
		return nil, err
	}
	if id == "" {
		w.id = result.SessionID
		if early.SessionID == w.id {
			w.commands = acp.MenuCommands(early.Update.AvailableCommands)
		}
	}
	if result.AvailableCommands != nil {
		w.commands = acp.MenuCommands(result.AvailableCommands)
	}
	if w.id == "" || (result.SessionID != "" && result.SessionID != w.id) {
		c.Close()
		return nil, errors.New("invalid Antigravity session ID")
	}
	if err := w.transcript.err; err != nil {
		c.Close()
		return nil, err
	}
	if result.ConfigOptions != nil {
		w.replaceOptions(result.ConfigOptions)
	}
	if !slices.ContainsFunc(w.options, func(o acp.Option) bool { return o.ID == "mode" }) &&
		result.Modes != nil && len(result.Modes.AvailableModes) > 0 {
		choices := make([]acp.Choice, 0, len(result.Modes.AvailableModes))
		for _, m := range result.Modes.AvailableModes {
			if m.ID != "" && m.Name != "" {
				choices = append(choices, acp.Choice{Value: m.ID, Name: m.Name, Description: m.Description})
			}
		}
		if len(choices) > 0 {
			w.options = append(w.options, acp.Option{ID: "mode", Type: "select", Current: result.Modes.CurrentModeID, Choices: choices})
			w.modeViaSetMode = true
			w.live.Wake()
		}
	}
	return w, nil
}
func (w *agySession) Close() {
	if w.release != nil {
		w.release()
	}
	w.client.Close()
}
func (w *agySession) Done() <-chan struct{} { return w.client.Done() }
func (w *agySession) LastActivity() time.Time {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.lastActivity
}
func (w *agySession) Busy() bool { w.mu.Lock(); defer w.mu.Unlock(); return w.busy }
func (w *agySession) OnCompletion(f func(acp.Completion)) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.onCompletion = f
}

// ACP v1 describes an option with "id" (or "configId") and may group choices.
type agyOptionItem struct {
	acp.Choice
	Options []acp.Choice `json:"options"`
}

type agyConfigOption struct {
	ID       string          `json:"id"`
	ConfigID string          `json:"configId"`
	Type     string          `json:"type"`
	Current  string          `json:"currentValue"`
	Choices  []agyOptionItem `json:"options"`
}

// The caller owns the session mutex once the writer has been published.
func (w *agySession) replaceOptions(options []agyConfigOption) {
	mobile := make([]acp.Option, 0, 3)
	hasMode := false
	for _, option := range options {
		id := option.ID
		if id == "" {
			id = option.ConfigID
		}
		switch id {
		case "model", "mode":
		case "thought_level":
			id = "reasoning_effort"
		default:
			continue
		}
		var choices []acp.Choice
		for _, item := range option.Choices {
			if item.Value != "" {
				choices = append(choices, item.Choice)
			} else {
				for _, nested := range item.Options {
					if nested.Value != "" {
						choices = append(choices, nested)
					}
				}
			}
		}
		if option.Type == "select" && len(choices) > 0 {
			if id == "mode" {
				hasMode = true
				w.modeViaSetMode = false
			}
			mobile = append(mobile, acp.Option{ID: id, Type: "select", Current: option.Current, Choices: choices})
		}
	}
	if !hasMode && w.modeViaSetMode {
		if idx := slices.IndexFunc(w.options, func(o acp.Option) bool { return o.ID == "mode" }); idx >= 0 {
			mobile = append(mobile, w.options[idx])
		}
	}
	w.options = mobile
	w.live.Wake()
}

func (w *agySession) setCurrentMode(modeID string) {
	idx := slices.IndexFunc(w.options, func(o acp.Option) bool { return o.ID == "mode" })
	if idx < 0 || w.options[idx].Current == modeID {
		return
	}
	next := slices.Clone(w.options)
	next[idx].Current = modeID
	w.options = next
	w.live.Wake()
}

type agyUpdate struct {
	AvailableCommands []acp.Command     `json:"availableCommands,omitempty"`
	ConfigOptions     []agyConfigOption `json:"configOptions,omitempty"`
	CurrentModeID     string            `json:"currentModeId,omitempty"`
	Kind              string            `json:"sessionUpdate"`
	ToolCallID        string            `json:"toolCallId,omitempty"`
	ToolKind          string            `json:"kind,omitempty"`
	Title             string            `json:"title,omitempty"`
	Status            string            `json:"status,omitempty"`
	Content           json.RawMessage   `json:"content"`
	RawOutput         json.RawMessage   `json:"rawOutput,omitempty"`
	Entries           []acp.PlanStep    `json:"entries,omitempty"`
	ID                string            `json:"messageId"`
}

func isEmptyTextChunk(u agyUpdate) bool {
	if u.Kind != "agent_message_chunk" || len(u.Content) == 0 {
		return false
	}
	var b struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	return json.Unmarshal(u.Content, &b) == nil && b.Type == "text" && b.Text == ""
}

func (w *agySession) observe(method string, raw json.RawMessage) {
	if method != "session/update" {
		return
	}
	var n struct {
		ID     string    `json:"sessionId"`
		Update agyUpdate `json:"update"`
	}
	if json.Unmarshal(raw, &n) != nil || n.ID != w.id {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	w.lastActivity = time.Now()
	if (n.Update.Kind == "agent_message" || n.Update.Kind == "user_message") && len(n.Update.Content) > 0 && n.Update.Content[0] == '{' {
		n.Update.Content = append(append(json.RawMessage{'['}, n.Update.Content...), ']')
	}
	switch n.Update.Kind {
	case "available_commands_update":
		w.commands = acp.MenuCommands(n.Update.AvailableCommands)
		w.live.Wake()
	case "compaction_update":
		if w.busy {
			w.live.Compaction(n.Update.Status)
		}
	case "config_option_update":
		if n.Update.ConfigOptions != nil {
			w.replaceOptions(n.Update.ConfigOptions)
		}
	case "current_mode_update":
		if n.Update.CurrentModeID != "" {
			w.setCurrentMode(n.Update.CurrentModeID)
		}
	case "plan":
		if w.busy {
			w.turnActivity = true
			w.live.Plan(n.Update.Entries)
		}
	case "user_message_chunk", "user_message":
		if w.busy {
			w.turnActivity = true
			return // Already shown under the locally assigned ID.
		}
		w.appendMessage("user", n.Update)
	case "tool_call", "tool_call_update":
		// Split adjacent messages across tool boundaries so multi-step replies
		// stay separate and keep accurate tool anchors both live and on replay.
		if w.lastRole != "" {
			w.lastRole = ""
			w.lastSourceID = ""
		}
		w.observeToolMedia(n.Update)
		if w.busy {
			w.turnActivity = true
			u := n.Update
			if u.Kind == "tool_call" && u.Status == "" {
				u.Status = "pending"
			}
			w.live.Tool(u.ToolCallID, u.Title, u.Status, u.ToolKind)
		}
	case "agent_thought", "agent_thought_chunk":
		if !w.busy && w.lastRole == "user" {
			w.lastRole = ""
			w.lastSourceID = ""
		}
		if w.busy {
			w.turnActivity = true
			w.live.Thought(n.Update.Kind, n.Update.Content)
		}
	case "agent_message_chunk", "agent_message":
		if isEmptyTextChunk(n.Update) {
			return
		}
		id := w.appendMessage("assistant", n.Update)
		if w.busy {
			w.turnActivity = true
			w.live.Content(n.Update.Kind, id, n.Update.Content)
		}
	}
}
func (w *agySession) observeToolMedia(u agyUpdate) {
	if u.ToolCallID == "" || (len(u.Content) == 0 && len(u.RawOutput) == 0) {
		return
	}
	toolID := "tool-image/" + u.ToolCallID
	if _, exists := w.transcript.positions[toolID]; exists {
		w.rewriteEpoch++
	}
	scoped := agyPrefix + w.id
	raw, _ := json.Marshal(map[string]any{"sessionId": scoped, "update": u})
	w.transcript.observe(scoped, "session/update", raw)
}
func (w *agySession) appendMessage(role string, u agyUpdate) string {
	sourceID := u.ID
	if w.lastRole != role || (sourceID != "" && w.lastSourceID != "" && sourceID != w.lastSourceID) {
		w.sequence++
		w.lastRole = role
		w.lastSourceID = sourceID
	} else if sourceID != "" && w.lastSourceID == "" {
		w.lastSourceID = sourceID
	}
	// Derive the same ID in live output and a later independent replay.
	id := fmt.Sprintf("agy/%d/%s", w.sequence, role)
	if idx, exists := w.transcript.positions[id]; exists {
		if idx < len(w.transcript.messages)-1 || !strings.HasSuffix(u.Kind, "_chunk") {
			w.rewriteEpoch++
		}
	}
	u.ID = id
	scoped := agyPrefix + w.id
	raw, _ := json.Marshal(map[string]any{"sessionId": scoped, "update": u})
	w.transcript.observe(scoped, "session/update", raw)
	return id
}
func (w *agySession) batch(cursor string) (Batch, error) {
	w.batchMu.Lock()
	defer w.batchMu.Unlock()
	w.mu.Lock()
	if err := w.transcript.err; err != nil {
		w.mu.Unlock()
		return Batch{}, err
	}
	window := w.transcript.window
	revision, epoch := w.transcript.revision, w.rewriteEpoch
	reuse := w.batchKey != "" && revision == w.batchRevision
	if reuse && cursor == w.batchKey {
		w.mu.Unlock()
		return Batch{Cursor: cursor, Changes: []Change{}}, nil
	}
	rows := make([]Change, len(w.transcript.messages))
	copy(rows, w.transcript.messages)
	for i := range rows {
		rows[i].Images = append([]string(nil), rows[i].Images...)
		rows[i].Files = append([]string(nil), rows[i].Files...)
		rows[i].Append = false
	}
	w.mu.Unlock()
	if !reuse {
		// Preserve the content-based cursor used by independent replays.
		bytes, err := json.Marshal(rows)
		if err != nil {
			return Batch{}, err
		}
		w.batchKey = fmt.Sprintf("%x", sha256.Sum256(bytes))
		w.batchRevision = revision
	}
	key := w.batchKey
	current := agyCursor{rewriteEpoch: epoch, window: window, count: len(rows)}
	if len(rows) > 0 {
		last := rows[len(rows)-1]
		current.lastID = last.ID
		current.lastTextLen = len(last.Text)
		current.lastImgLen = len(last.Images)
		current.lastFileLen = len(last.Files)
	}
	if cursor == key {
		if w.cursors == nil {
			w.cursors = make(map[string]agyCursor)
		}
		w.cursors[key] = current
		return Batch{Cursor: key, Changes: []Change{}}, nil
	}
	prev, known := w.cursors[cursor]
	if w.cursors == nil {
		w.cursors = make(map[string]agyCursor)
	} else if len(w.cursors) >= 16 {
		clear(w.cursors)
	}
	w.cursors[key] = current
	if cursor != "" && known && prev.rewriteEpoch == epoch && prev.window == window && len(rows) >= prev.count {
		monotonic := true
		var delta []Change
		if prev.count > 0 {
			last := rows[prev.count-1]
			if last.ID != prev.lastID || len(last.Text) < prev.lastTextLen || len(last.Images) < prev.lastImgLen || len(last.Files) < prev.lastFileLen {
				monotonic = false
			} else if len(last.Text) > prev.lastTextLen || len(last.Images) > prev.lastImgLen || len(last.Files) > prev.lastFileLen {
				delta = append(delta, Change{
					Message: Message{
						Role:   last.Role,
						Text:   last.Text[prev.lastTextLen:],
						Images: append([]string(nil), last.Images[prev.lastImgLen:]...),
						Files:  append([]string(nil), last.Files[prev.lastFileLen:]...),
					},
					ID:     last.ID,
					Append: true,
				})
			}
		}
		if monotonic {
			delta = append(delta, rows[prev.count:]...)
			if delta == nil {
				delta = []Change{}
			}
			return Batch{Reset: false, Cursor: key, Changes: delta}, nil
		}
	}
	return Batch{Reset: true, Truncated: window != 0, Cursor: key, Changes: rows}, nil
}
func (w *agySession) Snapshot() (acp.Live, <-chan struct{}) {
	return w.SnapshotSince(acp.LiveVersions{})
}

// A command can be the very first thing typed before takeover. AGY
// sometimes advertises these commands just after session/new returns.
func (w *agySession) WaitForCommands(ctx context.Context) {
	for {
		w.mu.Lock()
		if w.commands != nil {
			w.mu.Unlock()
			return
		}
		_, changed := w.live.Snapshot()
		w.mu.Unlock()
		select {
		case <-ctx.Done():
			return
		case <-w.Done():
			return
		case <-changed:
		}
	}
}

func (w *agySession) SnapshotSince(known acp.LiveVersions) (acp.Live, <-chan struct{}) {
	w.mu.Lock()
	defer w.mu.Unlock()
	data, changed := w.live.SnapshotSince(known)
	data.Options = w.options
	data.Commands = append([]string{}, w.commands...)
	for _, o := range w.options {
		if o.ID == "mode" && slices.ContainsFunc(o.Choices, func(c acp.Choice) bool { return c.Value == "plan" }) &&
			slices.ContainsFunc(o.Choices, func(c acp.Choice) bool { return c.Value == "default" }) {
			data.Commands = append(data.Commands, "plan")
		}
	}
	if w.client.CanFork {
		data.Commands = append(data.Commands, "btw")
	}
	data.Permissions = w.PendingPermissions()
	return data, changed
}

func (w *agySession) CancelTurn(ctx context.Context, turn uint64) error {
	current, changed := w.Snapshot()
	if turn == 0 || current.ActiveTurn != turn {
		return nil
	}
	if err := w.client.CancelSession(w.id); err != nil {
		return err
	}
	for {
		// A permission request can race the cancel notification.
		for _, request := range current.Permissions {
			reply, err := w.ClaimPermission(request.ID, "")
			if errors.Is(err, acp.ErrPermissionExpired) {
				continue
			}
			if err != nil {
				return err
			}
			if err := reply(); err != nil {
				return err
			}
		}
		select {
		case <-changed:
			current, changed = w.Snapshot()
			if current.ActiveTurn != turn {
				return nil
			}
		case <-w.Done():
			return acp.ProtocolError("writer disconnected")
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

func (w *agySession) call(method string, params, result any, sent func()) (func(), error) {
	applied, err := w.client.CallWithSent(method, params, result, w.observe, sent)
	var protocol acp.ProtocolError
	if errors.As(err, &protocol) {
		// Framing is no longer trustworthy, even if the child is still alive.
		w.client.Close()
	}
	return applied, err
}

func (w *agySession) Configure(id, value string) error {
	wireID := id
	switch id {
	case "model", "mode":
	case "reasoning_effort":
		wireID = "thought_level"
	default:
		return errors.New("unsupported Antigravity option")
	}
	w.mu.Lock()
	useSetMode := id == "mode" && w.modeViaSetMode
	w.mu.Unlock()
	if useSetMode {
		var result struct{}
		params := map[string]string{"sessionId": w.id, "modeId": value}
		applied, err := w.call("session/set_mode", params, &result, nil)
		defer applied()
		if err != nil {
			return err
		}
		w.mu.Lock()
		defer w.mu.Unlock()
		w.setCurrentMode(value)
		return nil
	}
	var result struct{ ConfigOptions []agyConfigOption }
	params := map[string]string{"sessionId": w.id, "configId": wireID, "value": value}
	applied, err := w.call("session/set_config_option", params, &result, nil)
	defer applied()
	if err != nil {
		return err
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if result.ConfigOptions != nil {
		w.replaceOptions(result.ConfigOptions)
	}
	if !slices.ContainsFunc(w.options, func(o acp.Option) bool { return o.ID == id && o.Current == value }) {
		return errors.New("Antigravity did not confirm the selected value")
	}
	return nil
}
func (w *agySession) Prompt(text, key string) (string, error) {
	return w.PromptBlocks([]media.Block{{Type: "text", Text: text}}, key)
}
func (w *agySession) PromptBlocks(blocks []media.Block, key string) (string, error) {
	raw, err := json.Marshal(blocks)
	if err != nil {
		return "", err
	}
	w.mu.Lock()
	if w.busy {
		w.mu.Unlock()
		return "", errors.New("Antigravity is busy")
	}
	w.busy = true
	w.pendingID = ""
	w.turnActivity = false
	previousRole, previousSourceID, previousSequence := w.lastRole, w.lastSourceID, w.sequence
	w.mu.Unlock()

	var id string
	var appended bool
	var evicted *transcript
	var result struct{ StopReason string }
	applied, err := w.call("session/prompt", map[string]any{"sessionId": w.id, "prompt": blocks}, &result, func() {
		w.mu.Lock()
		defer w.mu.Unlock()
		if w.retryID != "" && w.retryKey == key {
			id = w.retryID
			w.lastRole = ""
			w.lastSourceID = ""
		} else {
			w.lastRole = ""
			w.lastSourceID = ""
			before := w.transcript
			id = w.appendMessage("user", agyUpdate{Kind: "user_message", Content: raw})
			if before.window != w.transcript.window {
				// A provisional row can cross the history limit. Keep the
				// old window until the adapter accepts or rejects this turn.
				evicted = &before
			}
			appended = true
		}
		w.pendingID = id
		w.lastActivity = time.Now()
		w.live.Start(id)
		if len(blocks) > 0 && blocks[0].Type == "text" && strings.TrimSpace(blocks[0].Text) == "/compact" {
			w.live.Compaction("in_progress")
		}
	})
	defer applied()
	if err == nil && result.StopReason == "" {
		err = errors.New("missing Antigravity stop reason")
	}
	w.mu.Lock()
	w.busy = false
	var completion acp.Completion
	if id != "" {
		completion = w.live.Finish(agyOutcome(result.StopReason, err))
		w.retryID, w.retryKey = "", ""
		if err != nil {
			// No echo, activity, or reply: undo only this attempt's provisional user row.
			// Otherwise keep the evidence and reuse its ID on explicit retry.
			t := &w.transcript
			// Appending the row may also have evicted a prefix.
			start := len(t.messages) - 1
			if appended && !w.turnActivity && start >= 0 && t.messages[start].ID == id {
				delete(t.positions, id)
				delete(t.builders, start)
				t.size -= len(t.messages[start].Text)
				t.messages[start] = Change{}
				t.messages = t.messages[:start]
				if evicted != nil {
					delete(evicted.positions, id)
					evicted.revision = t.revision
					*t = *evicted
				}
				t.revision++
				w.lastRole, w.lastSourceID, w.sequence = previousRole, previousSourceID, previousSequence
				w.rewriteEpoch++
				w.pendingID = ""
			} else {
				w.retryKey, w.retryID = key, id
			}
		}
	} else {
		w.pendingID = ""
	}
	callback := w.onCompletion
	w.mu.Unlock()
	if callback != nil && id != "" {
		go callback(completion)
	}
	if err != nil {
		return "", err
	}
	return id, nil
}

func agyOutcome(reason string, err error) string {
	if err != nil {
		return "failed"
	}
	switch reason {
	case "end_turn":
		return "completed"
	case "cancelled":
		return "stopped"
	case "max_tokens", "max_turn_requests", "refusal", "error":
		return "failed"
	default:
		return ""
	}
}

func (w *agySession) InFlightMessageID() string { w.mu.Lock(); defer w.mu.Unlock(); return w.pendingID }
func (w *agySession) ClearInFlight() {
	w.mu.Lock()
	defer w.mu.Unlock()
	if !w.busy {
		w.pendingID = ""
	}
}

func (w *agySession) PendingPermissions() []acp.Permission { return w.client.PendingPermissions() }
func (w *agySession) ClaimPermission(id, option string) (func() error, error) {
	return w.client.ClaimPermission(id, option)
}

func (w *agySession) EnablePermissionUI() { w.client.EnablePermissionUI() }
