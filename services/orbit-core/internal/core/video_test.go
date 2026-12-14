package core

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"testing"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

func TestOriginalVideoUploadAndPrompt(t *testing.T) {
	const origin = "https://orbit.example"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	ticket, request, ok := s.p.claim(s.p.inviteNew(), "phone")
	if !ok || s.p.decide(request.ID, true) != nil || s.p.allowPrompt(request.ID, true) != nil {
		t.Fatal("pairing failed")
	}
	d, ok := s.p.device(ticket)
	if !ok {
		t.Fatal("paired device missing")
	}
	v := &writeSession{owner: d.ID, lease: "lease", client: &stubWriter{}, box: outbox{path: s.outboxPath("chat", d)}}
	s.writers["chat"] = v
	handler := s.Public()
	data := bytes.Repeat([]byte{0, 1, 255}, media.VideoChunkBytes/3+6)
	video := media.Video{ID: media.ID(data), Size: int64(len(data))}
	post := func(path string, body []byte, offset int, lease string, status int) []byte {
		t.Helper()
		r := httptest.NewRequest("POST", origin+"/v1/sessions/chat/"+path, bytes.NewReader(body))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: ticket})
		if path == "video" {
			r.Header.Set("Content-Type", "application/octet-stream")
			r.Header.Set("X-Orbit-Lease", lease)
			r.Header.Set("X-Orbit-SHA256", video.ID)
			r.Header.Set("X-Orbit-Size", strconv.Itoa(len(data)))
			r.Header.Set("X-Orbit-Index", "0")
			r.Header.Set("X-Orbit-Offset", strconv.Itoa(offset))
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != status {
			t.Fatalf("%s returned %d, expected %d", path, w.Code, status)
		}
		return w.Body.Bytes()
	}
	chunk := func(body []byte, offset, want int) {
		t.Helper()
		response := post("video", body, offset, "lease", 200)
		var ack struct{ Offset int }
		if err := json.Unmarshal(response, &ack); err != nil || ack.Offset != want {
			t.Fatalf("offset = %d, want %d: %v", ack.Offset, want, err)
		}
	}
	prompt, err := json.Marshal(submission{Lease: "lease", RequestID: "video-upload-0001", Mode: "queue",
		Files: []media.FileUpload{{Name: "录屏.MOV", Video: &video}}})
	if err != nil {
		t.Fatal(err)
	}
	const split = media.VideoChunkBytes
	post("video", data[:1], 0, "stale", 409)
	post("video", data, 0, "lease", 413)
	chunk(nil, 0, 0)
	chunk(data[:split], 0, split)
	chunk(data[:split], 0, split)
	chunk(nil, 0, split)
	post("prompts", prompt, 0, "", 400)
	if len(v.box.Items) != 0 {
		t.Fatal("incomplete video was queued")
	}
	chunk(make([]byte, len(data)-split), split, len(data))
	post("prompts", prompt, 0, "", 400)
	chunk(nil, 0, 0) // A failed SHA-256 check must allow a clean retry.
	chunk(data[:split], 0, split)
	chunk(data[split:], split, len(data))
	post("prompts", prompt, 0, "", 202)
	post("prompts", prompt, 0, "", 202)
	if len(v.box.Items) != 1 || v.pendingWrites != 0 {
		t.Fatal("duplicate or pinned upload")
	}
	blocks, err := s.promptBlocks("chat", "key", v.box.Items[0])
	if err != nil || len(blocks) != 1 || blocks[0].Type != "resource_link" || blocks[0].Name != "录屏.MOV" {
		t.Fatalf("missing ACP attachment: %v", err)
	}
	var restored []byte
	for _, offset := range []int{0, split} {
		b, _ := json.Marshal(map[string]any{"lease": "lease", "id": "video-upload-0001", "index": 0, "offset": offset})
		restored = append(restored, post("outbox/file", b, 0, "", 200)...)
	}
	if !bytes.Equal(restored, data) {
		t.Fatal("queue edit changed video bytes")
	}
}
