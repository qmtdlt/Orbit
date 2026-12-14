package core

import (
	"context"
	"errors"
	"net/http"
	"time"
	"unicode/utf8"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/codexapp"
)

type liveWriter interface {
	Snapshot() (acp.Live, <-chan struct{})
	Configure(id, value string) error
}

func (s *Server) stopTurn(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Lease string
		Turn  uint64
	}
	if !body(w, r, &b) {
		return
	}
	s.lockOutbox(r.PathValue("sid"))
	v := s.owned(w, r, b.Lease)
	if v == nil {
		s.writeMu.Unlock()
		return
	}
	client, ok := v.client.(interface {
		CancelTurn(context.Context, uint64) error
	})
	if !ok || b.Turn == 0 {
		s.writeMu.Unlock()
		problem(w, 400, "当前回复不支持停止")
		return
	}
	if v.stopping {
		s.writeMu.Unlock()
		problem(w, 409, "正在停止当前回复")
		return
	}
	// Keep the next queued prompt from starting between the turn check and cancellation.
	v.stopping = true
	s.writeMu.Unlock()
	ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
	defer cancel()
	err := client.CancelTurn(ctx, b.Turn)
	s.writeMu.Lock()
	v.stopping = false
	s.writeMu.Unlock()
	if err != nil {
		problem(w, 502, "电脑尚未确认停止回复")
		return
	}
	send(w, 200, true)
}

// Wait for a writer notification. Recheck authorization and ownership after
// every wait, before returning any buffered text to the open connection.
func (s *Server) live(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Lease string
		After uint64
		acp.LiveVersions
	}
	if !body(w, r, &b) {
		return
	}
	timeout := time.NewTimer(20 * time.Second)
	defer timeout.Stop()
	wait := true
	for {
		s.writeMu.Lock()
		v := s.owned(w, r, b.Lease)
		if v == nil {
			s.writeMu.Unlock()
			return
		}
		client, ok := v.client.(liveWriter)
		if !ok {
			s.writeMu.Unlock()
			problem(w, 501, "适配器未提供实时输出")
			return
		}
		var data acp.Live
		var changed <-chan struct{}
		if delta, ok := client.(interface {
			SnapshotSince(acp.LiveVersions) (acp.Live, <-chan struct{})
		}); ok {
			data, changed = delta.SnapshotSince(b.LiveVersions)
		} else {
			data, changed = client.Snapshot()
		}
		s.writeMu.Unlock()
		if b.After == 0 || data.Version != b.After || !wait {
			if b.ActivityVersion != 0 && b.ActivityVersion == data.ActivityVersion {
				data.Activity = nil
			}
			if b.ThoughtVersion != 0 && b.ThoughtVersion == data.ThoughtVersion {
				data.Thought = ""
			}
			if b.PlanVersion != 0 && b.PlanVersion == data.PlanVersion {
				data.Plan = nil
			}
			if !data.Append && b.Epoch != 0 && b.Epoch == data.Epoch && b.Offset >= 0 && b.Offset <= len(data.Text) && (b.Offset == len(data.Text) || utf8.RuneStart(data.Text[b.Offset])) {
				data.Append = true
				data.Text = data.Text[b.Offset:]
			}
			send(w, 200, data)
			return
		}
		select {
		case <-r.Context().Done():
			return
		case <-timeout.C:
			wait = false
		case <-v.stop:
		case <-changed:
		}
	}
}

func (s *Server) configure(w http.ResponseWriter, r *http.Request) {
	var b struct{ Lease, ConfigID, Value string }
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
	if v.operating || v.stopping || v.client.Busy() || len(v.box.Items) > 0 {
		s.writeMu.Unlock()
		problem(w, 409, "请等当前回复完成再调整")
		return
	}
	client, ok := v.client.(liveWriter)
	if !ok {
		s.writeMu.Unlock()
		problem(w, 501, "适配器未提供会话设置")
		return
	}
	snapshot, _ := client.Snapshot()
	_, valid := optionValue(snapshot, b.ConfigID, b.Value)
	if !valid {
		s.writeMu.Unlock()
		problem(w, 400, "当前模型不支持这个选项")
		return
	}
	v.operating = true
	restore := v.box.Restore
	s.writeMu.Unlock()
	timer := time.AfterFunc(45*time.Second, v.cancel)
	var err error
	if len(restore) != 0 {
		err = s.recoverBeforeConfig(id, v, restore)
		// A rollback can change the available options.
		if err == nil {
			snapshot, _ = client.Snapshot()
			if _, valid := optionValue(snapshot, b.ConfigID, b.Value); !valid {
				err = errors.New("option no longer available")
			}
		}
	}
	if err == nil {
		_, err = configureChecked(client, b.ConfigID, b.Value)
	}
	timer.Stop()
	s.lockOutbox(id)
	var saveErr error
	if err == nil && (b.ConfigID == "model" || b.ConfigID == "reasoning_effort" || b.ConfigID == "fast-mode") {
		saveErr = s.rememberSessionSettings(id, v)
	}
	v.operating = false
	var protocol acp.ProtocolError
	if errors.As(err, &protocol) {
		s.stopWriter(r.PathValue("sid"), v)
	}
	s.writeMu.Unlock()
	if err != nil {
		problem(w, 502, "电脑未确认设置，请刷新后重试")
		return
	}
	if saveErr != nil {
		problem(w, 500, "会话设置已调整，但未能保存，请刷新后重试")
		return
	}
	send(w, 200, true)
}

// An RPC acknowledgement alone does not guarantee the adapter applied the
// value. Never let a rejected option become a client's new-chat default.
func configureChecked(client liveWriter, id, value string) (acp.Live, error) {
	if err := client.Configure(id, value); err != nil {
		return acp.Live{}, err
	}
	snapshot, _ := client.Snapshot()
	if current, ok := optionValue(snapshot, id, value); !ok || current != value {
		return snapshot, errors.New("session setting not confirmed")
	}
	return snapshot, nil
}

func optionValue(snapshot acp.Live, id, value string) (string, bool) {
	if id == acp.CollaborationMode && snapshot.PlanMode != nil && (value == "default" || value == "plan") {
		if *snapshot.PlanMode {
			return "plan", true
		}
		return "default", true
	}
	for _, o := range snapshot.Options {
		if o.ID != id {
			continue
		}
		for _, c := range o.Choices {
			if c.Value == value {
				return o.Current, true
			}
		}
	}
	return "", false
}

func (s *Server) plugins(w http.ResponseWriter, r *http.Request) {
	var b struct{ Lease string }
	if !body(w, r, &b) {
		return
	}
	s.writeMu.Lock()
	v := s.owned(w, r, b.Lease)
	if v == nil {
		s.writeMu.Unlock()
		return
	}
	client, ok := v.client.(interface {
		PluginContext() (string, []acp.Command)
	})
	s.writeMu.Unlock()
	if !ok {
		problem(w, 400, "当前会话无法选择 Codex 插件")
		return
	}
	cwd, skills := client.PluginContext()
	ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
	defer cancel()
	if !waitForSlot(ctx, s.usageSlots, w) {
		return
	}
	defer func() { <-s.usageSlots }()
	plugins, err := codexapp.InstalledPlugins(ctx, cwd)
	s.writeMu.Lock()
	owner := s.owned(w, r, b.Lease)
	s.writeMu.Unlock()
	if owner == nil {
		return
	}
	if err != nil && len(skills) == 0 {
		problem(w, 502, "无法读取已启用的插件，请检查电脑上的 Codex 后重试。")
		return
	}
	send(w, 200, map[string]any{"plugins": plugins, "skills": skills, "pluginsUnavailable": err != nil})
}

// Older clients cannot display a blocked operation. Keep their previous
// cancellation behavior until the lease owner advertises approval controls.
func enablePermissionUI(r *http.Request, v *writeSession) {
	if r.Header.Get("X-Orbit-Permissions") == "1" {
		if client, ok := v.client.(interface{ EnablePermissionUI() }); ok {
			client.EnablePermissionUI()
		}
	}
}

type permissionWriter interface {
	PendingPermissions() []acp.Permission
	ClaimPermission(id, option string) (func() error, error)
}

func (s *Server) permissionDecision(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Lease, ID string
		OptionID  *string
	}
	if !body(w, r, &b) {
		return
	}
	if b.ID == "" || b.OptionID == nil {
		problem(w, 400, "缺少批准请求或选项")
		return
	}
	s.writeMu.Lock()
	v := s.owned(w, r, b.Lease)
	if v == nil {
		s.writeMu.Unlock()
		return
	}
	client, ok := v.client.(permissionWriter)
	if !ok {
		s.writeMu.Unlock()
		problem(w, 400, "当前会话不支持批准操作")
		return
	}
	reply, err := client.ClaimPermission(b.ID, *b.OptionID)
	if err == nil {
		v.pendingWrites++
		if v.delivering != "" {
			v.deliverySince = time.Now()
		}
	}
	s.writeMu.Unlock()
	if err == nil {
		err = reply()
		s.finishPendingWrite(v)
	}
	if errors.Is(err, acp.ErrPermissionExpired) {
		problem(w, 409, "这项请求或选项已失效")
		return
	}
	if err != nil {
		problem(w, 502, "未能向电脑发送决定")
		return
	}
	send(w, 200, true)
}
