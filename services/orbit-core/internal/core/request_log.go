package core

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type requestResult struct {
	http.ResponseWriter
	status int
	reason string
}

func (v *requestResult) Unwrap() http.ResponseWriter { return v.ResponseWriter }

func (v *requestResult) WriteHeader(code int) {
	v.status = code
	v.ResponseWriter.WriteHeader(code)
}

func requestLog(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		result := &requestResult{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(result, r)
		elapsed := time.Since(start)
		if err := r.Context().Err(); err != nil {
			result.reason = err.Error()
		}
		// Successful live polls can arrive for every text fragment. Log stalls
		// and failures, but skip normal long-poll heartbeats.
		poll := r.Pattern == "POST /v1/sessions/{sid}/live" || r.Pattern == "POST /v1/sessions/{sid}/side"
		if (poll || r.Pattern == "POST /v1/sessions/{sid}/video") && result.status == 200 && result.reason == "" && elapsed < 21*time.Second {
			return
		}
		if result.status >= 400 && result.reason == "" {
			result.reason = http.StatusText(result.status)
		}
		log.Printf("request method=%s route=%q status=%d duration_ms=%d reason=%q", r.Method, r.Pattern, result.status, elapsed.Milliseconds(), result.reason)
	})
}

func waitForSlot(ctx context.Context, slots chan struct{}, w http.ResponseWriter) bool {
	deadline := time.NewTimer(2 * time.Second)
	defer deadline.Stop()
	select {
	case slots <- struct{}{}:
		return true
	case <-ctx.Done():
	case <-deadline.C:
	}
	if result, ok := w.(*requestResult); ok {
		result.reason = "queue_timeout"
	}
	send(w, http.StatusServiceUnavailable, map[string]string{"code": "core_busy", "error": "电脑正在处理其他请求，请稍后重试"})
	return false
}

func archiveProblem(w http.ResponseWriter, ctx context.Context, stage string, err error, message string) {
	if errors.Is(err, history.ErrMissingSession) {
		sessionUnlisted(w)
		return
	}
	if errors.Is(err, acp.ErrSessionUnavailable) {
		send(w, http.StatusNotFound, map[string]string{"code": "session_missing", "error": "该会话已移除或归档"})
		return
	}
	if errors.Is(err, history.ErrHistoryLimit) || ((stage == "history_read" || stage == "history_sync") && errors.Is(err, acp.ErrFrameTooLarge)) {
		if result, ok := w.(*requestResult); ok {
			result.reason = stage + ": history_limit"
		}
		send(w, http.StatusRequestEntityTooLarge, map[string]string{"code": "history_limit", "error": "对话历史超出读取上限，请在电脑端查看完整记录"})
		return
	}
	if result, ok := w.(*requestResult); ok {
		result.reason = stage
		var rpc acp.RPCError
		var protocol acp.ProtocolError
		switch {
		case ctx.Err() != nil:
			result.reason += ": " + ctx.Err().Error()
		case errors.As(err, &rpc):
			result.reason += ": " + rpc.Error()
		case errors.As(err, &protocol):
			result.reason += ": " + protocol.Error()
		case err != nil:
			// Adapter errors can embed paths and chat content.
			result.reason += fmt.Sprintf(": %T", err)
		}
	}
	send(w, http.StatusBadGateway, map[string]string{"code": stage, "error": message})
}

func sessionUnlisted(w http.ResponseWriter) {
	send(w, http.StatusNotFound, map[string]string{"code": "session_unlisted", "error": "电脑的会话列表中暂时找不到该会话"})
}
