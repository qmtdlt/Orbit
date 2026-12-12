package history

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"sync"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

// ACP v1 streams content blocks without mandatory message IDs. Keep the
// writer's transcript in memory while it owns the session, so a phone poll
// never needs to load the same session in a second adapter during a turn.
type agySession struct {
	client       *acp.Client
	id           string
	lastActivity time.Time
	release      func()
	mu           sync.Mutex
	transcript   transcript
	lastRole     string
	sequence     int
	busy         bool
	phase        string
	turn         acp.TurnStatus
	version      uint64
	changed      chan struct{}
	onCompletion func()
	pendingID    string
	options      []acp.Option
}

func (a *Agents) openSession(ctx context.Context, id, cwd string) (*agySession, error) {
	c, err := a.agy.open(ctx)
	if err != nil {
		return nil, err
	}
	w := &agySession{client: c, id: id, transcript: transcript{media: a.agy.Media, positions: map[string]int{}}, phase: "idle", version: 1, changed: make(chan struct{})}
	method := "session/new"
	params := map[string]any{"cwd": cwd, "mcpServers": []string{}}
	if id != "" {
		method = "session/load"
		params["sessionId"] = id
	}
	var result struct {
		SessionID     string
		ConfigOptions []agyConfigOption
	}
	if err = c.Call(method, params, &result, w.observe); err != nil {
		c.Close()
		return nil, err
	}
	if id == "" {
		w.id = result.SessionID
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
func (w *agySession) Busy() bool            { w.mu.Lock(); defer w.mu.Unlock(); return w.busy }
func (w *agySession) OnCompletion(f func()) { w.mu.Lock(); defer w.mu.Unlock(); w.onCompletion = f }

// ACP v1 describes an option with "id" but addresses it with "configId".
type agyConfigOption struct {
	ID      string       `json:"id"`
	Type    string       `json:"type"`
	Current string       `json:"currentValue"`
	Choices []acp.Choice `json:"options"`
}

// The caller owns the session mutex once the writer has been published.
func (w *agySession) replaceOptions(options []agyConfigOption) {
	mobile := make([]acp.Option, 0, 2)
	for _, option := range options {
		id := option.ID
		switch id {
		case "model":
		case "thought_level":
			id = "reasoning_effort"
		default:
			continue
		}
		if option.Type == "select" && len(option.Choices) > 0 {
			mobile = append(mobile, acp.Option{ID: id, Type: "select", Current: option.Current, Choices: option.Choices})
		}
	}
	w.options = mobile
	w.signal()
}

type agyUpdate struct {
	ConfigOptions []agyConfigOption `json:"configOptions,omitempty"`
	Kind          string            `json:"sessionUpdate"`
	Content       json.RawMessage   `json:"content"`
	ID            string            `json:"messageId"`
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
	switch n.Update.Kind {
	case "config_option_update":
		if n.Update.ConfigOptions != nil {
			w.replaceOptions(n.Update.ConfigOptions)
		}
	case "user_message_chunk", "user_message":
		if w.busy {
			return
		} // The submitted content is already in the local transcript.
		w.appendMessage("user", n.Update)
	case "agent_message_chunk", "agent_message":
		w.appendMessage("assistant", n.Update)
	}
}
func (w *agySession) appendMessage(role string, u agyUpdate) string {
	if w.lastRole != role {
		w.sequence++
		w.lastRole = role
	}
	// Derive the same ID in live output and a later independent replay.
	id := fmt.Sprintf("agy/%d/%s", w.sequence, role)
	u.ID = id
	scoped := agyPrefix + w.id
	raw, _ := json.Marshal(map[string]any{"sessionId": scoped, "update": u})
	w.transcript.observe(scoped, "session/update", raw)
	return id
}
func (w *agySession) batch(cursor string) (Batch, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.transcript.err != nil {
		return Batch{}, w.transcript.err
	}
	rows := make([]Change, len(w.transcript.messages))
	copy(rows, w.transcript.messages)
	for i := range rows {
		rows[i].Images = append([]string(nil), rows[i].Images...)
		rows[i].Files = append([]string(nil), rows[i].Files...)
		rows[i].Append = false
	}
	bytes, err := json.Marshal(rows)
	if err != nil {
		return Batch{}, err
	}
	key := fmt.Sprintf("%x", sha256.Sum256(bytes))
	if cursor == key {
		return Batch{Cursor: key, Changes: []Change{}}, nil
	}
	return Batch{Reset: true, Cursor: key, Changes: rows}, nil
}
func (w *agySession) Snapshot() (acp.Live, <-chan struct{}) {
	w.mu.Lock()
	defer w.mu.Unlock()
	return acp.Live{TurnStatus: w.turn, Permissions: w.PendingPermissions(), Phase: w.phase, Version: w.version, Options: w.options}, w.changed
}
func (w *agySession) setPhase(phase string) {
	w.phase = phase
	w.signal()
}
func (w *agySession) signal() {
	w.version++
	close(w.changed)
	w.changed = make(chan struct{})
}
func (w *agySession) call(method string, params, result any) error {
	err := w.client.Call(method, params, result, w.observe)
	var protocol acp.ProtocolError
	if errors.As(err, &protocol) {
		// Framing is no longer trustworthy, even if the child is still alive.
		w.client.Close()
	}
	return err
}

func (w *agySession) Configure(id, value string) error {
	wireID := id
	switch id {
	case "model":
	case "reasoning_effort":
		wireID = "thought_level"
	default:
		return errors.New("unsupported Antigravity option")
	}
	var result struct{ ConfigOptions []agyConfigOption }
	params := map[string]string{"sessionId": w.id, "configId": wireID, "value": value}
	if err := w.call("session/set_config_option", params, &result); err != nil {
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
	w.mu.Lock()
	if w.busy {
		w.mu.Unlock()
		return "", errors.New("Antigravity is busy")
	}
	w.busy = true
	w.lastRole = ""
	raw, err := json.Marshal(blocks)
	if err != nil {
		w.busy = false
		w.mu.Unlock()
		return "", err
	}
	id := w.appendMessage("user", agyUpdate{Kind: "user_message", Content: raw})
	w.pendingID = id
	w.turn.Start()
	w.setPhase("working")
	w.mu.Unlock()
	var result struct{ StopReason string }
	err = w.call("session/prompt", map[string]any{"sessionId": w.id, "prompt": blocks}, &result)
	if err == nil && result.StopReason == "" {
		err = errors.New("missing Antigravity stop reason")
	}
	w.mu.Lock()
	w.busy = false
	w.pendingID = ""
	w.turn.Finish(agyOutcome(result.StopReason, err))
	w.setPhase("idle")
	callback := w.onCompletion
	w.mu.Unlock()
	if err != nil {
		return "", err
	}
	if callback != nil {
		go callback()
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

func (w *agySession) PendingPermissions() []acp.Permission { return w.client.PendingPermissions() }
func (w *agySession) ClaimPermission(id, option string) (func() error, error) {
	return w.client.ClaimPermission(id, option)
}

func (w *agySession) EnablePermissionUI() { w.client.EnablePermissionUI() }
