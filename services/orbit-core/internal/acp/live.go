package acp

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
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
	ID              string `json:"id"`
	Title           string `json:"title"`
	Status          string `json:"status"`
	Kind            string `json:"kind,omitempty"`
	BeforeMessageID string `json:"beforeMessageId,omitempty"`
}

type PlanStep struct {
	Content string `json:"content"`
	Status  string `json:"status"`
}

// TurnStatus stays on the writer after idle, even if a phone missed the whole
// turn between polls. The writer lock protects transitions. ElapsedMS points
// to an immutable value so a snapshot can outlive the next turn.
type TurnStatus struct {
	TurnID    uint64 `json:"turnId,omitempty"`
	ElapsedMS *int64 `json:"elapsedMs,omitempty"`
	Outcome   string `json:"outcome,omitempty"`
	started   time.Time
}

func (t *TurnStatus) Start() {
	*t = TurnStatus{TurnID: t.TurnID + 1, started: time.Now()}
}

func (t *TurnStatus) Finish(outcome string) {
	t.Outcome = outcome
	if !t.started.IsZero() {
		elapsed := time.Since(t.started).Milliseconds()
		t.ElapsedMS = &elapsed
	}
}

type Live struct {
	TurnStatus
	Commands         []string       `json:"commands"`
	GoalActions      []string       `json:"goalActions,omitempty"`
	Goal             *Goal          `json:"goal,omitempty"`
	Compaction       string         `json:"compaction,omitempty"`
	CommandStatus    *CommandStatus `json:"commandStatus,omitempty"`
	PlanMode         *bool          `json:"planMode,omitempty"`
	CanSetGoal       bool           `json:"canSetGoal,omitempty"`
	CanListPlugins   bool           `json:"canListPlugins,omitempty"`
	Permissions      []Permission   `json:"permissions,omitempty"`
	LatestActivityID string         `json:"latestActivityId,omitempty"`
	ActiveTurn       uint64         `json:"activeTurn,omitempty"`
	Epoch            uint64         `json:"epoch"`
	Append           bool           `json:"append,omitempty"`
	Activity         []Activity     `json:"activity,omitempty"`
	ActivityVersion  uint64         `json:"activityVersion,omitempty"`
	Thought          string         `json:"thought,omitempty"`
	ThoughtVersion   uint64         `json:"thoughtVersion,omitempty"`
	Plan             []PlanStep     `json:"plan,omitempty"`
	PlanVersion      uint64         `json:"planVersion,omitempty"`
	Version          uint64         `json:"version"`
	Phase            string         `json:"phase"`
	PromptMessageID  string         `json:"promptMessageId,omitempty"`
	ID               string         `json:"messageId,omitempty"`
	Text             string         `json:"text,omitempty"`
	Options          []Option       `json:"options"`
}

type PromptSuggestion struct {
	ReplyID string `json:"replyId"`
	Text    string `json:"text"`
}

// Copy the finished turn before a queued prompt can reset the live preview.
type Completion struct {
	Outcome string
	Reply   string
}

type liveFeed struct {
	commands         []string
	goal             *Goal
	goalActivity     time.Time
	compaction       string
	statusPending    bool
	commandStatus    *CommandStatus
	planMode         *bool
	canSetGoal       bool
	skills           []Command
	suggestion       *PromptSuggestion
	onCompletion     func(Completion)
	mu               sync.Mutex
	turn             TurnStatus
	running          bool
	stopping         bool
	inferredStop     bool
	epoch            uint64
	version          uint64
	phase, id        string
	promptMessageID  string
	awaitingStart    time.Time
	reply            bytes.Buffer
	overflow         bool
	activity         []Activity
	activityVersion  uint64
	latestActivityID string
	thought          bytes.Buffer
	thoughtVersion   uint64
	thoughtBreak     bool
	plan             []PlanStep
	planVersion      uint64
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
	menu := MenuCommands(commands)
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
	l.commands = menu
	l.signal()
}

func (w *Writer) PluginContext() (string, []Command) {
	w.live.mu.Lock()
	defer w.live.mu.Unlock()
	return w.cwd, w.live.skills
}

// LiveVersions is scoped to a single lease. Zero means a full snapshot.
type LiveVersions struct {
	Epoch           uint64
	Offset          int
	ActivityVersion uint64
	ThoughtVersion  uint64
	PlanVersion     uint64
}

func (w *Writer) Snapshot() (Live, <-chan struct{}) {
	return w.SnapshotSince(LiveVersions{})
}

func (w *Writer) SnapshotSince(known LiveVersions) (Live, <-chan struct{}) {
	data, changed := w.live.snapshotSince(known)
	if w.client != nil {
		data.Permissions = w.PendingPermissions()
		data.GoalActions = w.client.GoalActions
		if w.client.CanFork {
			data.Commands = append(data.Commands, "btw")
		}
	}
	if data.PlanMode != nil {
		data.Commands = append(data.Commands, "plan")
	}
	data.CanListPlugins = w.cwd != ""
	return data, changed
}

func (l *liveFeed) snapshotSince(known LiveVersions) (Live, <-chan struct{}) {
	l.mu.Lock()
	defer l.mu.Unlock()
	var activeTurn uint64
	turn := l.turn
	if l.running {
		activeTurn = turn.TurnID
	} else if turn.Outcome == "" && turn.ElapsedMS == nil {
		// The next user message can precede the running notification.
		turn = TurnStatus{}
	}
	// Copy only changed data while holding the feed lock. No buffer aliases
	// may escape: updates and the next turn reuse the same storage.
	var activity []Activity
	latest := l.latestActivityID
	if known.ActivityVersion == 0 || known.ActivityVersion != l.activityVersion {
		activity = slices.Clone(l.activity)
		if l.phase == "idle" {
			activity = slices.DeleteFunc(activity, unfinishedTool)
		}
	}
	if l.phase == "idle" && latest != "" && !slices.ContainsFunc(l.activity, func(step Activity) bool {
		return step.ID == latest && !unfinishedTool(step)
	}) {
		latest = ""
	}
	var thought string
	if known.ThoughtVersion == 0 || known.ThoughtVersion != l.thoughtVersion {
		thought = l.thought.String()
	}
	var plan []PlanStep
	if known.PlanVersion == 0 || known.PlanVersion != l.planVersion {
		plan = slices.Clone(l.plan)
	}
	reply := l.reply.Bytes()
	delta := known.Epoch != 0 && known.Epoch == l.epoch && known.Offset >= 0 && known.Offset <= len(reply) &&
		(known.Offset == len(reply) || utf8.RuneStart(reply[known.Offset]))
	if delta {
		reply = reply[known.Offset:]
	}
	return Live{
		Commands: append([]string{}, l.commands...), Goal: l.goal, Compaction: l.compaction, CommandStatus: l.commandStatus,
		TurnStatus: turn, ActiveTurn: activeTurn, Epoch: l.epoch, Version: l.version,
		Phase: l.phase, PromptMessageID: l.promptMessageID, ID: l.id, Text: string(reply), Append: delta, Options: l.options,
		Activity: activity, ActivityVersion: l.activityVersion, LatestActivityID: latest,
		Thought: thought, ThoughtVersion: l.thoughtVersion,
		Plan: plan, PlanVersion: l.planVersion,
		PlanMode: l.planMode, CanSetGoal: l.canSetGoal,
	}, l.changed
}

func unfinishedTool(step Activity) bool {
	return step.Status == "in_progress" || step.Status == "pending" || step.Status == "paused"
}

// Called before the listener starts. A resume can replay many historic
// running/idle pairs. Only preserve a still-running turn, with unknown start.
func (l *liveFeed) finishReplay() {
	l.commandStatus, l.statusPending = nil, false
	l.compaction = ""
	l.awaitingStart = time.Time{}
	l.turn = TurnStatus{}
	if l.running {
		l.turn.TurnID = 1
	} else {
		l.phase = "idle"
		l.promptMessageID = ""
		l.activity = nil
		l.activityVersion = 0
		l.latestActivityID = ""
		l.thought.Reset()
		l.thoughtVersion = 0
		l.thoughtBreak = false
		l.plan = nil
		l.planVersion = 0
	}
}

// Keep only the tool's public presentation fields for the current turn.
func (l *liveFeed) tool(id, title, status, kind string) {
	l.updateTool(id, title, status, kind, false)
}

func (l *liveFeed) updateTool(id, title, status, kind string, v1 bool) {
	if id == "" {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	// V1 has no foreground state notifications. V2 may already be thinking
	// about the next step when a previous tool's completion arrives.
	if v1 && l.running {
		l.phase = "working"
		if l.thought.Len() > 0 {
			l.thoughtBreak = true
		}
	}
	for i := range l.activity {
		if l.activity[i].ID == id {
			if title != "" {
				l.activity[i].Title = activityTitle(title)
			}
			if status != "" {
				l.activity[i].Status = status
			}
			if kind != "" {
				l.activity[i].Kind = kind
			}
			l.latestActivityID = id
			l.activityVersion = l.version + 1
			l.signal()
			return
		}
	}
	if title == "" {
		if !v1 {
			return
		}
		title = "工具"
	}
	if len(l.activity) >= 128 {
		l.activity = l.activity[1:]
	}
	l.activity = append(l.activity, Activity{ID: id, Title: activityTitle(title), Status: status, Kind: kind})
	l.latestActivityID = id
	l.activityVersion = l.version + 1
	l.signal()
}

// Keep public tool titles readable in the expanded log, including multi-line
// commands. Never substitute the tool's raw input or output.
func activityTitle(s string) string {
	const limit = 4096
	if len(s) <= limit {
		return s
	}
	r := []rune(s)
	if len(r) > limit {
		return string(r[:limit]) + "…"
	}
	return s
}

func (l *liveFeed) resetPreview(promptID string) {
	l.statusPending = false
	l.compaction = ""
	// Retain just the counter until running confirms the new turn.
	l.turn = TurnStatus{TurnID: l.turn.TurnID}
	l.promptMessageID = promptID
	l.epoch++
	l.activity = nil
	l.activityVersion = 0
	l.latestActivityID = ""
	l.thought.Reset()
	l.thoughtVersion = 0
	l.thoughtBreak = false
	l.plan = nil
	l.planVersion = 0
	l.id, l.phase, l.overflow = "", "working", false
	l.reply.Reset()
}

func (l *liveFeed) event(kind, state, id string, content json.RawMessage) {
	l.applyEvent(kind, state, id, content, "")
}

func (l *liveFeed) applyEvent(kind, state, id string, content json.RawMessage, stopReason string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	switch kind {
	case "user_message", "user_message_chunk":
		l.suggestion = nil
		if l.phase != "" && l.phase != "idle" {
			// Some adapters send running first. A later steer must not
			// change which prompt started the turn.
			if l.promptMessageID == "" && id != "" {
				l.promptMessageID = id
				l.markStatusPrompt(content)
				if !l.running {
					l.awaitingStart = time.Now()
				}
				l.signal()
			}
			return
		}
		l.resetPreview(id)
		l.markStatusPrompt(content)
		if id != "" {
			l.awaitingStart = time.Now()
		}
	case "state_update":
		l.awaitingStart = time.Time{}
		// codex-acp's foreground states also include idle and unknown.
		if state == "running" || state == "requires_action" {
			if l.running {
				return
			}
			if l.phase == "" || l.phase == "idle" {
				l.resetPreview("")
			}
			l.suggestion = nil
			l.turn.Start()
			l.running = true
			l.stopping = false
			l.inferredStop = false
		} else {
			outcome := "failed"
			if state == "idle" {
				switch stopReason {
				case "cancelled":
					outcome = "stopped"
				case "end_turn":
					outcome = "completed"
				case "":
					// Older adapters only signal idle.
					outcome = "completed"
					if l.stopping {
						l.inferredStop = true
						outcome = "stopped"
					}
				}
			}
			l.finish(outcome)
		}
	case "agent_thought", "agent_thought_chunk":
		// ACP merges summary and raw reasoning into this notification. Publish
		// only activity, never the undifferentiated reasoning payload.
		if l.phase == "thinking" || l.turn.Outcome != "" {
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
			if json.Unmarshal(content, &b) != nil || b.Type != "text" || b.Text == "" {
				return
			}
			blocks = append(blocks, b)
		} else if json.Unmarshal(content, &blocks) != nil {
			return
		} else {
			hasText := false
			for _, b := range blocks {
				if b.Type == "text" && b.Text != "" {
					hasText = true
					break
				}
			}
			if !hasText {
				return
			}
		}
		if l.statusPending {
			var text strings.Builder
			if kind == "agent_message_chunk" && l.commandStatus != nil && l.commandStatus.MessageID == id {
				text.WriteString(l.commandStatus.Text)
			}
			for _, b := range blocks {
				if b.Type == "text" && text.Len()+len(b.Text) <= 32<<10 {
					text.WriteString(b.Text)
				}
			}
			if text.Len() != 0 {
				l.commandStatus = &CommandStatus{MessageID: id, Text: text.String()}
				l.signal()
			}
			return
		}
		if l.id != id {
			// A single phone poll can cover several tool calls and the start
			// of the next reply. Record their order at the event source.
			for i := range l.activity {
				step := &l.activity[i]
				if step.BeforeMessageID == "" && (step.Status == "completed" || step.Status == "failed" || step.Status == "cancelled") {
					step.BeforeMessageID = id
					l.activityVersion = l.version + 1
				}
			}
		}
		if l.id != id || kind == "agent_message" {
			l.epoch++
			l.id, l.overflow = id, false
			l.reply.Reset()
		}
		// A late final snapshot can amend the text without restarting the turn.
		if l.turn.Outcome == "" {
			l.phase = "answering"
		}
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

// Caller holds mu. Idle snapshots filter unfinished tools.
func (l *liveFeed) finish(outcome string) {
	statusOnly := l.statusPending
	l.statusPending = false
	if l.running && l.goal != nil && l.goal.Status == "active" {
		l.goalActivity = time.Now()
	}
	if l.compaction == "in_progress" {
		l.compaction = "failed"
		if outcome == "stopped" {
			l.compaction = "cancelled"
		} else if outcome == "completed" {
			// A normal turn boundary alone isn't proof of compaction.
			l.compaction = ""
		}
	}
	if len(l.activity) != 0 && l.phase != "idle" {
		l.activityVersion = l.version + 1
	}
	l.phase = "idle"
	if l.running {
		l.running = false
		l.turn.Finish(outcome)
		if l.onCompletion != nil && !statusOnly {
			go l.onCompletion(Completion{Outcome: outcome, Reply: l.reply.String()})
		}
	}
}

// V1Feed uses the prompt request and its final response as turn boundaries.
// The adapter supplies only content and tool notifications between them.
type V1Feed struct{ liveFeed }

func (l *V1Feed) Wake() {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.phase == "" {
		l.phase = "idle"
	}
	l.signal()
}

func (l *V1Feed) Start(promptID string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.resetPreview(promptID)
	l.turn.Start()
	l.running = true
	l.signal()
}

func (l *V1Feed) Finish(outcome string) Completion {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.finish(outcome)
	l.signal()
	return Completion{Outcome: outcome, Reply: l.reply.String()}
}

func (l *V1Feed) Tool(id, title, status, kind string)              { l.updateTool(id, title, status, kind, true) }
func (l *V1Feed) Content(kind, id string, content json.RawMessage) { l.event(kind, "", id, content) }
func (l *V1Feed) Snapshot() (Live, <-chan struct{})                { return l.snapshotSince(LiveVersions{}) }
func (l *V1Feed) SnapshotSince(known LiveVersions) (Live, <-chan struct{}) {
	return l.snapshotSince(known)
}

func (l *V1Feed) Thought(kind string, content json.RawMessage) {
	var blocks []struct{ Type, Text string }
	if len(content) > 0 {
		if kind == "agent_thought_chunk" || content[0] == '{' {
			var b struct{ Type, Text string }
			if json.Unmarshal(content, &b) == nil && b.Type == "text" {
				blocks = append(blocks, b)
			}
		} else {
			_ = json.Unmarshal(content, &blocks)
		}
	}
	var chunk strings.Builder
	for _, b := range blocks {
		if b.Type == "text" {
			chunk.WriteString(b.Text)
		}
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.turn.Outcome != "" {
		return
	}
	changed := l.phase != "thinking"
	l.phase = "thinking"
	if text := chunk.String(); text != "" {
		if kind == "agent_thought" {
			l.thought.Reset()
			l.thoughtBreak = false
		} else if l.thoughtBreak && l.thought.Len() > 0 {
			existing := l.thought.Bytes()
			if existing[len(existing)-1] != '\n' && text[0] != '\n' {
				l.thought.WriteString("\n\n")
			}
			l.thoughtBreak = false
		}
		l.thought.WriteString(text)
		if l.thought.Len() > 16<<10 {
			trimmed := trimThought(l.thought.String(), 16<<10, 12<<10)
			l.thought.Reset()
			l.thought.WriteString(trimmed)
		}
		l.thoughtVersion = l.version + 1
		changed = true
	}
	if changed {
		l.signal()
	}
}

func (l *V1Feed) Plan(entries []PlanStep) {
	limit := len(entries)
	if limit > 64 {
		limit = 64
	}
	cleaned := make([]PlanStep, 0, limit)
	for _, entry := range entries {
		content := strings.TrimSpace(entry.Content)
		if content == "" {
			continue
		}
		cleaned = append(cleaned, PlanStep{Content: activityTitle(content), Status: entry.Status})
		if len(cleaned) >= 64 {
			break
		}
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.turn.Outcome != "" {
		return
	}
	l.plan = cleaned
	l.planVersion = l.version + 1
	l.signal()
}

func trimThought(s string, maxBytes, keepBytes int) string {
	if len(s) <= maxBytes {
		return s
	}
	start := len(s) - keepBytes
	if start < 0 {
		start = 0
	}
	for start < len(s) && !utf8.RuneStart(s[start]) {
		start++
	}
	if nl := strings.IndexByte(s[start:], '\n'); nl >= 0 && start+nl+1 < len(s) {
		start += nl + 1
	}
	return "…\n" + s[start:]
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
func (w *Writer) OnCompletion(callback func(Completion)) {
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
