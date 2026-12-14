package acp

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"strconv"
	"strings"
)

// A side chat owns a separate process. Its context, approvals, cancellation
// and message stream must never be routed through the main writer.
type SideChat interface {
	Ask(question string, update func(text string)) error
}

const SideInstructions = "This is an independent side question. Treat the inherited conversation only as background. Do not continue its tasks or goal. Answer only the question. Use read-only inspection if needed. Do not change files, run workflows, start agents, set goals or change external state."

// codex-acp's session/fork creates a regular stored conversation. For a
// temporary branch use the App Server's ephemeral fork directly instead.
func (w *Writer) OpenSide(ctx context.Context) (SideChat, error) {
	path := os.Getenv("CODEX_PATH")
	if path == "" {
		path = "codex"
	}
	c, err := Start(ctx, []string{path, "app-server"})
	if err != nil {
		return nil, err
	}
	context.AfterFunc(ctx, c.Close)
	s := &codexSide{client: c}
	hello := map[string]any{"clientInfo": map[string]string{"name": "orbit", "version": "1"}, "capabilities": map[string]bool{"experimentalApi": true}}
	if _, err := s.request("initialize", hello, nil); err != nil {
		return nil, err
	}
	if err := c.write(map[string]string{"method": "initialized"}); err != nil {
		return nil, err
	}
	params := map[string]any{
		"threadId": w.session, "cwd": w.cwd, "ephemeral": true, "excludeTurns": true,
		"sandbox": "read-only", "approvalPolicy": "never", "developerInstructions": SideInstructions,
	}
	live, _ := w.Snapshot()
	for _, option := range live.Options {
		if option.ID == "model" && option.Current != "" {
			params["model"] = option.Current
		}
	}
	result, err := s.request("thread/fork", params, nil)
	if err != nil {
		return nil, err
	}
	var fork struct {
		Thread struct {
			ID           string
			ForkedFromID string
			Ephemeral    bool
		}
		Sandbox struct{ Type string }
	}
	if json.Unmarshal(result, &fork) != nil || fork.Thread.ID == "" || fork.Thread.ID == w.session || !fork.Thread.Ephemeral ||
		(fork.Thread.ForkedFromID != "" && fork.Thread.ForkedFromID != w.session) || fork.Sandbox.Type != "readOnly" {
		return nil, errors.New("invalid temporary Codex fork")
	}
	s.id = fork.Thread.ID
	return s, nil
}

type codexSide struct {
	client *Client
	id     string
}

// App Server uses unversioned JSON-RPC. Only read assistant text for this
// fork's own turn. Never forward raw tool, reasoning or error payloads.
func (s *codexSide) request(method string, params any, update func(string)) (json.RawMessage, error) {
	c := s.client
	c.next++
	if err := c.write(map[string]any{"method": method, "params": params, "id": c.next}); err != nil {
		return nil, err
	}
	var result json.RawMessage
	var turnID, itemID, finished string
	var text strings.Builder
	for c.reader.Scan() {
		var f frame
		if json.Unmarshal(c.reader.Bytes(), &f) != nil {
			return nil, ProtocolError("invalid Codex frame")
		}
		if len(f.ID) > 0 {
			if f.Method != "" {
				// Side questions have no approval UI. Do not auto-approve.
				if err := c.write(map[string]any{"id": f.ID, "error": map[string]any{"code": -32601, "message": "Unavailable in side chat"}}); err != nil {
					return nil, err
				}
				continue
			}
			if string(f.ID) != strconv.Itoa(c.next) || f.Error != nil || len(f.Result) == 0 {
				return nil, ProtocolError("Codex side request failed")
			}
			result = f.Result
			if update == nil {
				return result, nil
			}
			var started struct{ Turn struct{ ID string } }
			if json.Unmarshal(result, &started) != nil || started.Turn.ID == "" || (turnID != "" && turnID != started.Turn.ID) {
				return nil, ProtocolError("unexpected side turn")
			}
			turnID = started.Turn.ID
		} else if update != nil {
			var p struct {
				ThreadID, TurnID, ItemID, Delta string
				Turn                            struct{ ID, Status string }
				Item                            struct{ ID, Type, Text string }
			}
			if json.Unmarshal(f.Params, &p) != nil || p.ThreadID != s.id {
				continue
			}
			if p.TurnID == "" {
				p.TurnID = p.Turn.ID
			}
			if f.Method == "turn/started" && turnID == "" {
				turnID = p.TurnID
			}
			if turnID == "" || p.TurnID != turnID {
				continue
			}
			switch f.Method {
			case "item/agentMessage/delta":
				if itemID != p.ItemID {
					itemID = p.ItemID
					text.Reset()
				}
				if text.Len()+len(p.Delta) > MaxSideReply {
					return nil, ErrSideLimit
				}
				text.WriteString(p.Delta)
				update(text.String())
			case "item/completed":
				if p.Item.Type == "agentMessage" && p.Item.Text != "" {
					if len(p.Item.Text) > MaxSideReply {
						return nil, ErrSideLimit
					}
					itemID = p.Item.ID
					text.Reset()
					text.WriteString(p.Item.Text)
					update(text.String())
				}
			case "turn/completed":
				turnID, finished = p.Turn.ID, p.Turn.Status
			}
		}
		if result != nil && finished != "" {
			if finished != "completed" || text.Len() == 0 {
				return nil, errors.New("Codex side turn failed")
			}
			return result, nil
		}
	}
	return nil, ProtocolError("Codex side chat disconnected")
}

const MaxSideReply = 128 << 10

var ErrSideLimit = errors.New("side reply too large")

func (s *codexSide) Ask(question string, update func(string)) error {
	_, err := s.request("turn/start", map[string]any{
		"threadId":       s.id,
		"sandboxPolicy":  map[string]any{"type": "readOnly", "networkAccess": false},
		"approvalPolicy": "never",
		"input":          []map[string]string{{"type": "text", "text": question}},
	}, update)
	return err
}
