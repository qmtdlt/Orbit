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
	"strings"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

func TestOutboxIOAllowsOtherSessionsToCommit(t *testing.T) {
	a, b := &writeSession{}, &writeSession{}
	s := &Server{writers: map[string]*writeSession{"a": a, "b": b}}
	s.lockOutbox("a")
	path := filepath.Join(t.TempDir(), "b.json")
	err := s.withOutboxIO("a", func() error {
		if !s.writeMu.TryLock() {
			t.Fatal("disk I/O holds the global writer lock")
		}
		scoped := s.outboxIO["a"] != nil && s.outboxIO["b"] == nil
		s.writeMu.Unlock()
		if !scoped {
			t.Fatal("reservation not scoped to the session")
		}
		s.lockOutbox("b")
		defer s.writeMu.Unlock()
		return s.saveOutbox("b", b, outbox{path: path, Items: []queuedMessage{{ID: "queued"}}})
	})
	defer s.writeMu.Unlock()
	if err != nil || len(s.outboxIO) != 0 || len(b.box.Items) != 1 || b.boxRevision != 1 {
		t.Fatalf("commit or gate cleanup failed: %v", err)
	}
}

func TestOutboxVersionScopedToLeaseAndSuccessfulCommit(t *testing.T) {
	d := Device{ID: "phone", CanPrompt: true}
	v := &writeSession{owner: d.ID, lease: "one", client: &stubWriter{}}
	v.box = outbox{path: filepath.Join(t.TempDir(), "box"), Items: []queuedMessage{{ID: "pending"}},
		Receipts: []deliveryReceipt{{ID: "done", MessageID: "msg"}}}
	s := &Server{writers: map[string]*writeSession{"chat": v}}
	full := s.writerState("chat", d)
	if full.OutboxVersion == "" || len(full.Outbox) != 1 || full.Receipts["done"] != "msg" {
		t.Fatal("missing full snapshot")
	}
	v.delivering = "pending"
	same := s.writerStateSince("chat", d, full.OutboxVersion)
	if same.Outbox != nil || same.Receipts != nil || same.Delivering != "pending" {
		t.Fatal("unchanged data repeated or live delivery status lost")
	}
	v.delivering = ""
	s.lockOutbox("chat")
	invalid := v.box
	invalid.path = filepath.Dir(v.box.path) // a directory cannot be replaced by a file
	err := s.saveOutbox("chat", v, invalid)
	s.writeMu.Unlock()
	if err == nil || s.writerState("chat", d).OutboxVersion != full.OutboxVersion {
		t.Fatal("failed commit was published")
	}
	s.lockOutbox("chat")
	status, _ := s.updateOutbox("chat", v, "pending", "remove")
	s.writeMu.Unlock()
	cleared := s.writerStateSince("chat", d, full.OutboxVersion)
	if status != 200 || cleared.OutboxVersion == full.OutboxVersion || len(cleared.Outbox) != 0 || cleared.Receipts["done"] != "msg" {
		t.Fatal("removal did not refresh the snapshot")
	}
	v.lease = "two"
	if next := s.writerStateSince("chat", d, cleared.OutboxVersion); next.Receipts["done"] != "msg" || next.OutboxVersion == cleared.OutboxVersion {
		t.Fatal("old lease suppressed a full snapshot")
	}
}

func TestOutboxFile(t *testing.T) {
	const origin = "https://orbit.example"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	pair := func() (string, string) {
		t.Helper()
		token, device, ok := s.p.claim(s.p.inviteNew(), "phone")
		if !ok || s.p.decide(device.ID, true) != nil || s.p.allowPrompt(device.ID, true) != nil {
			t.Fatal("pairing failed")
		}
		return token, device.ID
	}
	token, owner := pair()
	other, _ := pair()
	data := []byte{0, 1, 255}
	files := []media.FileRef{{ID: media.ID([]byte("original")), Name: "one.txt"}, {ID: media.ID(data), Name: "two.bin"}}
	if err := s.media.PutFile("chat", files[0], []byte("original")); err != nil {
		t.Fatal(err)
	}
	if err := media.AtomicWrite(filepath.Join(string(s.media), digest("chat"), "files", files[0].ID, "attachment.txt"), []byte("modified")); err != nil {
		t.Fatal(err)
	}
	if err := s.media.PutFile("chat", files[1], data); err != nil {
		t.Fatal(err)
	}
	item := queuedMessage{ID: "queued-file-0001", Files: files}
	v := &writeSession{box: outbox{Items: []queuedMessage{item}}, owner: owner, lease: "lease", client: &stubWriter{}}
	s.writers["chat"] = v
	handler := s.Public()
	check := func(credential, body string, status int) {
		t.Helper()
		r := httptest.NewRequest("POST", origin+"/v1/sessions/chat/outbox/file", strings.NewReader(body))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: credential})
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != status {
			t.Fatalf("%s: got %d, want %d", body, w.Code, status)
		}
		if status == 200 && (w.Header().Get("Content-Type") != "application/octet-stream" || !bytes.Equal(w.Body.Bytes(), data)) {
			t.Fatal("file mismatch")
		}
	}
	const request = `{"lease":"lease","id":"queued-file-0001","index":1}`
	check(token, request, 200)
	check(token, request, 200) // Reading leaves the queue intact.
	check(other, request, 409)
	check(token, `{"lease":"old","id":"queued-file-0001","index":1}`, 409)
	check(token, `{"lease":"lease","id":"queued-file-0001"}`, 400)
	check(token, `{"lease":"lease","id":"queued-file-0001","index":-1}`, 400)
	check(token, `{"lease":"lease","id":"queued-file-0001","index":2}`, 409)
	check(token, `{"lease":"lease","id":"queued-file-0001","index":0}`, 404)
	v.delivering = item.ID
	check(token, request, 409)
	v.delivering = ""
	v.box.Items = nil
	check(token, request, 409)
	if err := s.p.allowPrompt(owner, false); err != nil {
		t.Fatal(err)
	}
	check(token, request, 403)
}

func TestCommandsWaitWithoutReservingBusyWriter(t *testing.T) {
	client := &stubWriter{}
	client.busy.Store(true)
	v := &writeSession{client: client, until: time.Now().Add(time.Hour)}
	s := &Server{writers: map[string]*writeSession{"chat": v}}
	for _, command := range []string{"/goal ship", " /review", "/compact", "/review-branch main", "/future-command arg", "/ status"} {
		v.box.Items = []queuedMessage{{ID: "cmd", Text: command, Mode: "steer", SendNow: true}}
		s.dispatch("chat", v)
		if v.operating || v.delivering != "" {
			t.Fatalf("%q reserved a busy writer", command)
		}
	}
	if (queuedMessage{Text: "/Users/alice/notes"}).waitsForIdle() {
		t.Fatal("a file path is not a slash command")
	}
}

type queuedSettingsWriter struct {
	stubWriter
	options []acp.Option
	changes []string
}

func (w *queuedSettingsWriter) Snapshot() (acp.Live, <-chan struct{}) {
	return acp.Live{Options: w.options}, nil
}

func (w *queuedSettingsWriter) Configure(id, value string) error {
	w.changes = append(w.changes, id)
	for i, option := range w.options {
		if option.ID == id {
			w.options[i].Current = value
		}
	}
	if id == "model" {
		w.options = append(w.options, acp.Option{ID: "reasoning_effort", Current: "low", Choices: []acp.Choice{{Value: "high"}}})
	}
	return nil
}

func TestQueuedSettingsOnlyApplyBeforeTheirPrompt(t *testing.T) {
	for _, speed := range []string{"on", "unsupported"} {
		client := &queuedSettingsWriter{options: []acp.Option{
			{ID: "model", Current: "A", Choices: []acp.Choice{{Value: "B"}}},
			{ID: "mode", Current: "read-only", Choices: []acp.Choice{{Value: "workspace-write"}}},
			{ID: "fast-mode", Current: "off", Choices: []acp.Choice{{Value: "on"}}},
		}}
		m := queuedMessage{ID: "later", Mode: "queue", Text: "hello", Settings: map[string]string{
			"model": "B", "reasoning_effort": "high", "fast-mode": speed, "mode": "workspace-write",
		}}
		original := queuedMessage{ID: "first", Mode: "queue", Text: "hello"}
		if !m.waitsForIdle() || m.hash() == original.hash() {
			t.Fatal("settings must disable steering and participate in retry identity")
		}
		v := &writeSession{client: client, until: time.Now().Add(time.Hour),
			box: outbox{path: filepath.Join(t.TempDir(), "outbox.json"), Items: []queuedMessage{original, m}}}
		s := &Server{writers: map[string]*writeSession{"chat": v}}
		s.deliver("chat", v, original)
		s.dispatch("chat", v)
		if v.operating || client.calls != 1 || len(client.changes) != 0 {
			t.Fatal("later settings affected an earlier turn")
		}
		client.busy.Store(false)
		s.deliver("chat", v, m)
		if speed == "unsupported" {
			if client.calls != 1 || len(v.box.Items) != 1 || !v.box.Items[0].Failed || !v.box.Items[0].SettingsFailed {
				t.Fatal("unsupported settings must leave the prompt unsent and editable")
			}
		} else if client.calls != 2 || len(v.box.Items) != 0 ||
			!reflect.DeepEqual(client.changes, []string{"model", "reasoning_effort", "fast-mode", "mode"}) {
			t.Fatal("incorrect per-prompt configuration", client.changes)
		}
	}
}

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

type failingPrompt struct {
	stubWriter
	err error
}

func (w *failingPrompt) Prompt(string, string) (string, error) { return "", w.err }

func TestDeliveryRetiresOnlyBrokenWriters(t *testing.T) {
	for _, tc := range []struct {
		err     error
		retired bool
	}{
		{acp.ProtocolError("invalid result"), true},
		{acp.RPCError(-32800), false},
	} {
		m := queuedMessage{ID: "request", Mode: "queue", Text: "hello"}
		v := &writeSession{client: &failingPrompt{err: tc.err}, stop: make(chan struct{}), operating: true,
			delivering: m.ID, box: outbox{path: filepath.Join(t.TempDir(), "outbox.json"), Items: []queuedMessage{m}}}
		s := &Server{writers: map[string]*writeSession{"chat": v}}
		s.deliver("chat", v, m)
		if (s.writers["chat"] == nil) != tc.retired || !v.box.Items[0].Failed || v.operating {
			t.Fatal("incorrect writer recovery after failed delivery")
		}
	}
}
