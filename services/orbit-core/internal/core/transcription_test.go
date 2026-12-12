package core

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

type transcriptionTransport func(*http.Request) (*http.Response, error)

func (f transcriptionTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestTranscription(t *testing.T) {
	const origin = "https://orbit.test"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, device, ok := s.p.claim(s.p.inviteNew(), "phone")
	if !ok || s.p.decide(device.ID, true) != nil {
		t.Fatal("pair")
	}
	handler := s.Public()
	clip := []byte("\x00\x00\x00\x18ftypM4A sample")
	post := func(ticket string, data []byte, want int) string {
		t.Helper()
		req := httptest.NewRequest("POST", origin+"/v1/transcriptions", bytes.NewReader(data))
		req.Header.Set("Origin", origin)
		req.Header.Set("Content-Type", "audio/mp4")
		req.AddCookie(&http.Cookie{Name: cookieName, Value: ticket})
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != want || strings.Contains(w.Body.String(), "private-value") {
			t.Fatalf("unexpected response %d: %s", w.Code, w.Body.String())
		}
		return strings.TrimSpace(w.Body.String())
	}
	post("", clip, 401)
	post(token, clip, 403)
	if err := s.p.allowPrompt(device.ID, true); err != nil {
		t.Fatal(err)
	}
	post(token, clip, 503)
	s.EnableTranscription("private-value")
	calls := 0
	status, text := 200, `{"text":"  提交到 GitHub  ","metadata":"private-value"}`
	s.transcriber.client.Transport = transcriptionTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.URL.String() != "https://api.openai.com/v1/audio/transcriptions" ||
			r.Method != http.MethodPost || r.Header.Get("Authorization") != "Bearer private-value" {
			t.Fatal("wrong provider request")
		}
		if err := r.ParseMultipartForm(1 << 20); err != nil {
			t.Fatal(err)
		}
		values := r.MultipartForm.Value
		if r.FormValue("model") != "gpt-transcribe" || !slices.Equal(values["languages[]"], []string{"zh", "en"}) ||
			!slices.Contains(values["keywords[]"], "Codex") {
			t.Fatal("incorrect transcription hints")
		}
		f, h, err := r.FormFile("file")
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		if data, err := io.ReadAll(f); err != nil || !bytes.Equal(data, clip) || h.Filename != "dictation.m4a" {
			t.Fatal("recording changed in transit")
		}
		return &http.Response{StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(text))}, nil
	})
	post(token, []byte("bad"), 400)
	if calls != 0 {
		t.Fatal("invalid recording reached the provider")
	}
	if got := post(token, clip, 200); got != `{"text":"提交到 GitHub"}` {
		t.Fatalf("unexpected transcript %q", got)
	}
	status, text = 401, `{"error":"private-value"}`
	post(token, clip, 502)
	status, text = 200, `{"text":"  "}`
	post(token, clip, 422)
	if err := s.p.allowPrompt(device.ID, false); err != nil {
		t.Fatal(err)
	}
	post(token, clip, 403)
	if calls != 3 {
		t.Fatalf("provider was called %d times", calls)
	}
}
