package core

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

type submission struct {
	Lease, Text, RequestID, Mode string
	Settings                     map[string]string
	Image                        *media.Block
	Images                       []media.Block
	Files                        []media.FileUpload
}
type queuedMessage struct {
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
type outbox struct {
	Items    []queuedMessage
	Receipts []deliveryReceipt
	path     string
}

func (s *Server) loadOutbox(id string, d Device) (outbox, error) {
	box := outbox{path: filepath.Join(s.outboxDir, digest(d.ID+"/"+d.Grant+"/"+id)+".json")}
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
	for s.saving[id] != nil {
		done := s.saving[id]
		s.writeMu.Unlock()
		<-done
		s.writeMu.Lock()
	}
}

// Called under lockOutbox, returns with writeMu reacquired. Only publish the
// new immutable snapshot once the atomic write has succeeded. Revocation can
// retire the writer during I/O, but a new grant has its own queue file.
func (s *Server) saveOutbox(id string, v *writeSession, next outbox) error {
	if s.saving == nil {
		s.saving = make(map[string]chan struct{})
	}
	done := make(chan struct{})
	s.saving[id] = done
	s.writeMu.Unlock()
	err := next.save()
	s.writeMu.Lock()
	delete(s.saving, id)
	close(done)
	if s.writers[id] != v {
		return errWriterRetired
	}
	if err == nil {
		v.box = next
		v.boxRevision++
	}
	return err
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
	s.writeMu.Unlock()
	if v == nil {
		return
	}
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
	if len(blocks)+len(b.Files) > 9 {
		problem(w, 400, "每条消息最多 9 个附件")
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
			problem(w, 413, "图片合计超过 20 MiB")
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
			problem(w, 413, "附件合计超过 20 MiB")
			return
		}
		m.Files = append(m.Files, ref)
	}
	hash := m.hash()
	if total > 0 {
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
	}
	for _, pixels := range pictures {
		if err := s.media.Put(r.PathValue("sid"), pixels); err != nil {
			problem(w, 507, "电脑无法保存图片")
			return
		}
	}
	for i, ref := range m.Files {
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

func (s *Server) outboxFile(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Lease, ID string
		Index     *int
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
	data, err := s.media.ReadFile(r.PathValue("sid"), ref)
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
		switch action {
		case "remove":
			next.Items = append(next.Items[:i], next.Items[i+1:]...)
		case "retry":
			next.Items[i].Failed = false
			next.Items[i].SettingsFailed = false
		case "sendNow":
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
		if action == "retry" || action == "sendNow" {
			v.wakeDispatch()
		}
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
	if len(v.box.Items) == 0 {
		s.writeMu.Unlock()
		return
	}
	index := -1
	busy := v.client.Busy()
	for i, m := range v.box.Items {
		if m.Failed {
			break
		}
		if !busy || ((m.Mode == "steer" || m.SendNow) && !m.waitsForIdle()) {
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
		s.recordAttempt(id, promptTitle(v.box.Items[index]))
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

func (v *writeSession) applyPromptSettings(settings map[string]string) error {
	client, ok := v.client.(liveWriter)
	if !ok || v.client.Busy() {
		return errors.New("session settings unavailable")
	}
	snapshot, _ := client.Snapshot()
	for _, id := range promptSettingOrder {
		value, selected := settings[id]
		if !selected {
			continue
		}
		current, supported := optionValue(snapshot, id, value)
		if !supported {
			return errors.New("unsupported session setting")
		}
		if current != value {
			if err := client.Configure(id, value); err != nil {
				return err
			}
			snapshot, _ = client.Snapshot()
			if applied, ok := optionValue(snapshot, id, value); !ok || applied != value {
				return errors.New("session setting not confirmed")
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

func (s *Server) deliver(id string, v *writeSession, m queuedMessage) {
	// The v2 prompt joins running work. Only the queue scheduler waits for idle.
	key := v.owner + "-" + m.ID
	var receipt string
	var err error
	ids := m.imageIDs()
	if len(m.Settings) != 0 {
		err = v.applyPromptSettings(m.Settings)
	}
	settingsFailed := err != nil
	if err == nil && len(ids) == 0 && len(m.Files) == 0 {
		receipt, err = v.client.Prompt(m.Text, key)
	} else if err == nil {
		blocks := make([]media.Block, 0, 1+len(ids)+len(m.Files))
		if strings.TrimSpace(m.Text) != "" {
			blocks = append(blocks, media.Block{Type: "text", Text: m.Text})
		}
		for _, imageID := range ids {
			var data []byte
			data, err = s.media.Read(id, imageID)
			if err != nil {
				break
			}
			blocks = append(blocks, media.Block{Type: "image", MIME: http.DetectContentType(data), Data: base64.StdEncoding.EncodeToString(data)})
		}
		if err == nil {
			for _, ref := range m.Files {
				var file media.Block
				file, err = s.media.FileBlock(id, ref)
				if err != nil {
					break
				}
				blocks = append(blocks, file)
			}
		}
		if err == nil {
			rich, ok := v.client.(interface {
				PromptBlocks([]media.Block, string) (string, error)
			})
			if ok {
				receipt, err = rich.PromptBlocks(blocks, key)
			} else {
				err = errors.New("attachment input unavailable")
			}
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
		next.Items = append([]queuedMessage(nil), v.box.Items[:i]...)
		next.Items = append(next.Items, v.box.Items[i+1:]...)
		next.Receipts = append(slices.Clip(next.Receipts), deliveryReceipt{m.ID, m.hash(), receipt})
		if len(next.Receipts) > 128 {
			next.Receipts = next.Receipts[len(next.Receipts)-128:]
		}
		if s.saveOutbox(id, v, next) != nil {
			if s.writers[id] == v {
				v.box.Items[i].Failed = true
				v.boxRevision++
			}
			return
		}
		v.lastKey, v.lastHash, v.receipt = m.ID, digest(m.Text), receipt
		s.recordTitle(id, promptTitle(m))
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
