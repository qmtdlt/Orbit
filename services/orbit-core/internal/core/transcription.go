package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"mime/multipart"
	"net/http"
	"strings"
	"time"
)

const maxRecordingBytes = 20 << 20

type speechProvider struct {
	key                string
	client             *http.Client
	transcriptionSlots chan struct{}
	readingSlots       chan struct{}
}

// EnableSpeech is called once before serving mobile requests.
func (s *Server) EnableSpeech(key string) {
	if key = strings.TrimSpace(key); key == "" {
		return
	}
	s.speech = &speechProvider{
		key:                key,
		transcriptionSlots: make(chan struct{}, 2),
		readingSlots:       make(chan struct{}, 2),
		client: &http.Client{
			Timeout:       75 * time.Second,
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
	}
}

func (s *Server) transcribe(w http.ResponseWriter, r *http.Request) {
	if _, ok := s.authorized(w, r); !ok {
		return
	}
	p := s.speech
	if p == nil {
		problem(w, 503, "电脑尚未配置语音转写。")
		return
	}
	if r.Header.Get("Content-Type") != "audio/mp4" {
		problem(w, 415, "请使用 M4A 录音。")
		return
	}
	if r.ContentLength > maxRecordingBytes {
		problem(w, 413, "录音超过 20 MiB。")
		return
	}
	if !waitForSlot(r.Context(), p.transcriptionSlots, w) {
		return
	}
	defer func() { <-p.transcriptionSlots }()
	_ = http.NewResponseController(w).SetReadDeadline(time.Now().Add(40 * time.Second))
	// Copy straight into the in-memory form. No audio files or conversation
	// history are written, and the phone cannot choose the provider or model.
	r.Body = http.MaxBytesReader(w, r.Body, maxRecordingBytes)
	req, err := transcriptionRequest(r.Context(), r.Body)
	if err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			problem(w, 413, "录音超过 20 MiB。")
		} else {
			problem(w, 400, "无法读取录音。")
		}
		return
	}
	// Permission may have been revoked during the upload.
	if _, ok := s.authorized(w, r); !ok {
		return
	}
	req.Header.Set("Authorization", "Bearer "+p.key)
	resp, err := p.client.Do(req)
	if err != nil {
		problem(w, 502, "电脑无法连接 OpenAI 转写服务。")
		return
	}
	defer resp.Body.Close()
	// Never pass through provider messages, credentials, or an upstream 401.
	// A mobile 401 tells the app to forget the pairing.
	switch resp.StatusCode {
	case http.StatusOK:
	case http.StatusUnauthorized, http.StatusForbidden:
		problem(w, 502, "电脑上的 OpenAI 密钥或模型权限不可用。")
		return
	case http.StatusTooManyRequests:
		problem(w, 503, "OpenAI 转写额度不足或请求过于频繁。")
		return
	default:
		problem(w, 502, "OpenAI 未能转写这段录音。")
		return
	}
	var result struct {
		Text string `json:"text"`
	}
	if json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&result) != nil {
		problem(w, 502, "转写服务返回了无效结果。")
		return
	}
	result.Text = strings.TrimSpace(result.Text)
	if result.Text == "" {
		problem(w, 422, "没有识别到语音。")
		return
	}
	if _, ok := s.authorized(w, r); ok {
		send(w, 200, result)
	}
}

func transcriptionRequest(ctx context.Context, audio io.Reader) (*http.Request, error) {
	var header [12]byte
	if _, err := io.ReadFull(audio, header[:]); err != nil || string(header[4:8]) != "ftyp" {
		return nil, errors.New("invalid M4A header")
	}
	var buf bytes.Buffer
	form := multipart.NewWriter(&buf)
	// Form fields are fixed; writes to bytes.Buffer cannot fail.
	_ = form.WriteField("model", "gpt-transcribe")
	_ = form.WriteField("languages[]", "zh")
	_ = form.WriteField("languages[]", "en")
	for _, term := range []string{"Orbit", "Codex", "Antigravity", "GitHub", "Tailscale", "SwiftUI", "OpenAI", "commit", "push"} {
		_ = form.WriteField("keywords[]", term)
	}
	file, err := form.CreateFormFile("file", "dictation.m4a")
	if err != nil {
		return nil, err
	}
	if _, err := io.Copy(file, io.MultiReader(bytes.NewReader(header[:]), audio)); err != nil {
		return nil, err
	}
	if err := form.Close(); err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://api.openai.com/v1/audio/transcriptions", &buf)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", form.FormDataContentType())
	return req, nil
}
