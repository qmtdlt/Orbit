package acp

import (
	"bytes"
	"encoding/json"
	"sync"
)

// Normalize ACP select and boolean options to mobile choices. Keep the wire
// type so setting Fast Mode uses the representation this adapter advertised.
type Choice struct {
	Value string `json:"value"`
	Name  string `json:"name"`
}
type Option struct {
	booleanWire bool
	ID          string   `json:"configId"`
	Type        string   `json:"type"`
	Current     string   `json:"currentValue"`
	Choices     []Choice `json:"options"`
}
type Activity struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	Status string `json:"status"`
}
type Live struct {
	Epoch    uint64     `json:"epoch"`
	Append   bool       `json:"append,omitempty"`
	Activity []Activity `json:"activity,omitempty"`
	Version  uint64     `json:"version"`
	Phase    string     `json:"phase"`
	ID       string     `json:"messageId,omitempty"`
	Text     string     `json:"text,omitempty"`
	Options  []Option   `json:"options"`
}

type liveFeed struct {
	mu        sync.Mutex
	epoch     uint64
	version   uint64
	phase, id string
	reply     bytes.Buffer
	overflow  bool
	activity  []Activity
	options   []Option
	changed   chan struct{}
}

func (l *liveFeed) signal() {
	l.version++
	if l.changed != nil {
		close(l.changed)
	}
	l.changed = make(chan struct{})
}
func (l *liveFeed) setOptions(raw []json.RawMessage) {
	var opts = []Option{}
	for _, item := range raw {
		var wire struct {
			ID      string `json:"configId"`
			Type    string
			Current json.RawMessage `json:"currentValue"`
			Options []Choice
		}
		if json.Unmarshal(item, &wire) != nil {
			continue
		}
		if wire.ID != "model" && wire.ID != "reasoning_effort" && wire.ID != "fast-mode" {
			continue
		}
		o := Option{ID: wire.ID, Type: "select", Choices: wire.Options}
		switch wire.Type {
		case "boolean":
			var current *bool
			if wire.ID != "fast-mode" || json.Unmarshal(wire.Current, &current) != nil || current == nil {
				continue
			}
			o.booleanWire = true
			o.Choices = []Choice{{"off", "Off"}, {"on", "On"}}
			o.Current = "off"
			if *current {
				o.Current = "on"
			}
		case "select":
			if len(o.Choices) == 0 || json.Unmarshal(wire.Current, &o.Current) != nil {
				continue
			}
		default:
			continue
		}
		opts = append(opts, o)
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	l.options = opts
	l.signal()
}

func (w *Writer) Snapshot() (Live, <-chan struct{}) {
	l := &w.live
	l.mu.Lock()
	defer l.mu.Unlock()
	return Live{Epoch: l.epoch, Version: l.version, Phase: l.phase, ID: l.id, Text: l.reply.String(), Options: l.options, Activity: append([]Activity(nil), l.activity...)}, l.changed
}

// Keep only the tool's public presentation fields for the current turn.
func (l *liveFeed) tool(id, title, status string) {
	if id == "" {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	for i := range l.activity {
		if l.activity[i].ID == id {
			if title != "" {
				l.activity[i].Title = shortTitle(title)
			}
			if status != "" {
				l.activity[i].Status = status
			}
			l.signal()
			return
		}
	}
	if title == "" {
		return
	}
	if len(l.activity) >= 12 {
		l.activity = l.activity[1:]
	}
	l.activity = append(l.activity, Activity{id, shortTitle(title), status})
	l.signal()
}

func shortTitle(s string) string {
	r := []rune(s)
	if len(r) > 160 {
		return string(r[:160]) + "…"
	}
	return s
}

func (l *liveFeed) event(kind, state, id string, content json.RawMessage) {
	l.mu.Lock()
	defer l.mu.Unlock()
	switch kind {
	case "user_message", "user_message_chunk":
		if l.phase != "" && l.phase != "idle" {
			return
		}
		l.epoch++
		l.activity = nil
		l.id, l.phase, l.overflow = "", "working", false
		l.reply.Reset()
	case "state_update":
		if state == "idle" {
			l.phase = "idle"
		} else if l.phase == "" || l.phase == "idle" {
			l.epoch++
			l.activity = nil
			l.id, l.overflow = "", false
			l.reply.Reset()
			l.phase = "working"
		} else {
			return
		}
	case "agent_thought", "agent_thought_chunk":
		// ACP merges summary and raw reasoning into this notification. Publish
		// only activity, never the undifferentiated reasoning payload.
		if l.phase == "thinking" {
			return
		}
		l.phase = "thinking"
	case "agent_message_chunk", "agent_message":
		if id == "" {
			return
		}
		var blocks []struct{ Type, Text string }
		if kind == "agent_message_chunk" {
			var b struct{ Type, Text string }
			if json.Unmarshal(content, &b) != nil || b.Type != "text" {
				return
			}
			blocks = append(blocks, b)
		} else if json.Unmarshal(content, &blocks) != nil {
			return
		}
		if l.id != id || kind == "agent_message" {
			l.epoch++
			l.id, l.overflow = id, false
			l.reply.Reset()
		}
		l.phase = "answering"
		for _, b := range blocks {
			if b.Type == "text" && !l.overflow {
				if l.reply.Len()+len(b.Text) > 256<<10 {
					l.overflow = true
					break
				}
				l.reply.WriteString(b.Text)
			}
		}
	default:
		return
	}
	l.signal()
}

func (w *Writer) Configure(id, value string) error {
	snapshot, _ := w.Snapshot()
	typ := "id"
	var encoded any = value
	for _, o := range snapshot.Options {
		if o.ID == id && o.booleanWire {
			typ = "boolean"
			encoded = value == "on"
			break
		}
	}
	var result struct{ ConfigOptions []json.RawMessage }
	err := w.call("session/set_config_option", map[string]any{"sessionId": w.session, "configId": id, "type": typ, "value": encoded}, &result)
	if err == nil {
		w.live.setOptions(result.ConfigOptions)
	}
	return err
}
