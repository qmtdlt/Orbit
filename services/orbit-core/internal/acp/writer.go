package acp

import (
	"encoding/json"
	"errors"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
	"sync/atomic"
)

// Writer owns a dedicated adapter. Calls are serialized by the session owner.
// ACP acknowledges insertion before generation finishes, so stdout must keep
// draining even when the phone disconnects or there are no pending calls.
type Writer struct {
	live      liveFeed
	client    *Client
	session   string
	busy      atomic.Bool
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
	w := &Writer{client: c, session: id, responses: make(chan frame, 1), done: make(chan struct{})}
	w.busy.Store(id != "")
	var setup struct {
		SessionID     string
		ConfigOptions []json.RawMessage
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
	w.live.setOptions(setup.ConfigOptions)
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
			ToolCallID, Title, Status       string
			Content                         json.RawMessage
			ConfigOptions                   []json.RawMessage
		}
	}
	if json.Unmarshal(raw, &p) != nil || p.SessionID != w.session {
		return
	}
	u := p.Update
	if u.SessionUpdate == "state_update" {
		w.busy.Store(u.State != "idle")
	}
	if u.SessionUpdate == "config_option_update" {
		w.live.setOptions(u.ConfigOptions)
		return
	}
	if u.SessionUpdate == "tool_call" || u.SessionUpdate == "tool_call_update" {
		w.live.tool(u.ToolCallID, u.Title, u.Status)
		return
	}
	w.live.event(u.SessionUpdate, u.State, u.MessageID, u.Content)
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
func (w *Writer) Busy() bool            { return w.busy.Load() }
func (w *Writer) Done() <-chan struct{} { return w.done }
func (w *Writer) Close()                { w.client.Close() }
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
		return "", errors.New("missing prompt receipt")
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
		return errors.New("writer disconnected")
	}
}
