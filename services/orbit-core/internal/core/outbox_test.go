package core

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/png"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

func TestQueueAndSteer(t *testing.T) {
	const origin = "https://orbit.example"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, req, _ := s.p.claim(s.p.inviteNew(), "phone")
	if err := s.p.decide(req.ID, true); err != nil {
		t.Fatal(err)
	}
	if err := s.p.allowPrompt(req.ID, true); err != nil {
		t.Fatal(err)
	}
	d, _ := s.p.device(token)
	box, err := s.loadOutbox("chat", d)
	if err != nil {
		t.Fatal(err)
	}
	client := &stubWriter{done: make(chan struct{})}
	v := &writeSession{box: box, owner: d.ID, lease: "test-lease", client: client, until: d.Until}
	s.writers["chat"] = v
	client.busy.Store(true)
	const first = "queued-first-0001"
	const second = "queued-second-002"
	const steer = "steer-current-003"
	submit := func(id, mode, text string, want int) {
		t.Helper()
		data, _ := json.Marshal(map[string]string{"lease": v.lease, "text": text, "mode": mode, "requestId": id})
		r := httptest.NewRequest("POST", origin+"/v1/sessions/chat/prompts", bytes.NewReader(data))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("submit %s status %d: %s", id, w.Code, w.Body.String())
		}
	}
	submit(first, "queue", "1", 202)
	submit(second, "queue", "2", 202)
	submit(first, "queue", "1", 202)
	submit(first, "steer", "changed", 409)
	s.dispatch("chat", v)
	if v.delivering != "" {
		t.Fatal("queue joined an active turn")
	}
	submit(steer, "steer", "adjust", 202)
	delivered := func(key string) {
		t.Helper()
		s.dispatch("chat", v)
		deadline := time.Now().Add(3 * time.Second)
		for time.Now().Before(deadline) {
			s.writeMu.Lock()
			finished := !v.operating
			last := v.lastKey
			s.writeMu.Unlock()
			if finished {
				if last != key {
					t.Fatalf("delivered %s, expected %s", last, key)
				}
				return
			}
			time.Sleep(time.Millisecond)
		}
		t.Fatal("delivery did not finish")
	}
	delivered(steer)
	status := s.writerState("chat", d)
	if status.Receipts[steer] != "receipt-"+d.ID+"-"+steer || status.Receipts[first] != "" {
		t.Fatal("writer status did not distinguish delivered and waiting prompts", status.Receipts)
	}
	const chosen = "send-now-chosen-004"
	submit(chosen, "queue", "send this one", 202)
	sendNow := func() {
		t.Helper()
		data, _ := json.Marshal(map[string]string{"lease": v.lease, "id": chosen, "action": "sendNow"})
		r := httptest.NewRequest("POST", origin+"/v1/sessions/chat/outbox", bytes.NewReader(data))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, r)
		if w.Code != 200 {
			t.Fatalf("sendNow status %d: %s", w.Code, w.Body.String())
		}
	}
	sendNow()
	sendNow()
	promoted, err := s.loadOutbox("chat", d)
	if err != nil || len(promoted.Items) != 3 || promoted.Items[0].ID != chosen || !promoted.Items[0].SendNow {
		t.Fatal("chosen item was not persisted first", err)
	}
	v.box = promoted
	submit(chosen, "queue", "send this one", 202)
	delivered(chosen)
	sendNow()
	submit(chosen, "queue", "send this one", 200)
	// Reopen the same outbox from disk, including receipts and pending order.
	restored, err := s.loadOutbox("chat", d)
	if err != nil || len(restored.Items) != 2 || restored.Items[0].ID != first {
		t.Fatal("queue not persisted", err)
	}
	v.box = restored
	submit(steer, "steer", "adjust", 200)
	client.busy.Store(false)
	delivered(first)
	s.dispatch("chat", v)
	if len(v.box.Items) != 1 || v.box.Items[0].ID != second || v.delivering != "" {
		t.Fatal("next message did not wait")
	}
	client.busy.Store(false)
	delivered(second)
	if client.calls != 4 || len(v.box.Items) != 0 {
		t.Fatal("delivery duplicated or lost")
	}
	if err := s.p.allowPrompt(d.ID, false); err != nil {
		t.Fatal(err)
	}
	if err := s.p.allowPrompt(d.ID, true); err != nil {
		t.Fatal(err)
	}
	fresh, _ := s.p.device(token)
	next, err := s.loadOutbox("chat", fresh)
	if err != nil || next.path == v.box.path {
		t.Fatal("new grant inherited prior work")
	}
}

type imageWriter struct {
	stubWriter
	blocks          []media.Block
	callsWithImages int
}

func (w *imageWriter) PromptBlocks(blocks []media.Block, key string) (string, error) {
	w.blocks = blocks
	w.callsWithImages++
	return "receipt-" + key, nil
}

func TestMultiImagePrompt(t *testing.T) {
	const origin = "https://orbit.example"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, req, _ := s.p.claim(s.p.inviteNew(), "phone")
	if err := s.p.decide(req.ID, true); err != nil {
		t.Fatal(err)
	}
	if err := s.p.allowPrompt(req.ID, true); err != nil {
		t.Fatal(err)
	}
	d, _ := s.p.device(token)
	box, err := s.loadOutbox("chat", d)
	if err != nil {
		t.Fatal(err)
	}
	client := &imageWriter{}
	v := &writeSession{box: box, owner: d.ID, lease: "test-lease", client: client, until: d.Until}
	s.writers["chat"] = v
	var blocks []media.Block
	for width := 1; width <= 2; width++ {
		var raw bytes.Buffer
		if err := png.Encode(&raw, image.NewRGBA(image.Rect(0, 0, width, 1))); err != nil {
			t.Fatal(err)
		}
		blocks = append(blocks, media.Block{Type: "image", MIME: "image/png", Data: base64.StdEncoding.EncodeToString(raw.Bytes())})
	}
	submit := func(images []media.Block, want int) {
		t.Helper()
		data, err := json.Marshal(submission{Lease: v.lease, Mode: "queue", RequestID: "multi-image-prompt", Images: images})
		if err != nil {
			t.Fatal(err)
		}
		r := httptest.NewRequest("POST", origin+"/v1/sessions/chat/prompts", bytes.NewReader(data))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("got %d, want %d: %s", w.Code, want, w.Body.String())
		}
	}
	submit([]media.Block{blocks[0], {Type: "image", MIME: "image/png", Data: "invalid"}}, 400)
	submit(blocks, 202)
	submit(blocks, 202)
	submit([]media.Block{blocks[1], blocks[0]}, 409)
	restored, err := s.loadOutbox("chat", d)
	if err != nil || len(restored.Items) != 1 {
		t.Fatalf("restore: %v, %d items", err, len(restored.Items))
	}
	v.box = restored
	s.deliver("chat", v, restored.Items[0])
	submit(blocks, 200)
	if client.callsWithImages != 1 || !reflect.DeepEqual(client.blocks, blocks) {
		t.Fatal("image-only prompt lost order or was delivered multiple times")
	}
}
