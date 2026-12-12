package core

import (
	"context"
	"net/http"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/usage"
)

func (s *Server) accountUsage(w http.ResponseWriter, r *http.Request) {
	if _, ok := s.authorized(w, r); !ok {
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 25*time.Second)
	defer cancel()
	if !waitForSlot(ctx, s.usageSlots, w) {
		return
	}
	defer func() { <-s.usageSlots }()
	var report usage.Report
	var err error
	switch r.PathValue("provider") {
	case "codex":
		report, err = usage.Codex(ctx)
	case "antigravity":
		agents, ok := s.archive.(*history.Agents)
		if !ok {
			problem(w, 404, "这台电脑未启用 Antigravity")
			return
		}
		report, err = usage.Antigravity(ctx, agents.AntigravityExecutable())
	default:
		problem(w, 404, "未知的服务")
		return
	}
	if _, ok := s.authorized(w, r); !ok {
		return
	}
	if err != nil {
		msg := "无法读取 Codex 用量。请检查电脑上的 Codex 登录和网络。"
		if r.PathValue("provider") == "antigravity" {
			msg = "无法读取 Antigravity 用量。请在电脑上检查 agy usage 是否可用，API 密钥登录不提供订阅额度。"
		}
		problem(w, 502, msg)
		return
	}
	send(w, 200, report)
}
