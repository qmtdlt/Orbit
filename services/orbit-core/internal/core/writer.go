package core

import (
	"context"
	"errors"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

const writerIdle = 5 * time.Minute

var requestKey = regexp.MustCompile("^[a-zA-Z0-9_-]{16,80}$")

type writeSession struct {
	side                *sideConversation
	sideRequests        map[string]string
	box                 outbox
	savedSettings       sessionSettings
	boxRevision         uint64
	held                int // recovered prefix, paused until explicit retry of its head
	delivering          string
	deliverySince       time.Time
	owner, lease        string
	client              history.Writer
	cancel              context.CancelFunc
	stop, closed, wake  chan struct{}
	lastSeen, until     time.Time
	operating, stopping bool
	pendingWrites       int
	releaseWhenIdle     bool
	lastKey             string
}
type writerStatus struct {
	Permissions         []acp.Permission      `json:"permissions,omitempty"`
	Suggestion          *acp.PromptSuggestion `json:"suggestion,omitempty"`
	SerialDelivery      bool                  `json:"serialDelivery,omitempty"`
	OutboxVersion       string                `json:"outboxVersion,omitempty"`
	Outbox              []queuedMessage       `json:"outbox,omitempty"`
	Receipts            map[string]string     `json:"receipts"`
	Delivering          string                `json:"delivering,omitempty"`
	DeliveringMessageID string                `json:"deliveringMessageId,omitempty"`
	State               string                `json:"state"`
	Lease               string                `json:"lease,omitempty"`
}

func (s *Server) promptPermission(w http.ResponseWriter, r *http.Request) {
	var b struct {
		ID    string
		Allow *bool
	}
	if !body(w, r, &b) {
		return
	}
	if b.Allow == nil {
		problem(w, 400, "缺少权限设置")
		return
	}
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	if err := s.p.allowPrompt(b.ID, *b.Allow); err != nil {
		problem(w, 409, "权限更新失败")
		return
	}
	if !*b.Allow {
		s.dropDeviceWriters(b.ID)
	}
	send(w, 200, true)
}

// Called under writeMu so a revoked device cannot race a new admission.
func (s *Server) dropDeviceWriters(owner string) {
	for id, v := range s.writers {
		if v.owner == owner {
			s.stopWriter(id, v)
		}
	}
}
func (s *Server) stopWriter(id string, v *writeSession) {
	if s.writers[id] != v {
		return
	}
	delete(s.writers, id)
	if v.side != nil {
		v.side.close()
	}
	close(v.stop)
	if v.operating || v.stopping {
		v.cancel()
	}
}
func (s *Server) writerState(id string, d Device) writerStatus {
	return s.writerStateSince(id, d, "")
}

func (s *Server) writerStateSince(id string, d Device, known string) writerStatus {
	// During a save readers may still use the last committed snapshot.
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	if !d.CanPrompt {
		return writerStatus{State: "readOnly"}
	}
	v := s.writers[id]
	if v == nil {
		return writerStatus{State: "available"}
	}
	if v.owner != d.ID {
		return writerStatus{State: "occupied"}
	}
	v.lastSeen = time.Now()
	if v.client == nil {
		return writerStatus{State: "opening"}
	}
	state := "ready"
	if v.operating || v.stopping || v.client.Busy() || len(v.box.Items) > 0 {
		state = "busy"
	}
	// A new lease always needs a full snapshot, even if its revision resets.
	version := v.lease + "." + strconv.FormatUint(v.boxRevision, 10)
	var items []queuedMessage
	var receipts map[string]string
	if known != version {
		items = append([]queuedMessage(nil), v.box.Items...)
		receipts = make(map[string]string, len(v.box.Receipts))
		for _, receipt := range v.box.Receipts {
			receipts[receipt.ID] = receipt.MessageID
		}
	}
	var deliveringID string
	if source, ok := v.client.(interface{ InFlightMessageID() string }); ok && v.delivering != "" {
		deliveringID = source.InFlightMessageID()
	}
	var suggestion *acp.PromptSuggestion
	if source, ok := v.client.(interface{ Suggestion() *acp.PromptSuggestion }); ok && state == "ready" {
		suggestion = source.Suggestion()
	}
	var requests []acp.Permission
	if source, ok := v.client.(permissionWriter); ok {
		requests = source.PendingPermissions()
	}
	return writerStatus{Permissions: requests, Suggestion: suggestion, SerialDelivery: strings.HasPrefix(id, "agy-"), DeliveringMessageID: deliveringID, State: state, Lease: v.lease, OutboxVersion: version, Outbox: items, Delivering: v.delivering, Receipts: receipts}
}
func (s *Server) authorized(w http.ResponseWriter, r *http.Request) (Device, bool) {
	cookie, err := r.Cookie(cookieName)
	if err == nil {
		d, ok := s.p.device(cookie.Value)
		if ok {
			if d.CanPrompt {
				return d, true
			}
			problem(w, 403, "请先在电脑设备管理页允许这台设备提问")
			return Device{}, false
		}
	}
	problem(w, 401, "请重新配对这台设备")
	return Device{}, false
}
func (s *Server) takeover(w http.ResponseWriter, r *http.Request) {
	var b struct{}
	if !body(w, r, &b) {
		return
	}
	id := r.PathValue("sid")
	s.lockOutbox(id)
	d, ok := s.authorized(w, r)
	if !ok {
		s.writeMu.Unlock()
		return
	}
	if s.archiving[id] {
		s.writeMu.Unlock()
		problem(w, 409, "这个对话正在归档")
		return
	}
	if v := s.writers[id]; v != nil {
		s.writeMu.Unlock()
		if v.owner != d.ID {
			send(w, http.StatusConflict, map[string]string{"code": "session_occupied", "error": "另一台设备正在使用这个对话"})
			return
		}
		send(w, 200, s.writerState(id, d))
		return
	}
	box, err := s.readOutboxLocked(id, d)
	fresh, allowed := s.authorized(w, r)
	if !allowed {
		s.writeMu.Unlock()
		return
	}
	if fresh.ID != d.ID || fresh.Grant != d.Grant || s.archiving[id] {
		s.writeMu.Unlock()
		problem(w, 409, "对话或授权已变化，请稍后重试")
		return
	}
	if err != nil {
		s.writeMu.Unlock()
		problem(w, 500, "无法读取此会话的待发送消息")
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	v := &writeSession{box: box, owner: d.ID, lease: secret(18), cancel: cancel, stop: make(chan struct{}), closed: make(chan struct{}), wake: make(chan struct{}, 1), lastSeen: time.Now(), until: d.Until, operating: true}
	v.holdRecovered()
	s.writers[id] = v
	s.writeMu.Unlock()

	timer := time.AfterFunc(75*time.Second, cancel)
	stopDisconnect := context.AfterFunc(r.Context(), cancel)
	client, err := s.archive.OpenWriter(ctx, id)
	if live, ok := client.(liveWriter); err == nil && ok && ctx.Err() == nil && !client.Busy() {
		// The writer is reserved but not yet visible to live/config/dispatch.
		// Never use the acquiring client's new-chat defaults here.
		v.savedSettings, err = s.resumeSessionSettings(id, live)
	}
	connected := stopDisconnect()
	timer.Stop()
	s.writeMu.Lock()
	v.operating = false
	if err != nil || !connected || r.Context().Err() != nil || ctx.Err() != nil || s.writers[id] != v || time.Now().After(v.until) {
		s.stopWriter(id, v)
		s.writeMu.Unlock()
		if client != nil {
			client.Close()
		}
		cancel()
		close(v.closed)
		switch {
		case errors.Is(err, acp.ErrActiveWriter):
			send(w, http.StatusConflict, map[string]string{"code": "thread_active_writer", "error": "电脑上的其他应用正在使用这个对话，请稍后再试"})
		case errors.Is(err, history.ErrMissingSession):
			sessionUnlisted(w)
		default:
			problem(w, 502, "无法连接这个对话，请检查权限和电脑上的代理程序")
		}
		return
	}
	v.client = client
	enablePermissionUI(r, v)
	s.attachNotifications(id, v)
	s.writeMu.Unlock()
	go s.watchWriter(id, v)
	send(w, 200, s.writerState(id, d))
}

// Called with writeMu held. ACP v2 acknowledges insertion, whereas v1 waits
// for the whole answer. Never count time spent waiting for the user's approval.
func (v *writeSession) deliveryExpired(now time.Time) bool {
	if p, ok := v.client.(permissionWriter); ok && len(p.PendingPermissions()) > 0 {
		if !v.deliverySince.IsZero() {
			v.deliverySince = now
		}
		return false
	}
	// The adapter can echo a command and then stall before announcing a
	// turn. Its receipt may already have cleared delivering and deliverySince.
	if source, ok := v.client.(interface{ AwaitingStartSince() time.Time }); ok && !v.stopping {
		if t := source.AwaitingStartSince(); !t.IsZero() {
			return now.Sub(t) >= 75*time.Second
		}
	}
	if v.deliverySince.IsZero() {
		return false
	}
	if source, ok := v.client.(interface{ LastActivity() time.Time }); ok {
		return now.Sub(v.deliverySince) >= 15*time.Minute && now.Sub(source.LastActivity()) >= 15*time.Minute
	}
	// Codex may hold a steer until the active turn releases its insertion
	// slot. Silence during a running tool is not a missing acknowledgement.
	if v.client.Busy() || v.stopping {
		v.deliverySince = now
		return false
	}
	return now.Sub(v.deliverySince) >= 75*time.Second
}

func (v *writeSession) wakeDispatch() {
	if v.wake == nil {
		return
	}
	select {
	case v.wake <- struct{}{}:
	default:
	}
}

// Called under writeMu. Automatic cleanup can leave a failed queue on disk
// for its owner to retry. Manual release still requires an empty queue.
func (v *writeSession) canRelease(automatic bool) bool {
	if v.side != nil && v.side.Running {
		return false
	}
	if v.client == nil || v.operating || v.stopping || v.delivering != "" || v.pendingWrites != 0 {
		return false
	}
	if len(v.box.Items) > 0 && (!automatic || !v.box.Items[0].Failed) {
		return false
	}
	if p, ok := v.client.(permissionWriter); ok && len(p.PendingPermissions()) > 0 {
		return false
	}
	if source, ok := v.client.(interface{ GoalContinuing() bool }); automatic && ok && source.GoalContinuing() {
		return false
	}
	return !v.client.Busy()
}

// Uploads and permission replies may overlap an active turn. Keep the
// writer alive until they finish without blocking dispatch of other work.
func (s *Server) finishPendingWrite(v *writeSession) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	v.pendingWrites--
	if v.releaseWhenIdle {
		v.wakeDispatch()
	}
}

func (s *Server) watchWriter(id string, v *writeSession) {
	dispatchTick := time.NewTicker(250 * time.Millisecond)
	defer dispatchTick.Stop()
	ticker := time.NewTicker(10 * time.Second)
	defer ticker.Stop()
	defer close(v.closed)
	defer v.cancel()
	defer v.client.Close()
	for {
		select {
		case <-v.stop:
			return
		case <-v.client.Done():
			s.lockOutbox(id)
			if s.writers[id] == v && v.delivering != "" {
				s.failDelivery(id, v, v.delivering, false)
			}
			s.stopWriter(id, v)
			s.writeMu.Unlock()
			return
		case <-v.wake:
			s.dispatch(id, v)
		case <-dispatchTick.C:
			s.dispatch(id, v)
		case now := <-ticker.C:
			s.lockOutbox(id)
			if s.writers[id] != v {
				s.writeMu.Unlock()
				return
			}
			if v.deliveryExpired(now) {
				if v.delivering != "" {
					s.failDelivery(id, v, v.delivering, false)
				}
				s.stopWriter(id, v)
			} else if now.After(v.until) || (now.Sub(v.lastSeen) > writerIdle && v.canRelease(true)) {
				s.stopWriter(id, v)
			}
			s.writeMu.Unlock()
		}
	}
}

// Lock held by caller. A lease distinguishes delayed requests from a previous takeover.
func (s *Server) owned(w http.ResponseWriter, r *http.Request, lease string) *writeSession {
	d, ok := s.authorized(w, r)
	if !ok {
		return nil
	}
	v := s.writers[r.PathValue("sid")]
	if v == nil || v.owner != d.ID || v.client == nil || v.lease != lease {
		problem(w, 409, "对话状态已变化，请稍后重试")
		return nil
	}
	enablePermissionUI(r, v)
	v.lastSeen = time.Now()
	return v
}
func (s *Server) release(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Lease    string
		WhenIdle bool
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
	if !v.canRelease(b.WhenIdle) {
		if b.WhenIdle {
			// Keep the lease valid for live updates, approvals and queued work.
			// Polling may refresh lastSeen but must not undo a pending close.
			v.releaseWhenIdle = true
			s.writeMu.Unlock()
			send(w, 200, true)
			return
		}
		s.writeMu.Unlock()
		problem(w, 409, "对话仍在处理中，请稍后重试")
		return
	}
	s.stopWriter(r.PathValue("sid"), v)
	s.writeMu.Unlock()
	<-v.closed
	send(w, 200, true)
}
func (s *Server) prompt(w http.ResponseWriter, r *http.Request) {
	// A close can arrive while a large attachment is still uploading. Pin
	// only this device's writer and validate the lease after decoding.
	id := r.PathValue("sid")
	s.writeMu.Lock()
	d, ok := s.authorized(w, r)
	if !ok {
		s.writeMu.Unlock()
		return
	}
	pinned := s.writers[id]
	if pinned != nil && pinned.owner == d.ID && pinned.client != nil {
		pinned.pendingWrites++
		defer s.finishPendingWrite(pinned)
	} else {
		pinned = nil
	}
	s.writeMu.Unlock()
	// Only grant the longer body deadline to authorized uploads. The regular
	// 15s server deadline still applies to headers and small requests.
	if r.ContentLength < 0 || r.ContentLength > 64<<10 {
		_ = http.NewResponseController(w).SetReadDeadline(time.Now().Add(90 * time.Second))
	}
	var b submission
	if !readBody(w, r, &b, 28<<20) {
		return
	}
	if (strings.TrimSpace(b.Text) == "" && b.Image == nil && len(b.Images) == 0 && len(b.Files) == 0) || len(b.Text) > maxChatTextBytes || !requestKey.MatchString(b.RequestID) {
		problem(w, 400, "问题为空、过长或缺少发送编号")
		return
	}
	if len(b.Settings) != 0 && b.Mode != "queue" {
		problem(w, 400, "带会话设置的消息需要排队发送")
		return
	}
	if name, _ := slashCommand(b.Text); pinned != nil && pinned.lease == b.Lease && (name == "goal" || name == "compact" || name == "review" || name == "status") {
		if source, ok := pinned.client.(interface{ WaitForCommands(context.Context) }); ok {
			ctx, cancel := context.WithTimeout(r.Context(), 1500*time.Millisecond)
			source.WaitForCommands(ctx)
			cancel()
		}
	}
	if b.Mode != "" {
		s.enqueue(w, r, b)
		return
	}
	if b.Image != nil || len(b.Images) != 0 || len(b.Files) != 0 {
		problem(w, 400, "发送附件需要指定发送方式")
		return
	}
	s.lockOutbox(r.PathValue("sid"))
	v := s.owned(w, r, b.Lease)
	if v == nil {
		s.writeMu.Unlock()
		return
	}
	// Legacy text submissions keep their synchronous HTTP response, but
	// share the durable queue's retry identity, in-flight marker and receipts.
	m := queuedMessage{ID: b.RequestID, Mode: "queue", Text: b.Text, Attempting: true}
	hash := m.hash()
	if status, reply := v.enqueueResult(m.ID, hash); status != 0 {
		s.writeMu.Unlock()
		if status == 202 {
			problem(w, 409, "这条消息已在队列中，请先核对投递状态")
		} else {
			send(w, status, reply)
		}
		return
	}
	if v.operating || v.stopping || v.client.Busy() || len(v.box.Items) > 0 {
		s.writeMu.Unlock()
		problem(w, 409, "当前正在回复，请稍后重试")
		return
	}
	if err := v.validateCommand(id, m.Text, false); err != nil {
		s.writeMu.Unlock()
		problem(w, 400, err.Error())
		return
	}
	next := v.box
	next.Items = []queuedMessage{m}
	if err := s.saveOutbox(id, v, next); err != nil {
		s.writeMu.Unlock()
		problem(w, 507, "无法确认待发送消息，请核对队列")
		return
	}
	v.operating = true
	v.delivering, v.deliverySince = m.ID, time.Now()
	s.writeMu.Unlock()
	s.deliver(id, v, m)
	s.writeMu.Lock()
	status, reply := v.enqueueResult(m.ID, hash)
	s.writeMu.Unlock()
	if status != 200 {
		problem(w, 502, "发送结果待确认，请核对对话后再重试这条消息")
		return
	}
	send(w, 200, reply)
}

func formatSessionTitle(text string) string {
	title := []rune(strings.Join(strings.Fields(text), " "))
	if len(title) > 48 {
		title = title[:48]
	}
	return string(title)
}

func (s *Server) recordAttempt(id, text string) {
	for _, c := range s.creates {
		if c.row.ID == id && !c.sent {
			c.attempted = true
			if title := formatSessionTitle(text); title != "" {
				c.row.Title = title
			}
			break
		}
	}
}

func (s *Server) recordTitle(id, text string) {
	for _, c := range s.creates {
		if c.row.ID == id && !c.sent {
			c.sent = true
			c.attempted = true
			c.row.Title = formatSessionTitle(text)
			break
		}
	}
}
