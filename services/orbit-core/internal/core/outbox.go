package core

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

type submission struct {
	Lease, Text, RequestID, Mode string
	Image                        *media.Block
	Images                       []media.Block
	Files                        []media.FileUpload
}
type queuedMessage struct {
	ID         string          `json:"id"`
	Mode       string          `json:"mode"`
	Text       string          `json:"text"`
	Image      string          `json:"image,omitempty"`
	Images     []string        `json:"images,omitempty"`
	Files      []media.FileRef `json:"files,omitempty"`
	Failed     bool            `json:"failed,omitempty"`
	SendNow    bool            `json:"sendNow,omitempty"`
	Attempting bool            `json:"attempting,omitempty"`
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
func (m queuedMessage) imageIDs() []string {
	if m.Image != "" {
		return []string{m.Image}
	}
	return m.Images
}

// Codex handles these commands outside ordinary steering. Sending one to a
// busy adapter would reserve the writer until the current turn finishes.
func (m queuedMessage) waitsForIdle() bool {
	text := strings.TrimSpace(m.Text)
	if !strings.HasPrefix(text, "/") {
		return false
	}
	switch strings.ToLower(strings.Fields(text)[0]) {
	case "/plan", "/status", "/rename", "/logout", "/skills", "/mcp", "/compact", "/review", "/review-branch", "/review-commit", "/goal":
		return true
	}
	return false
}
func (m queuedMessage) hash() string {
	// IDs are fixed-length hex. Keep the existing digest for text and single-image receipts.
	key := m.Mode + "\x00" + strings.Join(m.imageIDs(), ",") + "\x00" + m.Text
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
	defer s.writeMu.Unlock()
	v := s.owned(w, r, b.Lease)
	if v == nil {
		return
	}
	if b.Mode == "steer" && strings.HasPrefix(r.PathValue("sid"), "agy-") {
		problem(w, 400, "Antigravity 请使用排队发送")
		return
	}
	m := queuedMessage{ID: b.RequestID, Text: b.Text, Mode: b.Mode}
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
	for _, done := range v.box.Receipts {
		if done.ID != m.ID {
			continue
		}
		if done.Hash != m.hash() {
			problem(w, 409, "同一发送编号不能更改内容")
			return
		}
		send(w, 200, map[string]string{"messageId": done.MessageID})
		return
	}
	for _, q := range v.box.Items {
		if q.ID != m.ID {
			continue
		}
		if q.hash() != m.hash() {
			problem(w, 409, "同一发送编号不能更改内容")
			return
		}
		send(w, 202, q)
		return
	}
	if len(v.box.Items) >= 24 {
		problem(w, 429, "待发送消息已满，请稍后再发")
		return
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
	next := v.box
	next.Items = append(next.Items, m)
	if err := next.save(); err != nil {
		problem(w, 507, "电脑无法保存待发送消息")
		return
	}
	v.box = next
	send(w, 202, m)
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
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	v := s.owned(w, r, b.Lease)
	if v == nil {
		return
	}
	for i, m := range v.box.Items {
		if m.ID != b.ID {
			continue
		}
		if v.delivering == m.ID {
			if b.Action == "sendNow" {
				send(w, 200, true)
				return
			}
			problem(w, 409, "消息正在投递")
			return
		}
		next := v.box
		next.Items = append([]queuedMessage(nil), next.Items...)
		switch b.Action {
		case "remove":
			next.Items = append(next.Items[:i], next.Items[i+1:]...)
		case "retry":
			next.Items[i].Failed = false
		case "sendNow":
			if strings.HasPrefix(r.PathValue("sid"), "agy-") {
				problem(w, 400, "Antigravity 会在当前回复结束后发送")
				return
			}
			if m.waitsForIdle() {
				problem(w, 409, "这条命令需要等当前回复结束后再执行")
				return
			}
			if m.Failed {
				problem(w, 409, "请重试投递未确认的消息")
				return
			}
			if m.SendNow {
				send(w, 200, true)
				return
			}
			// Keep Mode and the original submission hash intact across retries.
			m.SendNow = true
			copy(next.Items[1:i+1], next.Items[:i])
			next.Items[0] = m
		default:
			problem(w, 400, "操作无效")
			return
		}
		if err := next.save(); err != nil {
			problem(w, 507, "无法更新待发送消息")
			return
		}
		v.box = next
		send(w, 200, true)
		return
	}
	if b.Action == "sendNow" {
		for _, done := range v.box.Receipts {
			if done.ID == b.ID {
				send(w, 200, true)
				return
			}
		}
	}
	problem(w, 409, "消息状态已更新")
}

func (s *Server) dispatch(id string, v *writeSession) {
	s.writeMu.Lock()
	if s.writers[id] != v || v.operating || len(v.box.Items) == 0 || time.Now().After(v.until) {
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
		v.box.Items[index].Attempting = true
		if err := v.box.save(); err != nil {
			v.box.Items[index].Attempting = false
			v.box.Items[index].Failed = true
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

func (s *Server) deliver(id string, v *writeSession, m queuedMessage) {
	// The v2 prompt joins running work. Only the queue scheduler waits for idle.
	key := v.owner + "-" + m.ID
	var receipt string
	var err error
	ids := m.imageIDs()
	if len(ids) == 0 && len(m.Files) == 0 {
		receipt, err = v.client.Prompt(m.Text, key)
	} else {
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
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	v.operating = false
	v.delivering = ""
	v.deliverySince = time.Time{}
	v.lastSeen = time.Now()
	if s.writers[id] != v {
		return
	}
	// Other queued messages may have been removed or added while ACP was running.
	for i, q := range v.box.Items {
		if q.ID != m.ID {
			continue
		}
		if err != nil {
			v.box.Items[i].Failed = true
			v.box.Items[i].Attempting = false
			_ = v.box.save()
			return
		}
		next := v.box
		next.Items = append([]queuedMessage(nil), v.box.Items[:i]...)
		next.Items = append(next.Items, v.box.Items[i+1:]...)
		next.Receipts = append(next.Receipts, deliveryReceipt{m.ID, m.hash(), receipt})
		if len(next.Receipts) > 128 {
			next.Receipts = next.Receipts[len(next.Receipts)-128:]
		}
		if next.save() != nil {
			v.box.Items[i].Failed = true
			return
		}
		v.box = next
		v.lastKey, v.lastHash, v.receipt = m.ID, digest(m.Text), receipt
		title := m.Text
		if strings.TrimSpace(title) == "" {
			title = "图片"
		}
		s.recordTitle(id, title)
		return
	}
}
