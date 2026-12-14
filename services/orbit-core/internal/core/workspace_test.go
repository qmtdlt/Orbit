package core

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"
)

func TestWorkspaceTrustAndRevocation(t *testing.T) {
	const origin = "https://orbit.example"
	const admin = "127.0.0.1:47822"
	file := filepath.Join(t.TempDir(), "devices.json")
	start := func() *Server {
		s, err := New(nil, file, origin, admin)
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	server := start()
	owner, request, ok := server.p.claim(server.p.inviteNew(), "iPhone")
	if !ok || server.p.decide(request.ID, true) != nil {
		t.Fatal("initial pairing")
	}
	host := server.p.space.hostID
	newKey := func() (string, ed25519.PrivateKey) {
		pub, key, err := ed25519.GenerateKey(rand.Reader)
		if err != nil {
			t.Fatal(err)
		}
		return base64.StdEncoding.EncodeToString(pub), key
	}
	root, signer := newKey()
	member, client := newKey()
	snapshot := func(revision int, include bool) signedRoster {
		clients := []workspaceMember{}
		if include {
			clients = append(clients, workspaceMember{Key: member, Name: "iPad", Prompt: true})
		}
		data, err := json.Marshal(map[string]any{"revision": revision, "root": root, "clients": clients, "hosts": []map[string]string{{"id": host, "nickname": "Mac"}}})
		if err != nil {
			t.Fatal(err)
		}
		return signedRoster{data, ed25519.Sign(signer, data)}
	}
	post := func(path, token string, payload any, want int) map[string]any {
		t.Helper()
		h, url := server.Public(), origin
		if path == "/workspace" {
			h, url = server.Admin(), "http://"+admin
		}
		data, err := json.Marshal(payload)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(http.MethodPost, url+path, bytes.NewReader(data))
		req.Header.Set("Origin", url)
		if token != "" {
			req.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != want {
			t.Fatalf("%s: got %d, want %d", path, w.Code, want)
		}
		var result map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &result)
		return result
	}
	initial := snapshot(1, false)
	post("/v1/workspace", owner, map[string]any{"enroll": true, "envelope": initial}, 200)
	post("/workspace/claim", "", map[string]string{"key": member}, 403)
	id := server.p.workspaceStatus()["id"]
	post("/workspace", "", map[string]any{"id": id, "approve": true}, 200)
	grant := snapshot(2, true)
	claim := func() map[string]any {
		challenge := post("/workspace/claim", "", map[string]string{"key": member}, 200)
		n := challenge["nonce"].(string)
		return map[string]any{"key": member, "nonce": n, "envelope": grant,
			"proof": ed25519.Sign(client, []byte("orbit-claim-v1:"+host+":"+root+":"+n))}
	}
	bad := claim()
	bad["proof"] = []byte("invalid")
	post("/workspace/claim", "", bad, 403)
	attempt := claim()
	issued := post("/workspace/claim", "", attempt, 200)
	ticket := issued["ticket"].(string)
	post("/workspace/claim", "", attempt, 403)
	if d, ok := server.p.device(ticket); !ok || d.CanPrompt || d.ID == request.ID || ticket == owner {
		t.Fatal("new client must have independent read-only credentials")
	}
	readName := func(token string, want computerName) {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, origin+"/v1/workspace", nil)
		req.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		w := httptest.NewRecorder()
		server.Public().ServeHTTP(w, req)
		var response struct {
			Revision     int64
			ComputerName computerName
		}
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &response) != nil || response.Revision != 2 || response.ComputerName != want {
			t.Fatalf("wrong name or roster version: %+v", response)
		}
	}
	if issued["computerName"].(map[string]any)["nickname"] != "Mac" {
		t.Fatal("missing pre-upgrade nickname on first claim")
	}
	rename := func(token, target, nickname string, version int64, want int) {
		t.Helper()
		post("/v1/workspace", token, map[string]any{"envelope": grant,
			"rename": computerName{Host: target, Version: version, Nickname: nickname}}, want)
	}
	rename(ticket, "other", "bad", 0, 409)
	rename(ticket, host, "bad\nname", 0, 400)
	readName(ticket, computerName{host, 0, "Mac"})
	rename(ticket, host, "  办公电脑  ", 0, 200)
	rename(ticket, host, "办公电脑", 0, 200)
	readName(owner, computerName{host, 1, "办公电脑"})
	server = start()
	rename(owner, host, "过期的离线修改", 0, 200)
	readName(ticket, computerName{host, 1, "办公电脑"})
	rename(owner, host, "", 1, 200)
	readName(ticket, computerName{host, 2, ""})
	if d, ok := server.p.device(ticket); !ok || d.CanPrompt || d.CanManage {
		t.Fatal("rename changed member access")
	}
	tampered := snapshot(3, false)
	tampered.Payload = grant.Payload
	post("/v1/workspace", ticket, map[string]any{"envelope": tampered}, 400)
	post("/v1/workspace", owner, map[string]any{"envelope": snapshot(3, false)}, 200)
	server = start()
	if server.p.space.hostID != host || server.p.valid(ticket) || !server.p.valid(owner) {
		t.Fatal("restart lost identity or revocation")
	}
	rename(ticket, host, "invalid", 2, 401)
	post("/workspace/claim", "", claim(), 403)
	post("/workspace", "", map[string]any{"id": request.ID, "disconnect": true}, 200)
	post("/workspace/claim", "", map[string]string{"key": member}, 403)
}

func TestPairOnceAndManageFromPhone(t *testing.T) {
	const origin = "https://orbit.example"
	const admin = "127.0.0.1:47822"
	file := filepath.Join(t.TempDir(), "devices.json")
	s, err := New(nil, file, origin, admin)
	if err != nil {
		t.Fatal(err)
	}
	post := func(path, token string, fields map[string]any, want int) []byte {
		t.Helper()
		h, url := s.Public(), origin
		if path == "/decision" || path == "/workspace" || path == "/management" {
			h, url = s.Admin(), "http://"+admin
		}
		data, err := json.Marshal(fields)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(http.MethodPost, url+path, bytes.NewReader(data))
		req.Header.Set("Origin", url)
		if token != "" {
			req.AddCookie(&http.Cookie{Name: cookieName, Value: token})
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != want {
			t.Fatalf("%s: got %d, want %d", path, w.Code, want)
		}
		return w.Body.Bytes()
	}
	owner, pending, _ := s.p.claim(s.p.inviteNew(), "phone")
	post("/decision", "", map[string]any{"id": pending.ID, "approve": true, "prompt": true, "manage": true}, 200)
	manager, ok := s.p.device(owner)
	if !ok || !manager.CanManage || !manager.CanPrompt || manager.Grant == "" || !manager.CanShare {
		t.Fatal("missing permissions at first approval")
	}
	other, second, _ := s.p.claim(s.p.inviteNew(), "other")
	post("/decision", "", map[string]any{"id": second.ID, "approve": true}, 200)
	post("/v1/access", other, map[string]any{"id": second.ID, "allow": true}, 403)
	post("/v1/access", owner, map[string]any{"id": manager.ID, "revoke": true}, 403)
	list := post("/v1/access", owner, map[string]any{"id": second.ID, "allow": true}, 200)
	if bytes.Contains(list, []byte(manager.Grant)) {
		t.Fatal("leaked grant")
	}
	if d, _ := s.p.device(other); !d.CanPrompt || d.CanManage {
		t.Fatal("wrong remote permissions")
	}
	pub, key, _ := ed25519.GenerateKey(rand.Reader)
	root := base64.StdEncoding.EncodeToString(pub)
	memberPub, memberPrivate, _ := ed25519.GenerateKey(rand.Reader)
	member := base64.StdEncoding.EncodeToString(memberPub)
	host := s.p.space.hostID
	sign := func(n int, prompt bool, mode ...string) signedRoster {
		var access map[string]string
		if len(mode) > 0 {
			access = map[string]string{host: mode[0]}
		}
		payload, err := json.Marshal(map[string]any{"root": root, "revision": n, "hosts": []map[string]string{{"id": host}},
			"ownerDeviceKind": "iphone",
			"clients":         []workspaceMember{{Name: "iPad", Key: member, Prompt: prompt, Access: access, DeviceKind: "ipad"}}})
		if err != nil {
			t.Fatal(err)
		}
		return signedRoster{payload, ed25519.Sign(key, payload)}
	}
	bind := map[string]any{"enroll": true, "envelope": sign(1, true)}
	post("/v1/workspace", owner, bind, 403)
	bind["ownerProof"] = ed25519.Sign(key, []byte("orbit-rebind-v1:"+host+":"+digest(owner)))
	post("/v1/workspace", owner, bind, 200)
	if !s.p.space.trust.Prompt || s.p.space.trust.Owner != manager.ID {
		t.Fatal("missing automatic enrollment")
	}
	// An existing pairing must prove membership, but need not adopt a new credential.
	fields := map[string]any{"envelope": sign(1, true), "rename": computerName{Host: host, Nickname: "Mac"}}
	post("/v1/workspace", other, fields, 403)
	fields["memberKey"] = member
	fields["memberProof"] = ed25519.Sign(memberPrivate, []byte("orbit-rebind-v1:"+host+":"+digest(other)))
	post("/v1/workspace", other, fields, 200)
	if d, ok := s.p.device(other); !ok || d.WorkspaceKey != "" || s.p.space.computerName().Nickname != "Mac" {
		t.Fatal("verified independent pairing did not rename in place")
	}
	// Rejection is terminal for this request, including retries from either side.
	rejectedID := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{1}, 32))
	reject := map[string]any{"action": "reject", "id": rejectedID}
	request := map[string]any{"id": rejectedID, "request": make([]byte, 60)}
	post("/v1/workspace/invite", owner, map[string]any{"action": "open", "id": rejectedID}, 200)
	post("/v1/workspace/invite", owner, reject, 409)
	post("/workspace/invite", "", request, 200)
	post("/v1/workspace/invite", other, reject, 403)
	post("/workspace/invite", "", request, 200)
	post("/v1/workspace/invite", owner, reject, 200)
	post("/v1/workspace/invite", owner, reject, 200)
	post("/v1/workspace/invite", owner, map[string]any{"action": "open", "id": rejectedID}, 410)
	post("/v1/workspace/invite", owner, map[string]any{"action": "poll", "id": rejectedID}, 410)
	post("/v1/workspace/invite", owner, map[string]any{"action": "reply", "id": rejectedID, "reply": make([]byte, 100)}, 409)
	post("/workspace/invite", "", map[string]any{"id": rejectedID, "request": make([]byte, 61)}, 409)
	var denied struct{ Error string }
	if json.Unmarshal(post("/workspace/invite", "", request, 410), &denied) != nil || denied.Error != "管理端已拒绝加入申请，请重新获取邀请。" {
		t.Fatal("requester did not receive the rejection")
	}

	id := base64.StdEncoding.EncodeToString(make([]byte, 32))
	open := map[string]any{"action": "open", "id": id}
	post("/v1/workspace/invite", other, open, 403)
	post("/v1/workspace/invite", owner, open, 200)
	first := map[string]any{"id": id, "request": make([]byte, 60)}
	post("/workspace/invite", "", first, 200)
	post("/v1/workspace/invite", owner, reject, 410)
	post("/workspace/invite", "", map[string]any{"id": id, "request": make([]byte, 61)}, 409)
	post("/v1/workspace/invite", owner, map[string]any{"action": "reply", "id": id, "reply": make([]byte, 100)}, 200)
	post("/v1/workspace/invite", owner, map[string]any{"action": "reject", "id": id}, 409)
	var response struct{ Reply []byte }
	if json.Unmarshal(post("/workspace/invite", "", first, 200), &response) != nil || len(response.Reply) != 100 {
		t.Fatal("retry did not receive reply")
	}
	s.p.space.invite.until = time.Now().Add(-time.Second)
	post("/workspace/invite", "", first, 410)
	client := Device{ID: "tablet", Name: "iPad", Until: time.Now().Add(lifetime), CanPrompt: true, Grant: "original"}
	s.p.devices[digest("ipad")] = client
	adopt := map[string]any{"envelope": sign(1, true), "adopt": true, "memberKey": member,
		"memberProof": ed25519.Sign(memberPrivate, []byte("orbit-adopt-v1:"+host+":"+root+":"+digest(other)))}
	post("/v1/workspace", "ipad", adopt, 403)
	if d, _ := s.p.device("ipad"); d.WorkspaceKey != "" {
		t.Fatal("wrong ticket proof migrated device")
	}
	adopt["memberProof"] = ed25519.Sign(memberPrivate, []byte("orbit-adopt-v1:"+host+":"+root+":"+digest("ipad")))
	post("/v1/workspace", "ipad", adopt, 200)
	post("/v1/workspace", "ipad", adopt, 200)
	s, err = New(nil, file, origin, admin)
	if err != nil {
		t.Fatal(err)
	}
	if d, ok := s.p.device("ipad"); !ok || d.WorkspaceKey != member || d.ID != client.ID || d.Grant != "original" {
		t.Fatal("pairing did not survive adoption and restart")
	}
	// Only the workspace owner and bound member should get a platform from the roster.
	state := httptest.NewRecorder()
	s.Admin().ServeHTTP(state, httptest.NewRequest(http.MethodGet, "http://"+admin+"/state", nil))
	var page struct {
		Devices []struct{ ID, DeviceKind string }
	}
	if state.Code != 200 || json.Unmarshal(state.Body.Bytes(), &page) != nil {
		t.Fatal("cannot read admin device list")
	}
	kinds := map[string]string{}
	for _, device := range page.Devices {
		kinds[device.ID] = device.DeviceKind
	}
	if kind, ok := kinds[second.ID]; !ok || kind != "" || kinds[manager.ID] != "iphone" || kinds[client.ID] != "ipad" {
		t.Fatal("admin device icons must match workspace bindings")
	}
	post("/v1/workspace", owner, map[string]any{"envelope": sign(2, false)}, 200)
	if d, ok := s.p.device("ipad"); !ok || d.CanPrompt || d.Grant != "" {
		t.Fatal("downgrade must preserve reading only")
	}
	post("/v1/workspace", owner, map[string]any{"envelope": sign(3, true)}, 200)
	if d, ok := s.p.device("ipad"); !ok || !d.CanPrompt || d.Grant == "" || d.Grant == "original" {
		t.Fatal("upgrade must rotate grant")
	}
	post("/v1/workspace", owner, map[string]any{"envelope": sign(4, true, "read")}, 200)
	if d, ok := s.p.device("ipad"); !ok || d.CanPrompt {
		t.Fatal("read exception must override default")
	}
	post("/v1/workspace", owner, map[string]any{"envelope": sign(5, false, "prompt")}, 200)
	if d, ok := s.p.device("ipad"); !ok || !d.CanPrompt {
		t.Fatal("prompt exception must override default")
	}
	post("/v1/workspace", owner, map[string]any{"envelope": sign(6, false, "inherit")}, 200)
	if d, ok := s.p.device("ipad"); !ok || d.CanPrompt {
		t.Fatal("inherit must use default")
	}
	post("/v1/workspace", owner, map[string]any{"envelope": sign(7, true, "unknown")}, 400)
	if err := s.p.allowPrompt(client.ID, false); err != nil {
		t.Fatal(err)
	}
	post("/v1/access", owner, map[string]any{"id": client.ID, "allow": true}, 403)
	post("/v1/workspace", owner, map[string]any{"envelope": sign(7, true, "prompt")}, 200)
	if d, ok := s.p.device("ipad"); !ok || d.CanPrompt {
		t.Fatal("local permission override lost")
	}
	post("/v1/workspace", owner, map[string]any{"envelope": sign(8, true, "deny")}, 200)
	if s.p.valid("ipad") || s.p.space.permits(member) || !s.p.valid(other) {
		t.Fatal("deny must apply only to this member")
	}
	post("/v1/workspace", owner, map[string]any{"envelope": sign(9, true)}, 200)
	if !s.p.space.permits(member) || s.p.valid("ipad") {
		t.Fatal("restoring access requires a fresh claim")
	}
	post("/management", "", map[string]any{"id": manager.ID, "allow": false}, 200)
	post("/v1/access", owner, map[string]any{"id": second.ID, "revoke": true}, 403)
	post("/workspace", "", map[string]any{"id": manager.ID, "disconnect": true}, 200)
	post("/v1/workspace", owner, bind, 200)
	if s.p.space.trust.Owner != "" {
		t.Fatal("disconnected workspace silently re-enrolled")
	}
}

func TestRenewOnlyContinuousWorkspaceGrant(t *testing.T) {
	s, _, _ := recoveryServer(t)
	pub, private, _ := ed25519.GenerateKey(rand.Reader)
	root, signer, _ := ed25519.GenerateKey(rand.Reader)
	key := base64.StdEncoding.EncodeToString(pub)
	rootID := base64.StdEncoding.EncodeToString(root)
	host := s.p.space.hostID
	data, _ := json.Marshal(map[string]any{"root": rootID, "revision": 1,
		"clients": []workspaceMember{{Key: key, Name: "Mac", Prompt: true}},
		"hosts":   []map[string]string{{"id": host}}})
	envelope := signedRoster{data, ed25519.Sign(signer, data)}
	roster, ok := envelope.verify()
	if !ok || s.p.saveWorkspace(workspaceTrust{Owner: "owner", Prompt: true, Envelope: envelope, roster: roster}) != nil {
		t.Fatal("unable to initialize workspace")
	}
	claim := func(binding string) (string, string) {
		t.Helper()
		nonce := secret(24)
		s.p.space.challenges = map[string]time.Time{nonce: time.Now().Add(time.Minute)}
		body, _ := json.Marshal(map[string]any{"key": key, "nonce": nonce, "envelope": envelope,
			"proof":           ed25519.Sign(private, []byte("orbit-claim-v1:"+host+":"+rootID+":"+nonce)),
			"previousBinding": binding})
		req := httptest.NewRequest("POST", recoveryOrigin+"/workspace/claim", bytes.NewReader(body))
		req.Header.Set("Origin", recoveryOrigin)
		rec := httptest.NewRecorder()
		s.Public().ServeHTTP(rec, req)
		var reply struct{ Ticket, RenewedFrom string }
		if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &reply) != nil || reply.Ticket == "" {
			t.Fatal("claim failed", rec.Code)
		}
		return reply.Ticket, reply.RenewedFrom
	}
	expire := func(ticket string) {
		t.Helper()
		d := s.p.devices[digest(ticket)]
		d.Until = time.Now().Add(-time.Minute)
		s.p.devices[digest(ticket)] = d
		if err := s.p.save(s.p.live()); err != nil {
			t.Fatal(err)
		}
		restarted, err := New(nil, s.p.path, recoveryOrigin, "localhost")
		if err != nil {
			t.Fatal(err)
		}
		s = restarted
		if s.p.valid(ticket) {
			t.Fatal("expired ticket authenticated")
		}
	}
	first, _ := claim("")
	d, _ := s.p.device(first)
	expire(first)
	if owners := s.p.outboxOwners(); len(owners) != 2 {
		t.Fatal("archive ignored the expired member's saved queue")
	}
	s.writers["still-open"] = &writeSession{owner: d.ID, box: outbox{path: s.outboxPath("still-open", d)}, until: time.Now().Add(-time.Second)}
	renewed, from := claim(digest(first))
	current, ok := s.p.device(renewed)
	if from != digest(first) || !ok || current.ID != d.ID || current.Grant != d.Grant || renewed == first {
		t.Fatal("lost data ownership on expiry")
	}
	if !s.writers["still-open"].until.Equal(current.Until) {
		t.Fatal("expired writer cannot dispatch after renewal")
	}
	delete(s.writers, "still-open")
	retry, from := claim(digest(first))
	if from != digest(first) || s.p.valid(renewed) || !s.p.valid(retry) {
		t.Fatal("lost claim response broke renewal")
	}
	if s.p.allowPrompt(d.ID, false) != nil || s.p.allowPrompt(d.ID, true) != nil {
		t.Fatal("cannot change grant")
	}
	expire(retry)
	fresh, from := claim(digest(retry))
	other, ok := s.p.device(fresh)
	if !ok || from != "" || other.ID == d.ID || other.Grant == d.Grant {
		t.Fatal("restored an interrupted grant")
	}
	if s.p.revoke(other.ID) != nil || s.p.valid(fresh) {
		t.Fatal("revocation failed")
	}
	if _, ok := s.p.renewal(digest(fresh), key); ok {
		t.Fatal("revoked membership remained renewable")
	}
}
