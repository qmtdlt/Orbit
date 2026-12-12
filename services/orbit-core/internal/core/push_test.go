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
)

type notifyingWriter struct {
	stubWriter
	completed func()
}

func (v *notifyingWriter) OnCompletion(f func()) { v.completed = f }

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
			APS             struct{ Alert struct{ Body string } }
		}
		if json.NewDecoder(r.Body).Decode(&payload) != nil || payload.Session != sid || payload.Origin != origin || payload.APS.Alert.Body == "" {
			t.Error("invalid notification destination or alert")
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
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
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
	register := func(ticket, token string) int {
		r := httptest.NewRequest("POST", origin+"/v1/push", strings.NewReader(`{"token":"`+token+`"}`))
		r.Header.Set("Origin", origin)
		r.AddCookie(&http.Cookie{Name: cookieName, Value: ticket})
		w := httptest.NewRecorder()
		s.Public().ServeHTTP(w, r)
		return w.Code
	}
	if register("invalid", token) != 401 || register(ticket, "invalid") != 400 || register(ticket, token) != 200 {
		t.Fatal("unexpected registration result")
	}
	writer := &notifyingWriter{}
	s.attachNotifications(sid, &writeSession{client: writer, owner: device.ID})
	writer.completed()
	if register(ticket, "") != 200 {
		t.Fatal("unregister")
	}
	writer.completed()
	if register(ticket, token) != 200 || s.p.revoke(device.ID) != nil {
		t.Fatal("revoke")
	}
	writer.completed()
	if deliveries != 1 {
		t.Fatalf("got %d deliveries", deliveries)
	}
}
