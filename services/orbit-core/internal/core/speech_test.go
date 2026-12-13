package core

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
)

func TestSpeechAudioEvents(t *testing.T) {
	collect := func(events ...string) ([]byte, error) {
		return collectSpeech(func() ([]byte, error) {
			if len(events) == 0 {
				return nil, io.EOF
			}
			data := events[0]
			events = events[1:]
			return []byte(data), nil
		})
	}
	const part = `{"type":"response.output_audio.delta","delta":"AQI="}`
	const done = `{"type":"response.done","response":{"status":"completed"}}`
	audio, err := collect(`{"type":"session.created"}`, part, `{"type":"response.output_audio_transcript.delta","delta":"你好"}`, part, done)
	if err != nil || len(audio) != 48 || string(audio[:4]) != "RIFF" || string(audio[8:12]) != "WAVE" ||
		binary.LittleEndian.Uint32(audio[24:]) != 24000 || binary.LittleEndian.Uint32(audio[40:]) != 4 ||
		!bytes.Equal(audio[44:], []byte{1, 2, 1, 2}) {
		t.Fatalf("invalid WAV: %x %v", audio, err)
	}
	for _, events := range [][]string{
		{done}, {part}, {part, `{"type":"response.done","response":{"status":"incomplete"}}`},
		{`{"type":"response.output_audio.delta","delta":"!"}`, done},
	} {
		if audio, err := collect(events...); err == nil || audio != nil {
			t.Fatal("returned incomplete audio")
		}
	}
	if _, err := collect(part, `{"type":"response.done","response":{"status":"failed","status_details":{"error":{"code":"insufficient_quota"}}}}`); !errors.Is(err, errSpeechLimit) {
		t.Fatal("missed response quota error")
	}
	if _, err := collect(`{"type":"error","error":{"code":"invalid_api_key"}}`); !errors.Is(err, errSpeechAccess) {
		t.Fatal("missed credential error")
	}
}

func TestSpeechPermissionAndBillingBoundary(t *testing.T) {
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
	post := func(ticket, body string, want int) {
		t.Helper()
		req := httptest.NewRequest("POST", origin+"/v1/speech", strings.NewReader(body))
		req.Header.Set("Origin", origin)
		req.Header.Set("Content-Type", "application/json")
		req.AddCookie(&http.Cookie{Name: cookieName, Value: ticket})
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != want || strings.Contains(w.Body.String(), "private-value") {
			t.Fatalf("unexpected response %d: %s", w.Code, w.Body.String())
		}
	}
	const valid = `{"text":"你好","voice":"marin"}`
	post("", valid, 401)
	post(token, valid, 403)
	if err := s.p.allowPrompt(device.ID, true); err != nil {
		t.Fatal(err)
	}
	post(token, valid, 503)
	s.EnableSpeech("private-value")
	calls := 0
	s.speech.client.Transport = transcriptionTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.URL.String() != "https://api.openai.com/v1/realtime?model=gpt-realtime-2.1-mini" ||
			r.Header.Get("Authorization") != "Bearer private-value" {
			t.Fatal("wrong handshake")
		}
		return &http.Response{StatusCode: 401, Header: make(http.Header), Body: io.NopCloser(strings.NewReader("private-value"))}, nil
	})
	post(token, `{"text":"你好","voice":"custom"}`, 400)
	post(token, `{"text":"你好","voice":"marin","model":"custom"}`, 400)
	post(token, `{"text":"  ","voice":"cedar"}`, 400)
	post(token, `{"text":"`+strings.Repeat("你", 513)+`","voice":"cedar"}`, 400)
	post(token, valid, 502)
	if calls != 1 {
		t.Fatalf("unexpected billable attempts: %d", calls)
	}
}
