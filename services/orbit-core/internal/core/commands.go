package core

import (
	"errors"
	"maps"
	"net/http"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf16"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

// Only intercept complete, known command tokens. Keep paths, skill mentions
// and commands provided by other integrations intact.
func slashCommand(text string) (string, string) {
	text, slash := strings.CutPrefix(strings.TrimSpace(text), "/")
	if !slash {
		return "", ""
	}
	text = strings.TrimSpace(text)
	name, arg := text, ""
	if i := strings.IndexFunc(text, unicode.IsSpace); i >= 0 {
		name, arg = text[:i], strings.TrimSpace(text[i:])
	}
	switch strings.ToLower(name) {
	case "goal", "compact", "plan", "btw", "review", "status":
		return strings.ToLower(name), arg
	}
	return "", ""
}

func (v *writeSession) validateCommand(id, text string, attachments bool) error {
	name, arg := slashCommand(text)
	if name == "" {
		return nil
	}
	if name == "btw" {
		return errors.New("请通过旁问面板发送，问题不会进入主对话")
	}
	client, ok := v.client.(liveWriter)
	if !ok {
		return errors.New("当前会话不支持此命令")
	}
	snapshot, _ := client.Snapshot()
	if !slices.Contains(snapshot.Commands, name) {
		return errors.New("当前会话暂未提供 /" + name + "，请检查电脑端版本或稍后重试")
	}
	if attachments && (name != "plan" || arg == "") {
		return errors.New("该命令不支持附件，请先移除附件")
	}
	agy := strings.HasPrefix(id, "agy-")
	switch name {
	case "plan":
		// Stripping /plan must not turn a quoted command into a new action.
		if (queuedMessage{Text: arg}).waitsForIdle() {
			return errors.New("请在 /plan 后直接输入要规划的任务")
		}
	case "goal":
		if arg == "" {
			return errors.New("请在 /goal 后填写目标")
		}
		if !agy && len(utf16.Encode([]rune(arg))) > 4000 {
			return errors.New("目标最多 4000 个字符")
		}
		if slices.Contains([]string{"pause", "resume", "clear"}, strings.ToLower(arg)) {
			if agy {
				return errors.New("当前助手不支持此目标操作，请直接告诉助手要停止目标")
			}
			return errors.New("请使用目标面板上的操作按钮")
		}
	case "compact":
		if !agy && arg != "" {
			return errors.New("Codex 的 /compact 不支持参数，请单独发送")
		}
	case "status":
		if arg != "" {
			return errors.New("请单独发送 /status")
		}
	}
	return nil
}

// Translate the plan prefix on the computer at dispatch, so the active
// turn and earlier queued prompts keep their settings. Store the resolved
// toggle before mutation: a retry must never flip an already applied mode.
func (s *Server) planSettings(id string, v *writeSession, m queuedMessage, arg string) (map[string]string, error) {
	key := acp.CollaborationMode
	if strings.HasPrefix(id, "agy-") {
		key = "mode"
	}
	settings := maps.Clone(m.Settings)
	if settings == nil {
		settings = make(map[string]string)
	}
	target := "plan"
	if arg == "" {
		if m.PlanTarget != "" {
			target = m.PlanTarget
		} else {
			current := v.promptSettings()[key]
			s.lockOutbox(id)
			defer s.writeMu.Unlock()
			if s.writers[id] != v {
				return nil, errWriterRetired
			}
			next := v.box
			if restored, ok := next.Restore[key]; ok {
				current = restored
			}
			if current == "plan" {
				target = "default"
			}
			index := slices.IndexFunc(next.Items, func(item queuedMessage) bool { return item.ID == m.ID })
			if index < 0 {
				return nil, errWriterRetired
			}
			next.Items = slices.Clone(next.Items)
			next.Items[index].PlanTarget = target
			if err := s.saveOutbox(id, v, next); err != nil {
				return nil, err
			}
		}
	}
	if target != "default" && target != "plan" {
		return nil, errors.New("invalid plan target")
	}
	settings[key] = target
	return settings, nil
}

// Goal controls operate on the existing Codex writer even during a model
// turn. Serialize just the RPC with prompt insertion and configuration.
func (s *Server) controlGoal(w http.ResponseWriter, r *http.Request) {
	var b struct{ Lease, Action string }
	if !body(w, r, &b) {
		return
	}
	id := r.PathValue("sid")
	s.lockOutbox(id)
	v := s.owned(w, r, b.Lease)
	if v == nil {
		s.writeMu.Unlock()
		return
	}
	client, ok := v.client.(interface {
		liveWriter
		ControlGoal(string) error
	})
	if !ok || !slices.Contains([]string{"pause", "resume", "clear"}, b.Action) {
		s.writeMu.Unlock()
		problem(w, 400, "当前会话不支持该目标操作")
		return
	}
	data, _ := client.Snapshot()
	if data.Goal == nil || !slices.Contains(data.GoalActions, b.Action) ||
		(b.Action == "pause" && data.Goal.Status != "active") ||
		(b.Action == "resume" && !slices.Contains([]string{"paused", "blocked", "limited"}, data.Goal.Status)) {
		s.writeMu.Unlock()
		problem(w, 409, "目标状态已变化，请刷新后重试")
		return
	}
	if v.operating || v.stopping || (b.Action == "resume" && (v.client.Busy() || len(v.box.Items) > 0 || len(v.box.Restore) > 0)) {
		s.writeMu.Unlock()
		problem(w, 409, "正在处理其他请求，请稍后重试")
		return
	}
	v.operating = true
	// A stalled control RPC must not cancel a running model turn.
	v.deliverySince = time.Now()
	s.writeMu.Unlock()
	err := client.ControlGoal(b.Action)
	s.lockOutbox(id)
	v.deliverySince = time.Time{}
	v.operating = false
	owner := s.owned(w, r, b.Lease)
	var protocol acp.ProtocolError
	if errors.As(err, &protocol) {
		// A bad response ID cannot safely be reused for the next prompt.
		s.stopWriter(id, v)
	} else {
		v.wakeDispatch()
	}
	s.writeMu.Unlock()
	if owner == nil {
		return
	}
	if err != nil {
		problem(w, 502, "电脑未确认目标操作，请核对目标状态")
		return
	}
	send(w, 200, true)
}
