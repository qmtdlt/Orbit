package core

import (
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"path/filepath"
	"testing"
)

func TestLANPeerBoundary(t *testing.T) {
	listener := localListener{subnet: netip.MustParsePrefix("192.168.7.34/23")}
	for peer, allowed := range map[string]bool{
		"192.168.7.9": true, "::ffff:192.168.6.8": true,
		"192.168.5.9": false, "10.0.0.1": false, "100.64.0.1": false, "fd00::2": false,
	} {
		if listener.allows(netip.MustParseAddr(peer)) != allowed {
			t.Errorf("unexpected access decision for %s", peer)
		}
	}
}

func TestLANIdentityFollowsAddressChange(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state", "devices.json.lan-key")
	var pin string
	for _, ip := range []string{"192.168.7.34", "10.20.30.40"} {
		id, err := loadLANIdentity(path)
		if err != nil {
			t.Fatal(err)
		}
		if pin != "" && pin != id.pin {
			t.Fatal("identity changed on restart")
		}
		pin = id.pin
		cert, err := id.certificate(netip.MustParseAddr(ip))
		if err != nil {
			t.Fatal(err)
		}
		leaf, err := x509.ParseCertificate(cert.Certificate[0])
		if err != nil {
			t.Fatal(err)
		}
		if err := leaf.VerifyHostname(ip); err != nil {
			t.Fatal(err)
		}
		key := leaf.PublicKey.(*ecdsa.PublicKey)
		point := make([]byte, 65)
		point[0] = 4
		key.X.FillBytes(point[1:33])
		key.Y.FillBytes(point[33:])
		sum := sha256.Sum256(point)
		if pin != hex.EncodeToString(sum[:]) {
			t.Fatal("pin does not match the iOS uncompressed public key format")
		}
	}
}

func TestLANRoutes(t *testing.T) {
	const origin = "https://orbit.example:8443"
	s, err := New(nil, filepath.Join(t.TempDir(), "devices.json"), origin, "127.0.0.1:47822")
	if err != nil {
		t.Fatal(err)
	}
	s.lan.Store(&lanInfo{"pin", "47823", "192.168.7.34"})
	lan := s.mobileAPI(http.NewServeMux())
	call := func(h http.Handler, method, path, from, token string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, path, nil)
		r.Header.Set("Origin", from)
		if token != "" {
			r.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	for _, h := range []http.Handler{s.Public(), lan} {
		if w := call(h, "GET", "/orbit/ready", "", ""); w.Code != 204 || w.Body.Len() != 0 {
			t.Fatal("readiness must be available without a credential and return no metadata")
		}
	}
	for _, path := range []string{"/", "/mobile.js", "/state", "/invite", "/pair/request", "/pair/status"} {
		for _, method := range []string{"GET", "POST"} {
			if w := call(lan, method, path, origin, ""); w.Code != 404 {
				t.Errorf("LAN exposed %s %s: %d", method, path, w.Code)
			}
		}
	}
	if w := call(lan, "GET", "/v1/host", "", ""); w.Code != 401 {
		t.Fatal("LAN must require an approved ticket")
	}
	token, pending, ok := s.p.claim(s.p.inviteNew(), "phone")
	if !ok || s.p.decide(pending.ID, true) != nil {
		t.Fatal("could not approve phone")
	}
	w := call(lan, "GET", "/v1/host", "", token)
	var info map[string]string
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &info) != nil ||
		info["lanKey"] != "pin" || info["lanPort"] != "47823" || info["lanAddresses"] != "192.168.7.34" {
		t.Fatal("paired ticket or LAN metadata missing")
	}
	if w = call(lan, "POST", "/v1/push", "https://other.example", token); w.Code != 403 {
		t.Fatal("cross-origin request reached the API")
	}
}
