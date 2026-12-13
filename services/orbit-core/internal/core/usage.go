package core

import (
	"context"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/usage"
)

// EnableAPIUsage is called before serving. Never reuse the speech key for reporting.
func (s *Server) EnableAPIUsage(key string) {
	s.usageKey = strings.TrimSpace(key)
}

func (s *Server) accountUsage(w http.ResponseWriter, r *http.Request) {
	initial, ok := s.authorized(w, r)
	if !ok {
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
	case "openai":
		if !s.canManageUsage(initial) {
			problem(w, 403, "查看组织用量需要有提问权限的管理设备或工作空间所有者。")
			return
		}
		if s.usageKey == "" {
			problem(w, 503, "这台电脑尚未配置 OpenAI 用量只读密钥。")
			return
		}
		report = usage.OpenAI(ctx, s.usageKey)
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
	d, ok := s.authorized(w, r)
	if !ok {
		return
	}
	if report.API != nil && (d.ID != initial.ID || d.Grant != initial.Grant || !s.canManageUsage(d)) {
		problem(w, 403, "设备授权已变化，请刷新。")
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
	if resets := report.Resets; resets != nil {
		resets.CanReset = s.canManageUsage(d)
		for i, credit := range resets.Credits {
			if !resets.CanReset || !credit.Available(report.UpdatedAt) {
				resets.Credits[i].ID = ""
			}
		}
	}
	send(w, 200, report)
}

func (s *Server) canManageUsage(d Device) bool {
	s.p.mu.Lock()
	defer s.p.mu.Unlock()
	return d.ID != "" && d.CanPrompt && d.WorkspaceKey == "" &&
		(d.CanManage || s.p.space.trust.Owner == d.ID)
}

func (s *Server) resetCodexUsage(w http.ResponseWriter, r *http.Request) {
	d, ok := s.authorized(w, r)
	if !ok {
		return
	}
	if !s.canManageUsage(d) {
		problem(w, 403, "仅允许有提问权限的管理设备或工作空间所有者重置用量。")
		return
	}
	var b struct {
		Confirmed      bool   `json:"confirmed"`
		AvailableCount int    `json:"availableCount"`
		CreditID       string `json:"creditId"`
		IdempotencyKey string `json:"idempotencyKey"`
	}
	if !body(w, r, &b) {
		return
	}
	if !b.Confirmed || b.AvailableCount < 1 || strings.TrimSpace(b.CreditID) == "" ||
		strings.TrimSpace(b.IdempotencyKey) == "" || len(b.IdempotencyKey) > 128 {
		problem(w, 400, "请先选择并确认要使用的重置机会。")
		return
	}
	// Do not queue a second redemption while a previous one is unresolved.
	if !s.resetMu.TryLock() {
		problem(w, 409, "已有重置请求正在处理，请稍后刷新额度。")
		return
	}
	defer s.resetMu.Unlock()
	ctx, cancel := context.WithTimeout(r.Context(), 50*time.Second)
	defer cancel()
	report, err := usage.Codex(ctx)
	if err != nil {
		problem(w, 503, "无法核对重置次数，未提交重置。")
		return
	}
	resets := report.Resets
	if resets == nil || resets.AvailableCount != b.AvailableCount ||
		!slices.ContainsFunc(resets.Credits, func(c usage.Reset) bool {
			return c.ID == b.CreditID && c.Available(time.Now().Unix())
		}) {
		problem(w, 409, "所选重置机会已不可用或次数有变化，请刷新后重新确认。")
		return
	}
	fresh, ok := s.authorized(w, r)
	if !ok {
		return
	}
	if fresh.ID != d.ID || fresh.Grant != d.Grant || !s.canManageUsage(fresh) {
		problem(w, 403, "设备授权已变化，未提交重置。")
		return
	}
	outcome, err := usage.ConsumeCodexReset(ctx, b.CreditID, b.IdempotencyKey)
	if err != nil {
		problem(w, 502, "无法确认重置结果，请刷新额度和可用次数，勿重复提交。")
		return
	}
	send(w, 200, map[string]string{"outcome": outcome})
}
