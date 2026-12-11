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
}
type queuedMessage struct {
	ID     string `json:"id"`
	Mode   string `json:"mode"`
	Text   string `json:"text"`
	Image  string `json:"image,omitempty"`
	Failed bool   `json:"failed,omitempty"`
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
	return box, err
}
func (b outbox) save() error {
	data, err := json.Marshal(b)
	if err != nil {
		return err
	}
	return media.AtomicWrite(b.path, data)
}
func (m queuedMessage) hash() string { return digest(m.Mode + "\x00" + m.Image + "\x00" + m.Text) }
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
	m := queuedMessage{ID: b.RequestID, Text: b.Text, Mode: b.Mode}
	var pixels []byte
	if b.Image != nil {
		if b.Image.Type != "image" {
			problem(w, 400, "附件格式无效")
			return
		}
		var err error
		pixels, err = media.Decode(*b.Image)
		if err != nil {
			problem(w, 400, err.Error())
			return
		}
		m.Image = media.ID(pixels)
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
	if len(pixels) > 0 {
		if err := s.media.Put(r.PathValue("sid"), pixels); err != nil {
			problem(w, 507, "电脑无法保存图片")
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
		if !busy || m.Mode == "steer" {
			index = i
			break
		}
	}
	if index < 0 {
		s.writeMu.Unlock()
		return
	}
	m := v.box.Items[index]
	v.operating = true
	v.delivering = m.ID
	s.writeMu.Unlock()

	go s.deliver(id, v, m)
}

func (s *Server) deliver(id string, v *writeSession, m queuedMessage) {
	// The v2 prompt joins running work. Only the queue scheduler waits for idle.
	key := v.owner + "-" + m.ID
	var receipt string
	var err error
	if m.Image == "" {
		receipt, err = v.client.Prompt(m.Text, key)
	} else {
		var data []byte
		data, err = s.media.Read(id, m.Image)
		if err == nil {
			blocks := []media.Block{}
			if strings.TrimSpace(m.Text) != "" {
				blocks = append(blocks, media.Block{Type: "text", Text: m.Text})
			}
			blocks = append(blocks, media.Block{Type: "image", MIME: http.DetectContentType(data), Data: base64.StdEncoding.EncodeToString(data)})
			rich, ok := v.client.(interface {
				PromptBlocks([]media.Block, string) (string, error)
			})
			if ok {
				receipt, err = rich.PromptBlocks(blocks, key)
			} else {
				err = errors.New("image input unavailable")
			}
		}
	}
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	v.operating = false
	v.delivering = ""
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
