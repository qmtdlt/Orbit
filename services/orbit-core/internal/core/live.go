package core

import (
	"net/http"
	"time"
	"unicode/utf8"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

type liveWriter interface {
	Snapshot() (acp.Live, <-chan struct{})
	Configure(id, value string) error
}

// Wait for a writer notification. Recheck authorization and ownership after
// every wait, before returning any buffered text to the open connection.
func (s *Server) live(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Lease  string
		After  uint64
		Epoch  uint64
		Offset int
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
		data, changed := client.Snapshot()
		s.writeMu.Unlock()
		if data.Version != b.After || !wait {
			if b.Epoch != 0 && b.Epoch == data.Epoch && b.Offset >= 0 && b.Offset <= len(data.Text) && (b.Offset == len(data.Text) || utf8.RuneStart(data.Text[b.Offset])) {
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
	s.writeMu.Lock()
	v := s.owned(w, r, b.Lease)
	if v == nil {
		s.writeMu.Unlock()
		return
	}
	if v.operating || v.client.Busy() || len(v.box.Items) > 0 {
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
	valid := false
	for _, o := range snapshot.Options {
		if o.ID == b.ConfigID {
			for _, c := range o.Choices {
				if c.Value == b.Value {
					valid = true
					break
				}
			}
		}
	}
	if !valid {
		s.writeMu.Unlock()
		problem(w, 400, "当前模型不支持这个选项")
		return
	}
	v.operating = true
	s.writeMu.Unlock()
	timer := time.AfterFunc(45*time.Second, v.cancel)
	err := client.Configure(b.ConfigID, b.Value)
	timer.Stop()
	s.writeMu.Lock()
	v.operating = false
	s.writeMu.Unlock()
	if err != nil {
		problem(w, 502, "Codex 未确认设置，请刷新后重试")
		return
	}
	send(w, 200, true)
}
