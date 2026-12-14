package core

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"maps"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

// These admission limits apply before dispatch to either ACP adapter.
const (
	maxChatAttachmentCount = 9
	maxChatTextBytes       = 32 << 10
)

type submission struct {
	Lease, Text, RequestID, Mode string
	Settings                     map[string]string
	Image                        *media.Block
	Images                       []media.Block
	Files                        []media.FileUpload
}
type queuedMessage struct {
	PlanTarget     string            `json:"planTarget,omitempty"`
	ID             string            `json:"id"`
	Mode           string            `json:"mode"`
	Text           string            `json:"text"`
	Settings       map[string]string `json:"settings,omitempty"`
	SettingsFailed bool              `json:"settingsFailed,omitempty"`
	Image          string            `json:"image,omitempty"`
	Images         []string          `json:"images,omitempty"`
	Files          []media.FileRef   `json:"files,omitempty"`
	Failed         bool              `json:"failed,omitempty"`
	SendNow        bool              `json:"sendNow,omitempty"`
	Attempting     bool              `json:"attempting,omitempty"`
}
type deliveryReceipt struct{ ID, Hash, MessageID string }
type savedReceipt struct {
	Hash, MessageID string
	Until           time.Time
}
type outbox struct {
	Restore   map[string]string `json:",omitempty"`
	Items     []queuedMessage
	Receipts  []deliveryReceipt
	Older     map[string]savedReceipt `json:",omitempty"`
	Withdrawn map[string]time.Time    `json:",omitempty"`
	path      string
}

func (s *Server) outboxPath(id string, d Device) string {
	return filepath.Join(s.outboxDir, digest(d.ID+"/"+d.Grant+"/"+id)+".json")
}

func (s *Server) loadOutbox(id string, d Device) (outbox, error) {
	box := outbox{path: s.outboxPath(id, d)}
	data, err := os.ReadFile(box.path)
	if os.IsNotExist(err) {
		return box, nil
	}
	if err != nil {
		return box, err
	}
	err = json.Unmarshal(data, &box)
	for i := range box.Items {
		if box.Items[i].Attempting {
			box.Items[i].Failed = true
			box.Items[i].Attempting = false
		}
	}
	return box, err
}
func (b outbox) save() error {
	data, err := json.Marshal(b)
	if err != nil {
		return err
	}
	return media.AtomicWrite(b.path, data)
}

// lockOutbox returns holding writeMu. Commits serialize by session ID even
// across writer retirement and takeover. Never wait for disk with writeMu held.
func (s *Server) lockOutbox(id string) {
	s.writeMu.Lock()
	for s.outboxIO[id] != nil {
		done := s.outboxIO[id]
		s.writeMu.Unlock()
		<-done
		s.writeMu.Lock()
	}
}

// Call after lockOutbox. Let unrelated sessions proceed while the current
// session's next writer or reader waits. Recheck ownership after the I/O.
func (s *Server) withOutboxIO(id string, fn func() error) error {
	if s.outboxIO == nil {
		s.outboxIO = make(map[string]chan struct{})
	}
	done := make(chan struct{})
	s.outboxIO[id] = done
	s.writeMu.Unlock()
	defer func() {
		s.writeMu.Lock()
		delete(s.outboxIO, id)
		close(done)
	}()
	return fn()
}

func (s *Server) readOutboxLocked(id string, d Device) (box outbox, err error) {
	err = s.withOutboxIO(id, func() error {
		var readErr error
		box, readErr = s.loadOutbox(id, d)
		return readErr
	})
	return
}

// Publish the new snapshot only once the atomic write has succeeded. A
// revoked writer may have retired during I/O. New grants use other files.
func (s *Server) saveOutbox(id string, v *writeSession, next outbox) error {
	delete(s.diskVersions, next.path)
	err := s.withOutboxIO(id, func() error {
		next.limitReceipts(id, time.Now())
		return next.save()
	})
	if s.writers[id] != v {
		return errWriterRetired
	}
	if err == nil {
		v.box = next
		v.boxRevision++
	}
	return err
}

// Only recent receipts travel with writer snapshots. Antigravity and local
// mode toggles have no upstream idempotency keys. Keep those receipts for at
// least one ticket lifetime. Copy and prune outside the global writer lock.
func (b *outbox) limitReceipts(id string, now time.Time) {
	const visible = 128
	n := len(b.Receipts) - visible
	if n <= 0 {
		return
	}
	agy := strings.HasPrefix(id, "agy-")
	if agy || len(b.Older) != 0 || slices.ContainsFunc(b.Receipts[:n], func(r deliveryReceipt) bool { return strings.HasPrefix(r.MessageID, "orbit-plan-") }) {
		older := make(map[string]savedReceipt, len(b.Older)+n)
		for key, saved := range b.Older {
			if now.Before(saved.Until) {
				older[key] = saved
			}
		}
		for _, r := range b.Receipts[:n] {
			if !agy && !strings.HasPrefix(r.MessageID, "orbit-plan-") {
				continue
			}
			older[r.ID] = savedReceipt{r.Hash, r.MessageID, now.Add(lifetime)}
		}
		b.Older = older
	}
	b.Receipts = b.Receipts[n:]
}

var errWriterRetired = errors.New("writer retired during queue save")

func (m queuedMessage) imageIDs() []string {
	if m.Image != "" {
		return []string{m.Image}
	}
	return m.Images
}

// ACP v2 only offers ordinary input for steering. Reserve a separate turn
// for slash commands, including newly added commands. Skills and absolute
// paths with further components remain ordinary input.
func (m queuedMessage) waitsForIdle() bool {
	if len(m.Settings) != 0 {
		return true
	}
	text, slash := strings.CutPrefix(strings.TrimSpace(m.Text), "/")
	if !slash {
		return false
	}
	fields := strings.Fields(text)
	return len(fields) > 0 && !strings.HasPrefix(fields[0], "$") && !strings.ContainsAny(fields[0], `/\`)
}
func (m queuedMessage) hash() string {
	// IDs are fixed-length hex. Keep the existing digest for text and single-image receipts.
	key := m.Mode + "\x00" + strings.Join(m.imageIDs(), ",") + "\x00" + m.Text
	if len(m.Settings) != 0 {
		settings, _ := json.Marshal(m.Settings)
		key = "settings\x00" + string(settings) + "\x00" + key
	}
	if len(m.Files) != 0 {
		files, _ := json.Marshal(m.Files)
		return digest("files\x00" + string(files) + "\x00" + key)
	}
	return digest(key)
}
func (s *Server) enqueue(w http.ResponseWriter, r *http.Request, b submission) {
	if b.Mode != "queue" && b.Mode != "steer" {
		problem(w, 400, "发送方式无效")
		return
	}
	s.writeMu.Lock()
	v := s.owned(w, r, b.Lease)
	if v == nil {
		s.writeMu.Unlock()
		return
	}
	boxPath := v.box.path
	s.writeMu.Unlock()
	if b.Mode == "steer" && strings.HasPrefix(r.PathValue("sid"), "agy-") {
		problem(w, 400, "Antigravity 请使用排队发送")
		return
	}
	for id, value := range b.Settings {
		if !slices.Contains(promptSettingOrder, id) || value == "" || len(value) > 1024 {
			problem(w, 400, "会话设置无效")
			return
		}
	}
	m := queuedMessage{ID: b.RequestID, Text: b.Text, Mode: b.Mode, Settings: b.Settings}
	blocks := b.Images
	if b.Image != nil {
		if len(blocks) != 0 {
			problem(w, 400, "不能同时指定 image 和 images")
			return
		}
		blocks = []media.Block{*b.Image}
	}
	if len(blocks)+len(b.Files) > maxChatAttachmentCount {
		problem(w, 400, fmt.Sprintf("每条消息最多 %d 个附件", maxChatAttachmentCount))
		return
	}
	var pictures [][]byte
	total := 0
	for _, block := range blocks {
		if block.Type != "image" {
			problem(w, 400, "附件格式无效")
			return
		}
		data, err := media.Decode(block)
		if err != nil {
			problem(w, 400, err.Error())
			return
		}
		total += len(data)
		if total > media.MaxAttachmentBytes {
			problem(w, 413, fmt.Sprintf("图片合计超过 %d MiB", media.MaxAttachmentBytes>>20))
			return
		}
		pictures = append(pictures, data)
		m.Images = append(m.Images, media.ID(data))
	}
	if len(m.Images) == 1 {
		m.Image, m.Images = m.Images[0], nil
	}
	for _, file := range b.Files {
		ref, err := file.Reference()
		if err != nil {
			problem(w, 400, err.Error())
			return
		}
		total += len(file.Data)
		if total > media.MaxAttachmentBytes {
			problem(w, 413, fmt.Sprintf("附件合计超过 %d MiB", media.MaxAttachmentBytes>>20))
			return
		}
		m.Files = append(m.Files, ref)
	}
	hash := m.hash()
	if total > 0 || len(m.Files) > 0 {
		// Avoid writing orphan attachments for duplicates or a full queue.
		s.lockOutbox(r.PathValue("sid"))
		if s.owned(w, r, b.Lease) != v {
			s.writeMu.Unlock()
			return
		}
		status, reply := v.enqueueResult(m.ID, hash)
		s.writeMu.Unlock()
		if status != 0 {
			send(w, status, reply)
			return
		}
		if err := v.validateCommand(r.PathValue("sid"), m.Text, true); err != nil {
			problem(w, 400, err.Error())
			return
		}
	}
	for _, pixels := range pictures {
		if err := s.media.Put(r.PathValue("sid"), pixels); err != nil {
			problem(w, 507, "电脑无法保存图片")
			return
		}
	}
	for i, ref := range m.Files {
		if ref.VideoSize > 0 {
			if strings.HasPrefix(r.PathValue("sid"), "agy-") {
				problem(w, 400, "仅支持向 Codex 上传视频")
				return
			}
			err := s.media.AcceptVideo(r.PathValue("sid"), videoScope(boxPath, i), ref)
			if errors.Is(err, media.ErrVideoMismatch) {
				problem(w, 400, err.Error())
				return
			}
			if err != nil {
				problem(w, 507, "电脑无法保存视频")
				return
			}
			continue
		}
		if err := s.media.PutFile(r.PathValue("sid"), ref, b.Files[i].Data); err != nil {
			problem(w, 507, "电脑无法保存附件")
			return
		}
	}
	// Other requests may have changed the lease or queue during disk I/O.
	id := r.PathValue("sid")
	s.lockOutbox(id)
	if s.owned(w, r, b.Lease) != v {
		s.writeMu.Unlock()
		return
	}
	status, reply := v.enqueueResult(m.ID, hash)
	if status == 0 {
		if err := v.validateCommand(id, m.Text, len(m.imageIDs()) > 0 || len(m.Files) > 0); err != nil {
			s.writeMu.Unlock()
			problem(w, 400, err.Error())
			return
		}
		next := v.box
		next.Items = append(slices.Clip(next.Items), m)
		switch s.saveOutbox(id, v, next) {
		case nil:
			v.wakeDispatch()
			status, reply = 202, m
		case errWriterRetired:
			status, reply = 409, map[string]string{"error": "对话状态已变化，请重新核对消息"}
		default:
			status, reply = 507, map[string]string{"error": "电脑无法保存待发送消息"}
		}
	}
	s.writeMu.Unlock()
	send(w, status, reply)
}

// A duplicate gets the original response. Encode it outside writeMu.
func (v *writeSession) enqueueResult(id, hash string) (int, any) {
	if time.Now().Before(v.box.Withdrawn[id]) {
		return 409, withdrawnReply()
	}
	if saved, ok := v.box.Older[id]; ok && time.Now().Before(saved.Until) {
		if saved.Hash != hash {
			return 409, map[string]string{"error": "同一发送编号不能更改内容"}
		}
		return 200, map[string]string{"messageId": saved.MessageID}
	}
	for _, done := range v.box.Receipts {
		if done.ID == id {
			if done.Hash != hash {
				return 409, map[string]string{"error": "同一发送编号不能更改内容"}
			}
			return 200, map[string]string{"messageId": done.MessageID}
		}
	}
	for _, q := range v.box.Items {
		if q.ID == id {
			if q.hash() != hash {
				return 409, map[string]string{"error": "同一发送编号不能更改内容"}
			}
			return 202, q
		}
	}
	if len(v.box.Items) >= 24 {
		return 429, map[string]string{"error": "待发送消息已满，请稍后再发"}
	}
	return 0, nil
}

func withdrawnReply() map[string]string {
	return map[string]string{"code": "request_withdrawn", "error": "这条消息已撤回。重新发送请使用新的编号。"}
}

func (s *Server) outboxFile(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Lease, ID string
		Index     *int
		Offset    *int64
	}
	if !body(w, r, &b) {
		return
	}
	if b.Index == nil || *b.Index < 0 {
		problem(w, 400, "附件序号无效")
		return
	}
	lookup := func() (media.FileRef, bool) {
		s.writeMu.Lock()
		defer s.writeMu.Unlock()
		v := s.owned(w, r, b.Lease)
		if v == nil {
			return media.FileRef{}, false
		}
		for _, m := range v.box.Items {
			if m.ID == b.ID && v.delivering != m.ID && *b.Index < len(m.Files) {
				return m.Files[*b.Index], true
			}
		}
		problem(w, 409, "待发送消息或附件已更新")
		return media.FileRef{}, false
	}
	ref, ok := lookup()
	if !ok {
		return
	}
	var data []byte
	var err error
	if ref.VideoSize > 0 {
		if b.Offset == nil {
			problem(w, 400, "请更新客户端后再编辑视频附件")
			return
		}
		data, err = s.media.ReadVideoChunk(r.PathValue("sid"), ref, *b.Offset)
	} else {
		data, err = s.media.ReadFile(r.PathValue("sid"), ref)
	}
	if err != nil {
		problem(w, 404, "附件已更改或无法读取")
		return
	}
	// Recheck ownership and membership after disk I/O, before sending bytes.
	if current, ok := lookup(); !ok {
		return
	} else if current != ref {
		problem(w, 409, "待发送消息或附件已更新")
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Disposition", "attachment")
	w.Write(data)
}

func (s *Server) editOutbox(w http.ResponseWriter, r *http.Request) {
	var b struct{ Lease, ID, Action string }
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
	status, message := s.updateOutbox(id, v, b.ID, b.Action)
	s.writeMu.Unlock()
	if status != 200 {
		problem(w, status, message)
		return
	}
	send(w, 200, true)
}

func (s *Server) updateOutbox(id string, v *writeSession, request, action string) (int, string) {
	for i, m := range v.box.Items {
		if m.ID != request {
			continue
		}
		if v.delivering == m.ID {
			if action == "sendNow" {
				return 200, ""
			}
			return 409, "消息正在投递"
		}
		next := v.box
		next.Items = append([]queuedMessage(nil), next.Items...)
		held := v.held
		switch action {
		case "remove":
			next.Items = append(next.Items[:i], next.Items[i+1:]...)
			// Persist the tombstone and the removal in the same atomic write,
			// including when an edit takes a message back into the composer.
			now := time.Now()
			next.Withdrawn = make(map[string]time.Time, len(v.box.Withdrawn)+1)
			for key, until := range v.box.Withdrawn {
				if now.Before(until) {
					next.Withdrawn[key] = until
				}
			}
			next.Withdrawn[request] = now.Add(lifetime)
			if i < held {
				held--
				if held > 0 {
					next.Items[0].Failed = true
				}
			}
		case "retry":
			if held > 0 && i != 0 {
				return 409, "请先确认恢复的第一条消息"
			}
			held = 0
			next.Items[i].Failed = false
			next.Items[i].SettingsFailed = false
		case "sendNow":
			if held > 0 {
				return 409, "请先确认恢复的第一条消息"
			}
			if strings.HasPrefix(id, "agy-") {
				return 400, "Antigravity 会在当前回复结束后发送"
			}
			if m.waitsForIdle() {
				return 409, "这条消息需要等当前回复结束后再执行"
			}
			if m.Failed {
				return 409, "请重试投递未确认的消息"
			}
			if m.SendNow {
				return 200, ""
			}
			// Keep Mode and the original submission hash intact across retries.
			m.SendNow = true
			copy(next.Items[1:i+1], next.Items[:i])
			next.Items[0] = m
		default:
			return 400, "操作无效"
		}
		if err := s.saveOutbox(id, v, next); err == errWriterRetired {
			return 409, "对话状态已变化，请重新核对消息"
		} else if err != nil {
			return 507, "无法更新待发送消息"
		}
		v.held = held
		if action == "retry" || action == "sendNow" {
			v.wakeDispatch()
		}
		return 200, ""
	}
	if action == "remove" && time.Now().Before(v.box.Withdrawn[request]) {
		return 200, ""
	}
	if action == "sendNow" {
		for _, done := range v.box.Receipts {
			if done.ID == request {
				return 200, ""
			}
		}
	}
	return 409, "消息状态已更新"
}

func (s *Server) dispatch(id string, v *writeSession) {
	s.lockOutbox(id)
	if s.writers[id] != v || v.operating || v.stopping || time.Now().After(v.until) {
		s.writeMu.Unlock()
		return
	}
	// The dispatch timer continues after the page closes, including when
	// the final prompt has been acknowledged but its reply is still running.
	if v.releaseWhenIdle && v.canRelease(true) {
		s.stopWriter(id, v)
		s.writeMu.Unlock()
		return
	}
	if len(v.box.Items) == 0 || v.held > 0 {
		s.writeMu.Unlock()
		return
	}
	index := -1
	busy := v.client.Busy()
	for i, m := range v.box.Items {
		if m.Failed {
			break
		}
		if !busy || (len(v.box.Restore) == 0 && (m.Mode == "steer" || m.SendNow) && !m.waitsForIdle()) {
			index = i
			break
		}
	}
	if index < 0 {
		s.writeMu.Unlock()
		return
	}
	// ACP v1 has no durable prompt idempotency key. Leave a marker before
	// sending, so a Core restart requires manual retry of an uncertain turn.
	if strings.HasPrefix(id, "agy-") {
		next := v.box
		next.Items = slices.Clone(next.Items)
		next.Items[index].Attempting = true
		if err := s.saveOutbox(id, v, next); err != nil {
			if s.writers[id] == v {
				v.box.Items[index].Failed = true
				v.boxRevision++
			}
			s.writeMu.Unlock()
			return
		}
		if time.Now().After(v.until) {
			s.writeMu.Unlock()
			return
		}
	}
	m := v.box.Items[index]
	v.operating = true
	v.delivering = m.ID
	v.deliverySince = time.Now()
	s.writeMu.Unlock()

	go s.deliver(id, v, m)
}

// Insertion may have succeeded before the pipe failed. Require an explicit
// retry with the original key, even when Done wins the race with Prompt.
func (s *Server) failDelivery(id string, v *writeSession, request string, settingsFailed bool) {
	for i := range v.box.Items {
		if v.box.Items[i].ID == request {
			next := v.box
			next.Items = slices.Clone(next.Items)
			next.Items[i].Failed = true
			next.Items[i].SettingsFailed = settingsFailed
			next.Items[i].Attempting = false
			if s.saveOutbox(id, v, next) != nil && s.writers[id] == v {
				// Even on a disk error do not automatically retry in this process.
				v.box = next
				v.boxRevision++
			}
			return
		}
	}
}

// A model switch can replace the other choices. Apply approval last, then
// verify the whole selection before admitting the prompt under that policy.
var promptSettingOrder = []string{"model", "reasoning_effort", "fast-mode", "mode"}
var deliverySettingOrder = append(slices.Clone(promptSettingOrder), acp.CollaborationMode)

func (v *writeSession) applyPromptSettings(settings map[string]string) error {
	client, ok := v.client.(liveWriter)
	if !ok || v.client.Busy() {
		return errors.New("session settings unavailable")
	}
	snapshot, _ := client.Snapshot()
	for _, id := range deliverySettingOrder {
		value, selected := settings[id]
		if !selected {
			continue
		}
		current, supported := optionValue(snapshot, id, value)
		if !supported {
			return errors.New("unsupported session setting")
		}
		if current != value {
			var err error
			snapshot, err = configureChecked(client, id, value)
			if err != nil {
				return err
			}
		}
	}
	for id, value := range settings {
		if current, supported := optionValue(snapshot, id, value); !supported || current != value {
			return errors.New("session setting not confirmed")
		}
	}
	return nil
}

// Capture only options that queued prompts can change. Switching models can
// also change reasoning effort or approval choices that were not requested.
func (v *writeSession) promptSettings() map[string]string {
	client, ok := v.client.(liveWriter)
	if !ok {
		return nil
	}
	snapshot, _ := client.Snapshot()
	values := make(map[string]string)
	if snapshot.PlanMode != nil {
		values[acp.CollaborationMode] = "default"
		if *snapshot.PlanMode {
			values[acp.CollaborationMode] = "plan"
		}
	}
	for _, opt := range snapshot.Options {
		if slices.Contains(promptSettingOrder, opt.ID) && opt.Current != "" {
			values[opt.ID] = opt.Current
		}
	}
	return values
}

func (v *writeSession) restorePromptSettings(before map[string]string) error {
	matches := func() bool {
		current := v.promptSettings()
		if _, ok := before[acp.CollaborationMode]; !ok {
			// Checkpoints created by older Cores predate /plan.
			delete(current, acp.CollaborationMode)
		}
		return maps.Equal(before, current)
	}
	if matches() {
		return nil
	}
	if err := v.applyPromptSettings(before); err != nil {
		return err
	}
	if !matches() {
		return errors.New("session settings rollback not confirmed")
	}
	return nil
}

// A failed message may have been withdrawn before its rollback completed.
// Recover the original options (including approval) and retire that checkpoint
// before a new manual edit, or the next prompt would undo the edit.
func (s *Server) recoverBeforeConfig(id string, v *writeSession, restore map[string]string) error {
	if err := v.restorePromptSettings(restore); err != nil {
		return err
	}
	s.lockOutbox(id)
	defer s.writeMu.Unlock()
	if s.writers[id] != v {
		return errWriterRetired
	}
	next := v.box
	next.Restore = nil
	return s.saveOutbox(id, v, next)
}

// Save a recovery checkpoint before the first mutation. A disconnected
// adapter or Core restart cannot let a later item inherit partial settings.
func (s *Server) prepareSettings(id string, v *writeSession, settings map[string]string) (map[string]string, error) {
	s.writeMu.Lock()
	restore := v.box.Restore
	active := s.writers[id] == v
	s.writeMu.Unlock()
	if !active {
		return nil, errWriterRetired
	}
	if len(restore) != 0 {
		if err := v.restorePromptSettings(restore); err != nil {
			return nil, err
		}
	}
	if len(settings) == 0 {
		return nil, nil
	}
	before := v.promptSettings()
	if len(before) == 0 {
		return nil, errors.New("missing original session settings")
	}
	for key, value := range settings {
		if before[key] == value {
			continue
		}
		s.lockOutbox(id)
		if s.writers[id] != v {
			s.writeMu.Unlock()
			return nil, errWriterRetired
		}
		next := v.box
		next.Restore = before
		err := s.saveOutbox(id, v, next)
		s.writeMu.Unlock()
		if err != nil {
			return nil, err
		}
		return before, v.applyPromptSettings(settings)
	}
	return nil, v.applyPromptSettings(settings)
}

// Assemble all inputs before touching shared session configuration.
func (s *Server) promptBlocks(id, key string, m queuedMessage) ([]media.Block, error) {
	ids := m.imageIDs()
	if len(ids) == 0 && len(m.Files) == 0 {
		return nil, nil
	}
	blocks := make([]media.Block, 0, 1+len(ids)+len(m.Files))
	if strings.TrimSpace(m.Text) != "" {
		blocks = append(blocks, media.Block{Type: "text", Text: m.Text})
	}
	for _, imageID := range ids {
		data, err := s.media.Read(id, imageID)
		if err != nil || media.ID(data) != imageID {
			return nil, errors.New("queued image unavailable or changed")
		}
		blocks = append(blocks, media.Block{Type: "image", MIME: http.DetectContentType(data), Data: base64.StdEncoding.EncodeToString(data)})
	}
	for _, ref := range m.Files {
		file, err := s.media.FileBlock(id, ref, key)
		if err != nil {
			return nil, err
		}
		blocks = append(blocks, file)
	}
	return blocks, nil
}

func (s *Server) deliver(id string, v *writeSession, m queuedMessage) {
	key := v.owner + "-" + m.ID
	var receipt string
	var undo map[string]string
	// Preserve m for retries, receipts and the durable request hash.
	input := m
	command, arg := slashCommand(m.Text)
	err := v.validateCommand(id, m.Text, len(m.imageIDs()) > 0 || len(m.Files) > 0)
	localPlan := command == "plan" && arg == ""
	titleEligible := !localPlan && command != "status"
	if command == "plan" {
		input.Text = arg
	} else if command != "" {
		input.Text = "/" + command
		if arg != "" {
			input.Text += " " + arg
		}
	}
	var blocks []media.Block
	if err == nil {
		blocks, err = s.promptBlocks(id, key, input)
	}
	rich, supported := v.client.(interface {
		PromptBlocks([]media.Block, string) (string, error)
	})
	if err == nil && len(blocks) != 0 && !supported {
		err = errors.New("attachment input unavailable")
	}
	settingsFailed := false
	if err == nil && command == "plan" {
		input.Settings, err = s.planSettings(id, v, m, arg)
		settingsFailed = err != nil
	}
	if err == nil {
		undo, err = s.prepareSettings(id, v, input.Settings)
		settingsFailed = err != nil
	}
	if err == nil {
		s.writeMu.Lock()
		if s.writers[id] != v || (!v.until.IsZero() && time.Now().After(v.until)) {
			err = errWriterRetired
		} else {
			if titleEligible {
				s.recordAttempt(id, promptTitle(input))
			}
		}
		s.writeMu.Unlock()
	}
	if err == nil {
		if localPlan {
			receipt = "orbit-plan-" + m.ID
		} else if len(blocks) == 0 {
			receipt, err = v.client.Prompt(input.Text, key)
		} else {
			receipt, err = rich.PromptBlocks(blocks, key)
		}
		if err == nil && receipt == "" {
			err = errors.New("missing prompt receipt")
		}
	}
	restored := false
	if err != nil && len(undo) > 0 {
		var protocol acp.ProtocolError
		if !errors.As(err, &protocol) && !errors.Is(err, errWriterRetired) && !v.client.Busy() {
			restored = v.restorePromptSettings(undo) == nil
		}
		if !restored {
			settingsFailed = true
		}
	}
	s.lockOutbox(id)
	defer s.writeMu.Unlock()
	if cleaner, ok := v.client.(interface{ ClearInFlight() }); ok {
		cleaner.ClearInFlight()
	}
	defer func() {
		v.operating = false
		v.delivering = ""
		v.deliverySince = time.Time{}
		v.lastSeen = time.Now()
	}()
	if s.writers[id] != v {
		return
	}
	if err != nil {
		if restored {
			v.box.Restore = nil
		}
		s.failDelivery(id, v, m.ID, settingsFailed)
		var protocol acp.ProtocolError
		if errors.As(err, &protocol) {
			v.operating = false // Prompt has already returned.
			s.stopWriter(id, v)
		}
		return
	}
	// Other queued messages may have been removed or added while ACP was running.
	for i, q := range v.box.Items {
		if q.ID != m.ID {
			continue
		}
		next := v.box
		next.Restore = nil
		next.Items = append([]queuedMessage(nil), v.box.Items[:i]...)
		next.Items = append(next.Items, v.box.Items[i+1:]...)
		next.Receipts = append(slices.Clip(next.Receipts), deliveryReceipt{m.ID, m.hash(), receipt})
		if s.saveOutbox(id, v, next) != nil {
			if s.writers[id] == v {
				v.box.Items[i].Failed = true
				v.boxRevision++
			}
			return
		}
		if titleEligible {
			v.lastKey = m.ID
			s.recordTitle(id, promptTitle(input))
		}
		// A receipt must never turn into a retry just because the separate
		// settings file could not be written. Retry on the next change/send.
		if err := s.rememberSessionSettings(id, v); err != nil && !errors.Is(err, errWriterRetired) {
			log.Print("unable to persist conversation settings")
		}
		if len(v.box.Items) > 0 {
			v.wakeDispatch()
		}
		return
	}
}

func promptTitle(m queuedMessage) string {
	if strings.TrimSpace(m.Text) != "" {
		return m.Text
	}
	if len(m.Files) > 0 {
		return m.Files[0].Name
	}
	return "图片"
}
