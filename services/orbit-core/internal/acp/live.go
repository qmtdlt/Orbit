package acp

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"
	"sync"
	"unicode"
)

const CollaborationMode = "collaboration_mode"

type Command struct {
	Type        string `json:"type,omitempty"`
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
}

// Orbit receives complete Markdown plan snapshots from ACP v2. Structured
// task lists are separate from the user-facing proposal.
type Plan struct{ Type, PlanID, Content string }

func (p Plan) Message() (string, json.RawMessage) {
	if p.Type != "markdown" || p.PlanID == "" || p.Content == "" {
		return "", nil
	}
	content, _ := json.Marshal([]map[string]string{{"type": "text", "text": p.Content}})
	return p.PlanID, content
}

// Normalize ACP select and boolean options to mobile choices. Keep the wire
// type so setting Fast Mode uses the representation this adapter advertised.
type Choice struct {
	Value       string `json:"value"`
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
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
	Kind   string `json:"kind,omitempty"`
}
type Live struct {
	PlanMode         *bool        `json:"planMode,omitempty"`
	CanSetGoal       bool         `json:"canSetGoal,omitempty"`
	CanListPlugins   bool         `json:"canListPlugins,omitempty"`
	Permissions      []Permission `json:"permissions,omitempty"`
	LatestActivityID string       `json:"latestActivityId,omitempty"`
	ActiveTurn       uint64       `json:"activeTurn,omitempty"`
	Epoch            uint64       `json:"epoch"`
	Append           bool         `json:"append,omitempty"`
	Activity         []Activity   `json:"activity,omitempty"`
	Version          uint64       `json:"version"`
	Phase            string       `json:"phase"`
	ID               string       `json:"messageId,omitempty"`
	Text             string       `json:"text,omitempty"`
	Options          []Option     `json:"options"`
}

type PromptSuggestion struct {
	ReplyID string `json:"replyId"`
	Text    string `json:"text"`
}

type liveFeed struct {
	planMode         *bool
	canSetGoal       bool
	skills           []Command
	suggestion       *PromptSuggestion
	onCompletion     func()
	mu               sync.Mutex
	turn             uint64
	running          bool
	epoch            uint64
	version          uint64
	phase, id        string
	reply            bytes.Buffer
	overflow         bool
	activity         []Activity
	latestActivityID string
	options          []Option
	changed          chan struct{}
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
	var planMode *bool
	for _, item := range raw {
		var wire struct {
			ID      string `json:"configId"`
			Type    string
			Current json.RawMessage `json:"currentValue"`
			Options []struct {
				Choice
				Options []Choice
			}
		}
		if json.Unmarshal(item, &wire) != nil {
			continue
		}
		if wire.ID != "mode" && wire.ID != "model" && wire.ID != "reasoning_effort" && wire.ID != "fast-mode" && wire.ID != CollaborationMode {
			continue
		}
		o := Option{ID: wire.ID, Type: "select"}
		for _, item := range wire.Options {
			if item.Value != "" {
				o.Choices = append(o.Choices, item.Choice)
			} else {
				o.Choices = append(o.Choices, item.Options...)
			}
		}
		switch wire.Type {
		case "boolean":
			var current *bool
			if wire.ID != "fast-mode" || json.Unmarshal(wire.Current, &current) != nil || current == nil {
				continue
			}
			o.booleanWire = true
			o.Choices = []Choice{{Value: "off", Name: "Off"}, {Value: "on", Name: "On"}}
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
		if o.ID == CollaborationMode {
			if (o.Current == "default" || o.Current == "plan") &&
				slices.ContainsFunc(o.Choices, func(c Choice) bool { return c.Value == "default" }) &&
				slices.ContainsFunc(o.Choices, func(c Choice) bool { return c.Value == "plan" }) {
				on := o.Current == "plan"
				planMode = &on
			}
		} else {
			opts = append(opts, o)
		}
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	l.options = opts
	l.planMode = planMode
	l.signal()
}

func (l *liveFeed) setCommands(commands []Command) {
	goal := false
	skills := []Command{}
	seen := map[string]bool{}
	for _, command := range commands {
		if command.Name == "goal" && command.Type != "skill" {
			goal = true
		}
		name, mentioned := strings.CutPrefix(command.Name, "$")
		if (mentioned || command.Type == "skill") && name != "" && strings.IndexFunc(name, unicode.IsSpace) < 0 && !seen[name] {
			seen[name] = true
			skills = append(skills, Command{Name: name, Description: command.Description})
		}
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	l.canSetGoal, l.skills = goal, skills
	l.signal()
}

func (w *Writer) PluginContext() (string, []Command) {
	w.live.mu.Lock()
	defer w.live.mu.Unlock()
	return w.cwd, w.live.skills
}

func (w *Writer) Snapshot() (Live, <-chan struct{}) {
	l := &w.live
	l.mu.Lock()
	defer l.mu.Unlock()
	var activeTurn uint64
	if l.running {
		activeTurn = l.turn
	}
	var permissions []Permission
	if w.client != nil {
		permissions = w.PendingPermissions()
	}
	return Live{
		Permissions: permissions, ActiveTurn: activeTurn, Epoch: l.epoch, Version: l.version,
		Phase: l.phase, ID: l.id, Text: l.reply.String(), Options: l.options,
		Activity: append([]Activity(nil), l.activity...), LatestActivityID: l.latestActivityID,
		PlanMode: l.planMode, CanSetGoal: l.canSetGoal, CanListPlugins: w.cwd != "",
	}, l.changed
}

// Keep only the tool's public presentation fields for the current turn.
func (l *liveFeed) tool(id, title, status, kind string) {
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
			if kind != "" {
				l.activity[i].Kind = kind
			}
			l.latestActivityID = id
			l.signal()
			return
		}
	}
	if title == "" {
		return
	}
	if len(l.activity) >= 128 {
		l.activity = l.activity[1:]
	}
	l.activity = append(l.activity, Activity{ID: id, Title: shortTitle(title), Status: status, Kind: kind})
	l.latestActivityID = id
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
		l.suggestion = nil
		if l.phase != "" && l.phase != "idle" {
			return
		}
		l.epoch++
		l.activity = nil
		l.latestActivityID = ""
		l.id, l.phase, l.overflow = "", "working", false
		l.reply.Reset()
	case "state_update":
		wasRunning := l.running
		l.running = state != "idle"
		if l.running && !wasRunning {
			l.suggestion = nil
			l.turn++
		}
		if state == "idle" {
			l.phase = "idle"
			if wasRunning && l.onCompletion != nil {
				go l.onCompletion()
			}
		} else if l.phase == "" || l.phase == "idle" {
			l.epoch++
			l.activity = nil
			l.latestActivityID = ""
			l.id, l.overflow = "", false
			l.reply.Reset()
			l.phase = "working"
		} else if wasRunning {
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

// Installed after resume replay, before the writer accepts mobile prompts.
func (w *Writer) OnCompletion(callback func()) {
	w.live.mu.Lock()
	defer w.live.mu.Unlock()
	w.live.onCompletion = callback
}

func (w *Writer) Suggestion() *PromptSuggestion {
	w.live.mu.Lock()
	defer w.live.mu.Unlock()
	if w.live.phase != "idle" || w.live.suggestion == nil || w.live.suggestion.ReplyID != w.live.id {
		return nil
	}
	return w.live.suggestion
}

func (l *liveFeed) setSuggestion(text string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if text == "" || l.id == "" {
		if l.suggestion == nil {
			return
		}
		l.suggestion = nil
	} else {
		l.suggestion = &PromptSuggestion{ReplyID: l.id, Text: text}
	}
	l.signal()
}
