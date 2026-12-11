package acp

import (
	"encoding/json"
	"errors"
	"sync/atomic"
)

// Writer owns a dedicated adapter. Calls are serialized by the session owner.
// ACP acknowledges insertion before generation finishes, so stdout must keep
// draining even when the phone disconnects or there are no pending calls.
type Writer struct {
	client    *Client
	session   string
	busy      atomic.Bool
	responses chan frame
	done      chan struct{}
}

func (c *Client) Resume(id, cwd string) (*Writer, error) {
	w := &Writer{client: c, session: id, responses: make(chan frame, 1), done: make(chan struct{})}
	w.busy.Store(true)
	var setup struct{ SessionID string }
	err := c.Call("session/resume", map[string]any{"sessionId": id, "cwd": cwd, "mcpServers": []string{}}, &setup, w.observe)
	if err != nil {
		return nil, err
	}
	if setup.SessionID != "" && setup.SessionID != id {
		return nil, errors.New("unexpected resumed session")
	}
	go w.listen()
	return w, nil
}
func (w *Writer) observe(method string, raw json.RawMessage) {
	if method != "session/update" {
		return
	}
	var p struct {
		SessionID string
		Update    struct{ SessionUpdate, State string }
	}
	if json.Unmarshal(raw, &p) == nil && p.SessionID == w.session && p.Update.SessionUpdate == "state_update" {
		w.busy.Store(p.Update.State != "idle")
	}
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
	c := w.client
	c.next++
	err := c.request("session/prompt", map[string]any{"sessionId": w.session, "prompt": []map[string]string{{"type": "text", "text": text}}, "idempotencyKey": key})
	if err != nil {
		return "", err
	}
	select {
	case f := <-w.responses:
		var ack struct{ MessageID string }
		if err := c.decode(f, &ack); err != nil {
			return "", err
		}
		if ack.MessageID == "" {
			return "", errors.New("missing prompt receipt")
		}
		return ack.MessageID, nil
	case <-w.done:
		return "", errors.New("writer disconnected")
	}
}
