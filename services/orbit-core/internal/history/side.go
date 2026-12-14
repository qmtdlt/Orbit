package history

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"strings"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

// The foreground ACP v1 client holds a pending session/prompt for its
// entire turn. Fork via another connection so side prompts never steer it.
func (w *agySession) OpenSide(ctx context.Context) (acp.SideChat, error) {
	c, err := w.reader.open(ctx)
	if err != nil {
		return nil, err
	}
	context.AfterFunc(ctx, c.Close)
	if !c.CanFork {
		return nil, errors.New("Antigravity does not support forks")
	}
	var fork struct {
		SessionID     string
		ConfigOptions []agyConfigOption
	}
	if err := c.Call("session/fork", map[string]any{"sessionId": w.id, "cwd": w.cwd, "mcpServers": []string{}}, &fork, nil); err != nil {
		return nil, err
	}
	if fork.SessionID == "" || fork.SessionID == w.id {
		return nil, errors.New("invalid Antigravity fork")
	}
	// Do not carry an auto-approve mode over to a panel with no approvals.
	// This client deliberately never calls EnablePermissionUI.
	mode := func(option agyConfigOption) bool { return option.ID == "mode" || option.ConfigID == "mode" }
	if slices.ContainsFunc(fork.ConfigOptions, mode) {
		var result struct{ ConfigOptions []agyConfigOption }
		params := map[string]string{"sessionId": fork.SessionID, "configId": "mode", "value": "default"}
		if err := c.Call("session/set_config_option", params, &result, nil); err != nil {
			return nil, err
		}
		if !slices.ContainsFunc(result.ConfigOptions, func(o agyConfigOption) bool { return mode(o) && o.Current == "default" }) {
			return nil, errors.New("Antigravity did not confirm side mode")
		}
	} else {
		var ack struct{}
		if err := c.Call("session/set_mode", map[string]string{"sessionId": fork.SessionID, "modeId": "default"}, &ack, nil); err != nil {
			return nil, err
		}
	}
	return &agySide{client: c, id: fork.SessionID}, nil
}

type agySide struct {
	client *acp.Client
	id     string
}

func (s *agySide) Ask(question string, update func(string)) error {
	var result struct{ StopReason string }
	var reply strings.Builder
	var messageID string
	overflow := false
	err := s.client.Call("session/prompt", map[string]any{
		"sessionId": s.id,
		"prompt":    []media.Block{{Type: "text", Text: acp.SideInstructions + "\n\n" + question}},
	}, &result, func(method string, raw json.RawMessage) {
		if method != "session/update" || overflow {
			return
		}
		var event struct {
			SessionID string
			Update    agyUpdate
		}
		if json.Unmarshal(raw, &event) != nil || event.SessionID != s.id {
			return
		}
		u := event.Update
		if u.Kind != "agent_message" && u.Kind != "agent_message_chunk" {
			return
		}
		var blocks []struct{ Type, Text string }
		if len(u.Content) > 0 && u.Content[0] == '{' {
			var block struct{ Type, Text string }
			if json.Unmarshal(u.Content, &block) != nil {
				return
			}
			blocks = append(blocks, block)
		} else if json.Unmarshal(u.Content, &blocks) != nil {
			return
		}
		var chunk strings.Builder
		for _, b := range blocks {
			if b.Type == "text" {
				chunk.WriteString(b.Text)
			}
		}
		if chunk.Len() == 0 {
			return
		}
		if u.Kind == "agent_message" || (u.ID != "" && messageID != "" && u.ID != messageID) {
			reply.Reset()
		}
		if u.ID != "" {
			messageID = u.ID
		}
		if reply.Len()+chunk.Len() > acp.MaxSideReply {
			overflow = true
			return
		}
		reply.WriteString(chunk.String())
		update(reply.String())
	})
	if err != nil {
		return err
	}
	if overflow {
		return acp.ErrSideLimit
	}
	if result.StopReason != "end_turn" || reply.Len() == 0 {
		return errors.New("Antigravity side turn failed")
	}
	return nil
}
