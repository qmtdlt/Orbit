package core

import (
	"context"
	"errors"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

type sideProvider interface {
	liveWriter
	OpenSide(context.Context) (acp.SideChat, error)
}

type sideMessage struct {
	Role string `json:"role"`
	Text string `json:"text"`
}
type sideSnapshot struct {
	Messages  []sideMessage `json:"messages"`
	Running   bool          `json:"running"`
	RequestID string        `json:"requestId,omitempty"`
	Error     string        `json:"error,omitempty"`
}

// One private branch per live lease. Nothing from this conversation enters
// the main outbox, turn state, completion notifications or history cache.
// Fields are protected by Server.writeMu. All adapter I/O happens outside it.
type sideConversation struct {
	sideSnapshot
	chat   acp.SideChat
	cancel context.CancelFunc
}

func (c *sideConversation) close() {
	if c.cancel != nil {
		c.cancel()
		c.cancel = nil
	}
	c.chat = nil
	c.Running = false
}

func (v *writeSession) sideState() sideSnapshot {
	if v.side == nil {
		return sideSnapshot{Messages: []sideMessage{}}
	}
	out := v.side.sideSnapshot
	out.Messages = slices.Clone(out.Messages)
	return out
}

const sideHistoryLimit = 384 << 10

func (s *Server) sideChat(w http.ResponseWriter, r *http.Request) {
	var b struct{ Lease, Action, RequestID, Text string }
	if !readBody(w, r, &b, 256<<10) {
		return
	}
	id := r.PathValue("sid")
	s.writeMu.Lock()
	v := s.owned(w, r, b.Lease)
	if v == nil {
		s.writeMu.Unlock()
		return
	}
	fail := func(code int, message string) {
		s.writeMu.Unlock()
		problem(w, code, message)
	}
	side := v.side
	switch b.Action {
	case "read":
	case "clear", "cancel":
		if side == nil || b.RequestID == "" || b.RequestID != side.RequestID {
			fail(409, "旁问已更新，请刷新后重试")
			return
		}
		if b.Action == "clear" {
			side.close()
			v.side = nil
		} else if side.Running {
			side.close()
			side.Error = "已停止旁问"
		}
	case "ask":
		b.Text = strings.TrimSpace(b.Text)
		if b.Text == "" || len(b.Text) > maxChatTextBytes || !requestKey.MatchString(b.RequestID) {
			fail(400, "旁问内容为空、过长或缺少发送编号")
			return
		}
		if hash, ok := v.sideRequests[b.RequestID]; ok {
			if hash != digest(b.Text) || side == nil || side.RequestID != b.RequestID {
				fail(409, "这条旁问已处理，请查看最新内容")
				return
			}
			break
		}
		if side != nil && side.Running {
			fail(409, "请等上一条旁问结束或先停止它")
			return
		}
		provider, ok := v.client.(sideProvider)
		if !ok {
			fail(400, "当前助手不支持旁问")
			return
		}
		data, _ := provider.Snapshot()
		if !slices.Contains(data.Commands, "btw") {
			fail(400, "当前助手未提供会话分支，无法旁问")
			return
		}
		if side == nil {
			side = &sideConversation{}
			v.side = side
		}
		size := len(b.Text)
		for _, m := range side.Messages {
			size += len(m.Text)
		}
		if size > sideHistoryLimit || len(side.Messages) >= 64 {
			fail(409, "旁问较长，请清空旁问后再开始")
			return
		}
		if v.sideRequests == nil {
			v.sideRequests = make(map[string]string)
		}
		v.sideRequests[b.RequestID] = digest(b.Text)
		question := b.Text
		// After cancellation the old process is gone. Pass earlier questions
		// and replies as context to the replacement fork, never to the parent.
		if side.chat == nil && len(side.Messages) > 0 {
			var transcript strings.Builder
			transcript.WriteString("Prior side discussion, for context only:\n")
			for _, m := range side.Messages {
				transcript.WriteString(m.Role + ": " + m.Text + "\n")
			}
			question = transcript.String() + "\nNew question:\n" + question
		}
		side.Messages = append(side.Messages, sideMessage{Role: "user", Text: b.Text})
		side.RequestID, side.Running, side.Error = b.RequestID, true, ""
		var child context.Context
		if side.chat == nil {
			child, side.cancel = context.WithCancel(context.Background())
		}
		go s.runSide(id, v, side, b.RequestID, provider, child, side.chat, question)
	default:
		fail(400, "未知的旁问操作")
		return
	}
	out := v.sideState()
	s.writeMu.Unlock()
	send(w, 200, out)
}

func (s *Server) runSide(id string, v *writeSession, side *sideConversation, request string, provider sideProvider, ctx context.Context, chat acp.SideChat, text string) {
	current := func() bool {
		return s.writers[id] == v && v.side == side && side.RequestID == request && side.Running
	}
	// A stuck helper must not keep a disconnected device's lease forever.
	timer := time.AfterFunc(15*time.Minute, func() {
		s.writeMu.Lock()
		defer s.writeMu.Unlock()
		if current() {
			side.close()
			side.Error = "旁问超时，已停止"
		}
	})
	defer timer.Stop()
	var err error
	if chat == nil {
		chat, err = provider.OpenSide(ctx)
	}
	if err == nil {
		err = chat.Ask(text, func(reply string) {
			s.writeMu.Lock()
			defer s.writeMu.Unlock()
			if !current() {
				return
			}
			last := len(side.Messages) - 1
			if side.Messages[last].Role == "user" {
				side.Messages = append(side.Messages, sideMessage{Role: "assistant", Text: reply})
			} else {
				side.Messages[last].Text = reply
			}
		})
	}
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	if !current() {
		return
	}
	side.Running = false
	if err != nil {
		side.close()
		switch {
		case errors.Is(err, acp.ErrSideLimit):
			side.Error = "旁问回复过长，已停止"
		case chat == nil:
			side.Error = "无法创建旁问分支，请确认主对话已有记录且电脑端支持分支"
		default:
			side.Error = "旁问未完成，请检查电脑端助手后重试"
		}
	} else {
		side.chat = chat
	}
	v.lastSeen = time.Now()
	if v.releaseWhenIdle {
		v.wakeDispatch()
	}
}
