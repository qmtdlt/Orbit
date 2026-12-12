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
	"time"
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
	var b struct{ Token string }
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
	if device.PushToken != b.Token {
		device.PushToken = b.Token
		next[key] = device
		if err := p.save(next); err != nil {
			problem(w, 500, "无法保存通知设置")
			return
		}
	}
	send(w, 200, true)
}

func (s *Server) attachNotifications(id string, v *writeSession) {
	source, ok := v.client.(interface{ OnCompletion(func()) })
	if !ok || s.push == nil {
		return
	}
	source.OnCompletion(func() {
		s.p.mu.Lock()
		var token string
		for _, d := range s.p.devices {
			if d.ID == v.owner && d.CanPrompt && d.Until.After(time.Now()) {
				token = d.PushToken
				break
			}
		}
		s.p.mu.Unlock()
		if token == "" {
			return
		}
		if err := s.push.send(token, s.public, id); err != nil {
			log.Printf("Orbit 任务通知: %v", err)
		}
	})
}

func (p *pushProvider) send(token, origin, session string) error {
	payload, err := json.Marshal(map[string]any{
		"aps":    map[string]any{"alert": map[string]string{"title": "Orbit", "body": "本轮任务已结束，点按查看对话。"}, "sound": "default"},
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
