package core

import (
	"bytes"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"os"
	"regexp"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type pushProvider struct {
	endpoint string
	client   *http.Client
}

func loadPushProvider() (*pushProvider, error) {
	cert, key := os.Getenv("ORBIT_APNS_CERT"), os.Getenv("ORBIT_APNS_KEY")
	if cert == "" && key == "" {
		return nil, nil
	}
	pair, err := tls.LoadX509KeyPair(cert, key)
	if err != nil {
		return nil, errors.New("无法加载 ORBIT_APNS_CERT / ORBIT_APNS_KEY 指定的推送证书和私钥")
	}
	endpoint := "https://api.push.apple.com"
	switch os.Getenv("ORBIT_APNS_ENV") {
	case "development":
		endpoint = "https://api.sandbox.push.apple.com"
	case "", "production":
	default:
		return nil, errors.New("ORBIT_APNS_ENV must be development or production")
	}
	transport := &http.Transport{ForceAttemptHTTP2: true, TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{pair}}}
	return &pushProvider{endpoint, &http.Client{Transport: transport, Timeout: 15 * time.Second}}, nil
}

func (s *Server) registerPush(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Token   string
		Details bool
	}
	if !body(w, r, &b) {
		return
	}
	if b.Token != "" {
		if s.push == nil {
			problem(w, 503, "电脑尚未配置 Apple 推送")
			return
		}
		raw, err := hex.DecodeString(b.Token)
		if err != nil || len(raw) < 16 || len(raw) > 256 {
			problem(w, 400, "无效的推送标识")
			return
		}
	}
	cookie, _ := r.Cookie(cookieName)
	p := s.p
	p.mu.Lock()
	defer p.mu.Unlock()
	next := p.live()
	key := digest(cookie.Value)
	device, ok := next[key]
	if !ok {
		problem(w, 401, "请重新配对")
		return
	}
	details := b.Token != "" && b.Details
	if device.PushToken != b.Token || device.PushDetails != details {
		device.PushToken = b.Token
		device.PushDetails = details
		next[key] = device
		if err := p.save(next); err != nil {
			problem(w, 500, "无法保存通知设置")
			return
		}
	}
	send(w, 200, true)
}

func (s *Server) attachNotifications(id string, v *writeSession) {
	source, ok := v.client.(interface{ OnCompletion(func(acp.Completion)) })
	if !ok || s.push == nil {
		return
	}
	source.OnCompletion(func(turn acp.Completion) {
		s.p.mu.Lock()
		var owner Device
		for _, d := range s.p.devices {
			if d.ID == v.owner && d.CanPrompt && d.Until.After(time.Now()) {
				owner = d
				break
			}
		}
		s.p.mu.Unlock()
		if owner.PushToken == "" {
			return
		}
		alert := map[string]string{"title": "Orbit", "body": "本轮任务已结束，点按查看对话。"}
		if owner.PushDetails {
			alert["title"], alert["subtitle"] = s.pushLabels(id)
			alert["body"] = pushBody(turn)
		}
		if err := s.push.send(owner.PushToken, s.public, id, alert); err != nil {
			log.Printf("Orbit 任务通知: %v", err)
		}
	})
}

func (s *Server) pushLabels(id string) (string, string) {
	row := history.Session{ID: id}
	s.writeMu.Lock()
	for _, c := range s.creates {
		if c.row.ID == id {
			row = c.row
			break
		}
	}
	s.writeMu.Unlock()
	project, title := "", row.Title
	if labels, ok := s.archive.(interface {
		CachedLabels(history.Session) (string, string)
	}); ok {
		project, title = labels.CachedLabels(row)
	}
	title = pushText(title, 32)
	if title == "" || title == "新会话" || title == "未命名会话" {
		title = "对话 " + digest(id)[:6]
	}
	source := "Codex"
	if strings.HasPrefix(id, "agy-") {
		source = "Antigravity"
	}
	if project = pushText(project, 18); project != "" {
		source += " · " + project
	}
	return source, title
}

var pushLink = regexp.MustCompile(`!?\[([^\]\n]*)\]\([^\n)]*\)`)

func pushText(text string, limit int) string {
	text = strings.Join(strings.Fields(text), " ")
	runes := []rune(text)
	if len(runes) > limit {
		return string(runes[:limit]) + "…"
	}
	return text
}

func pushBody(turn acp.Completion) string {
	switch turn.Outcome {
	case "stopped":
		return "本轮已停止。"
	case "failed":
		return "本轮执行失败，点按查看详情。"
	case "completed":
		// Use only the assistant's reply, never tool output or thoughts.
		text, _, _ := strings.Cut(turn.Reply, "<oai-mem-citation>")
		text, _, _ = strings.Cut(text, "```")
		text = pushLink.ReplaceAllString(text, "$1")
		text = strings.NewReplacer("**", "", "`", "", "__", "").Replace(text)
		if excerpt := pushText(strings.TrimLeft(text, " \t\r\n#>-*"), 100); excerpt != "" {
			return excerpt
		}
		return "本轮已完成，点按查看对话。"
	default:
		return "本轮任务已结束，点按查看对话。"
	}
}

func (p *pushProvider) send(token, origin, session string, alert map[string]string) error {
	payload, err := json.Marshal(map[string]any{
		"aps":    map[string]any{"alert": alert, "sound": "default"},
		"origin": origin, "session": session,
	})
	if err != nil {
		return err
	}
	req, err := http.NewRequest("POST", p.endpoint+"/3/device/"+token, bytes.NewReader(payload))
	if err != nil {
		return errors.New("无法创建推送请求")
	}
	req.Header.Set("apns-topic", "com.qmtdlt.OrbitMobile")
	req.Header.Set("apns-push-type", "alert")
	req.Header.Set("apns-priority", "10")
	resp, err := p.client.Do(req)
	if err != nil {
		return errors.New("连接 Apple 推送服务失败")
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return errors.New("Apple 推送返回 " + resp.Status)
	}
	return nil
}
