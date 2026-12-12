package core

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type notifyingWriter struct {
	stubWriter
	completed func(acp.Completion)
}

func (v *notifyingWriter) OnCompletion(f func(acp.Completion)) { v.completed = f }

type notificationArchive struct{ Archive }

func (notificationArchive) CachedLabels(row history.Session) (string, string) {
	return "Orbit", row.Title
}

func TestCompletionPushTargetsRegisteredOwner(t *testing.T) {
	const origin = "https://core.example"
	const sid = "test-session"
	token := strings.Repeat("ab", 32)
	deliveries := 0
	provider := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.ProtoMajor != 2 || len(r.TLS.PeerCertificates) != 1 || r.Method != "POST" || r.URL.Path != "/3/device/"+token || r.Header.Get("apns-topic") != "com.qmtdlt.OrbitMobile" || r.Header.Get("apns-push-type") != "alert" {
			t.Error("invalid provider request")
		}
		var payload struct {
			Session, Origin string
			APS             struct {
				Alert struct{ Title, Subtitle, Body string }
			}
		}
		if json.NewDecoder(r.Body).Decode(&payload) != nil || payload.Session != sid || payload.Origin != origin || payload.APS.Alert.Body == "" {
			t.Error("invalid notification destination or alert")
		}
		alert := payload.APS.Alert
		if deliveries == 1 {
			if alert.Title != "Codex · Orbit" || alert.Subtitle != "键盘优化" || alert.Body != "发送后收起键盘。尚未部署。" {
				t.Errorf("unexpected detailed notification: %+v", alert)
			}
		} else if alert.Title != "Orbit" || alert.Subtitle != "" || alert.Body != "本轮任务已结束，点按查看对话。" {
			t.Error("notification details were not opted in")
		}
		deliveries++
	}))
	provider.EnableHTTP2 = true
	provider.TLS = &tls.Config{ClientAuth: tls.RequireAnyClientCert}
	provider.StartTLS()
	defer provider.Close()

	pair := provider.TLS.Certificates[0]
	key, err := x509.MarshalPKCS8PrivateKey(pair.PrivateKey)
	if err != nil {
		t.Fatal(err)
	}
	for env, block := range map[string]*pem.Block{
		"ORBIT_APNS_CERT": {Type: "CERTIFICATE", Bytes: pair.Certificate[0]},
		"ORBIT_APNS_KEY":  {Type: "PRIVATE KEY", Bytes: key},
	} {
		path := filepath.Join(t.TempDir(), env)
		if err := os.WriteFile(path, pem.EncodeToMemory(block), 0600); err != nil {
			t.Fatal(err)
		}
		t.Setenv(env, path)
	}
	t.Setenv("ORBIT_APNS_ENV", "development")
	s, err := New(notificationArchive{}, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	if s.push.endpoint != "https://api.sandbox.push.apple.com" {
		t.Fatal("wrong development endpoint")
	}
	s.push.endpoint = provider.URL
	s.push.client.Transport.(*http.Transport).TLSClientConfig.RootCAs = provider.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs
	defer s.push.client.CloseIdleConnections()
	ticket, device, _ := s.p.claim(s.p.inviteNew(), "phone")
	if s.p.decide(device.ID, true) != nil || s.p.allowPrompt(device.ID, true) != nil {
		t.Fatal("pair")
	}
	register := func(ticket, token string, details bool) int {
		payload := map[string]any{"token": token}
		if details {
			payload["details"] = true
		}
		data, _ := json.Marshal(payload)
		r := httptest.NewRequest("POST", origin+"/v1/push", strings.NewReader(string(data)))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: ticket})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, r)
		return w.Code
	}
	if register("invalid", token, false) != 401 || register(ticket, "invalid", false) != 400 || register(ticket, token, false) != 200 {
		t.Fatal("unexpected registration result")
	}
	writer := &notifyingWriter{}
	s.creates["new"] = &creation{row: history.Session{ID: sid, Title: "键盘优化"}}
	s.attachNotifications(sid, &writeSession{client: writer, owner: device.ID})
	turn := acp.Completion{Outcome: "completed", Reply: "**发送后收起键盘**。尚未部署。"}
	writer.completed(turn)
	if register(ticket, token, true) != 200 {
		t.Fatal("enable details")
	}
	writer.completed(turn)
	if register(ticket, token, false) != 200 {
		t.Fatal("disable details")
	}
	writer.completed(turn)
	if register(ticket, "", false) != 200 {
		t.Fatal("unregister")
	}
	writer.completed(turn)
	if register(ticket, token, true) != 200 || s.p.revoke(device.ID) != nil {
		t.Fatal("revoke")
	}
	writer.completed(turn)
	if deliveries != 3 {
		t.Fatalf("got %d deliveries", deliveries)
	}
}

func TestPushBody(t *testing.T) {
	for _, tc := range []struct{ outcome, text, want string }{
		{"completed", "已更新[导航图标](/private/tmp/file.png)。\n\n尚未装机。", "已更新导航图标。 尚未装机。"},
		{"completed", strings.Repeat("好", 101), strings.Repeat("好", 100) + "…"},
		{"completed", "", "本轮已完成，点按查看对话。"},
		{"failed", "正在编译", "本轮执行失败，点按查看详情。"},
		{"stopped", "即将提交", "本轮已停止。"},
	} {
		if got := pushBody(acp.Completion{Outcome: tc.outcome, Reply: tc.text}); got != tc.want {
			t.Errorf("pushBody(%s) = %q, want %q", tc.outcome, got, tc.want)
		}
	}
}
