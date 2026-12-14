package acp

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

// Writer owns a dedicated adapter. Calls are serialized by the session owner.
// ACP acknowledges insertion before generation finishes, so stdout must keep
// draining even when the phone disconnects or there are no pending calls.
type Writer struct {
	live      liveFeed
	client    *Client
	session   string
	cwd       string
	responses chan frame
	done      chan struct{}
}

func (c *Client) Resume(id, cwd string) (*Writer, error) {
	w, _, err := c.setupWriter("session/resume", id, cwd)
	return w, err
}

func (c *Client) Create(cwd string) (*Writer, string, error) {
	return c.setupWriter("session/new", "", cwd)
}

func (c *Client) setupWriter(method, id, cwd string) (*Writer, string, error) {
	w := &Writer{client: c, session: id, cwd: cwd, responses: make(chan frame, 1), done: make(chan struct{})}
	var setup struct {
		SessionID         string
		ConfigOptions     []json.RawMessage
		AvailableCommands []Command
	}
	params := map[string]any{"cwd": cwd, "mcpServers": []string{}}
	if id != "" {
		params["sessionId"] = id
	}
	err := c.Call(method, params, &setup, w.observe)
	if err != nil {
		return nil, "", err
	}
	if id == "" {
		if setup.SessionID == "" {
			return nil, "", errors.New("missing new session id")
		}
		w.session = setup.SessionID
	} else if setup.SessionID != "" && setup.SessionID != id {
		return nil, "", errors.New("unexpected resumed session")
	}
	w.live.finishReplay()
	w.live.setOptions(setup.ConfigOptions)
	if setup.AvailableCommands != nil {
		w.live.setCommands(setup.AvailableCommands)
	}
	c.BindPermissionSession(w.session, func() {
		w.live.mu.Lock()
		defer w.live.mu.Unlock()
		// Give the adapter a fresh startup window after approval.
		if !w.live.awaitingStart.IsZero() {
			w.live.awaitingStart = time.Now()
		}
		w.live.signal()
	})
	go w.listen()
	return w, w.session, nil
}
func (w *Writer) observe(method string, raw json.RawMessage) {
	if method != "session/update" {
		return
	}
	var p struct {
		SessionID string
		Update    struct {
			SessionUpdate, State, MessageID string
			StopReason                      string
			ToolCallID, Title, Status, Kind string
			Content                         json.RawMessage
			ConfigOptions                   []json.RawMessage
			AvailableCommands               []Command
			Plan                            Plan
			Meta                            struct {
				JetBrains struct {
					Air struct{ Goal json.RawMessage }
				}
				PromptSuggestions *struct {
					Suggestions []struct{ Text string }
				}
			} `json:"_meta"`
		}
	}
	if json.Unmarshal(raw, &p) != nil || p.SessionID != w.session {
		return
	}
	u := p.Update
	switch u.SessionUpdate {
	case "compaction_update":
		w.live.setCompaction(u.Status)
		return
	case "session_info_update":
		w.live.setGoal(u.Meta.JetBrains.Air.Goal)
	case "available_commands_update":
		w.live.setCommands(u.AvailableCommands)
		return
	case "plan_update":
		if id, content := u.Plan.Message(); id != "" {
			w.live.event("agent_message", "", id, content)
		}
		return
	}
	if u.SessionUpdate == "session_info_update" && u.Meta.PromptSuggestions != nil {
		text := ""
		if items := u.Meta.PromptSuggestions.Suggestions; len(items) > 0 {
			text = strings.TrimSpace(items[0].Text)
		}
		w.live.setSuggestion(text)
		return
	}
	if u.SessionUpdate == "config_option_update" {
		w.live.setOptions(u.ConfigOptions)
		return
	}
	if u.SessionUpdate == "tool_call" || u.SessionUpdate == "tool_call_update" {
		w.live.tool(u.ToolCallID, u.Title, u.Status, u.Kind)
		return
	}
	w.live.applyEvent(u.SessionUpdate, u.State, u.MessageID, u.Content, u.StopReason)
}
func (w *Writer) listen() {
	defer close(w.done)
	for {
		f, err := w.client.nextResponse(w.observe)
		if err != nil {
			return
		}
		w.responses <- f
	}
}
func (w *Writer) Busy() bool {
	w.live.mu.Lock()
	defer w.live.mu.Unlock()
	// A local command can be acknowledged after its user_message but
	// before running. Do not close the adapter or start a queued turn in
	// that gap. A retained idempotent receipt alone has no user_message.
	return w.live.running || (w.live.promptMessageID != "" && w.live.phase != "idle")
}

// A receipt confirms insertion, not that generation has started. Keep this
// separate from Busy so an echoed command still blocks queue dispatch.
func (w *Writer) AwaitingStartSince() time.Time {
	w.live.mu.Lock()
	defer w.live.mu.Unlock()
	return w.live.awaitingStart
}

func (w *Writer) Done() <-chan struct{} { return w.done }
func (w *Writer) Close()                { w.client.Close() }

// ACP v2 cancellation is a notification. The idle update confirms completion.
func (w *Writer) CancelTurn(ctx context.Context, turn uint64) error {
	// Mark the target before writing: the adapter may emit idle before
	// write returns. Never hold the live lock across a blocking pipe write.
	l := &w.live
	l.mu.Lock()
	if turn == 0 || !l.running || l.turn.TurnID != turn {
		l.mu.Unlock()
		return nil
	}
	l.stopping = true
	var changed <-chan struct{} = l.changed
	l.mu.Unlock()
	err := w.client.CancelSession(w.session)
	defer func() {
		l.mu.Lock()
		if l.turn.TurnID == turn {
			l.stopping = false
			if err != nil && l.inferredStop && l.turn.Outcome == "stopped" {
				// An unrelated idle raced a failed write.
				l.turn.Outcome = "completed"
				l.signal()
			}
		}
		l.mu.Unlock()
	}()
	if err != nil {
		return err
	}
	for {
		select {
		case <-changed:
			current, next := w.Snapshot()
			if current.ActiveTurn != turn {
				return nil
			}
			changed = next
		case <-w.done:
			return errors.New("writer disconnected")
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

func (w *Writer) Prompt(text, key string) (string, error) {
	return w.PromptBlocks([]media.Block{{Type: "text", Text: text}}, key)
}
func (w *Writer) PromptBlocks(blocks []media.Block, key string) (string, error) {
	var ack struct{ MessageID string }
	err := w.call("session/prompt", map[string]any{"sessionId": w.session, "prompt": blocks, "idempotencyKey": key}, &ack)
	if err != nil {
		return "", err
	}
	if ack.MessageID == "" {
		return "", ProtocolError("missing prompt receipt")
	}
	return ack.MessageID, nil
}

func (w *Writer) call(method string, params, result any) error {
	c := w.client
	c.next++
	if err := c.request(method, params); err != nil {
		return err
	}
	select {
	case f := <-w.responses:
		return c.decode(f, result)
	case <-w.done:
		return ProtocolError("writer disconnected")
	}
}

func (w *Writer) PendingPermissions() []Permission { return w.client.PendingPermissions() }
func (w *Writer) ClaimPermission(id, option string) (func() error, error) {
	return w.client.ClaimPermission(id, option)
}

func (w *Writer) EnablePermissionUI() { w.client.EnablePermissionUI() }
