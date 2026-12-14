package core

import (
	"context"
	"embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
	qrcode "github.com/skip2/go-qrcode"
)

//go:embed web/*
var web embed.FS

const cookieName = "__Host-orbit-device"

type Archive interface {
	NewWriter(context.Context, string) (string, history.Writer, error)
	Catalog(context.Context) (*history.Catalog, error)
	HasSession(context.Context, string) (bool, error)
	ArchiveSession(context.Context, string) error
	Read(context.Context, string) ([]history.Message, error)
	Follow(context.Context, string, string) (history.Batch, error)
	OpenWriter(context.Context, string) (history.Writer, error)
}

// LauncherNotice is visible only on the loopback admin page.
type LauncherNotice struct {
	Message string `json:"message"`
	URL     string `json:"url"`
}

func (s *Server) SetLauncherNotice(notice LauncherNotice) {
	s.launcher.Store(&notice)
}

type Server struct {
	launcher     atomic.Pointer[LauncherNotice]
	gitSlots     chan struct{}
	usageSlots   chan struct{}
	usageKey     string
	resetMu      sync.Mutex
	projects     *history.ProjectStore
	push         *pushProvider
	speech       *speechProvider
	media        media.Store
	outboxDir    string
	archive      Archive
	p            *pairs
	public       string
	lan          atomic.Pointer[lanInfo]
	adminHost    string
	slots        chan struct{}
	catalogSlots chan struct{}
	archiveSlots chan struct{}
	outboxIO     map[string]chan struct{} // guarded by writeMu
	diskVersions map[string]string        // detached queues only, guarded by writeMu
	createSlots  chan struct{}
	writeMu      sync.Mutex
	writers      map[string]*writeSession
	archiving    map[string]bool
	creates      map[string]*creation
}

func New(archive Archive, stateFile, public, adminHost string) (*Server, error) {
	u, err := url.Parse(public)
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil || u.Path != "" || u.RawQuery != "" || u.Fragment != "" {
		return nil, errors.New("public URL must be an HTTPS origin")
	}
	p, err := loadPairs(stateFile)
	if err != nil {
		return nil, err
	}
	if err := p.loadWorkspace(); err != nil {
		return nil, err
	}
	dir := filepath.Dir(stateFile)
	projects, err := history.LoadProjectStore(filepath.Join(dir, "projects.json"))
	if err != nil {
		return nil, err
	}
	images := media.Store(filepath.Join(dir, "chat-images"))
	if dual, ok := archive.(*history.Agents); ok {
		dual.SetMedia(images)
		dual.SetProjects(projects)
	}
	if r, ok := archive.(*history.Reader); ok {
		r.Media = images
		r.Projects = projects
	}
	push, err := loadPushProvider()
	if err != nil {
		return nil, err
	}
	return &Server{gitSlots: make(chan struct{}, 2), usageSlots: make(chan struct{}, 2), projects: projects, push: push, media: images, outboxDir: filepath.Join(dir, "outbox"), archive: archive, p: p, public: public, adminHost: adminHost, slots: make(chan struct{}, 2), catalogSlots: make(chan struct{}, 2), archiveSlots: make(chan struct{}, 2), createSlots: make(chan struct{}, 2), writers: make(map[string]*writeSession), creates: make(map[string]*creation)}, nil
}

func send(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
func problem(w http.ResponseWriter, status int, msg string) {
	send(w, status, map[string]string{"error": msg})
}
func body(w http.ResponseWriter, r *http.Request, v any) bool {
	return readBody(w, r, v, 4096)
}
func readBody(w http.ResponseWriter, r *http.Request, v any, limit int64) bool {
	r.Body = http.MaxBytesReader(w, r.Body, limit)
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	if d.Decode(v) != nil || d.Decode(new(any)) != io.EOF {
		problem(w, 400, "请求格式无效")
		return false
	}
	return true
}
func secure(mux *http.ServeMux, origin, adminHost string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'self'; script-src 'self'; connect-src 'self'; img-src data: 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'")
		w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
		if adminHost != "" && r.Host != adminHost {
			problem(w, 403, "仅限本机管理页")
			return
		}
		if r.Method == "POST" && r.Header.Get("Origin") != origin {
			problem(w, 403, "来源校验失败")
			return
		}
		mux.ServeHTTP(w, r)
	})
}
func asset(name, mime string) http.HandlerFunc {
	data, err := web.ReadFile("web/" + name)
	if err != nil {
		panic(err)
	}
	return func(w http.ResponseWriter, r *http.Request) { w.Header().Set("Content-Type", mime); w.Write(data) }
}
func (s *Server) Admin() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /{$}", asset("admin.html", "text/html; charset=utf-8"))
	m.HandleFunc("GET /admin.css", asset("admin.css", "text/css"))
	m.HandleFunc("GET /orbit-mark.png", asset("orbit-mark.png", "image/png"))
	m.HandleFunc("GET /scan-qr-code.svg", asset("scan-qr-code.svg", "image/svg+xml"))
	m.HandleFunc("GET /admin.js", asset("admin.js", "text/javascript"))
	m.HandleFunc("GET /state", func(w http.ResponseWriter, r *http.Request) {
		devices, pending := s.p.state()
		send(w, 200, map[string]any{"devices": devices, "pending": pending, "public": s.public, "launcher": s.launcher.Load(), "workspace": s.p.workspaceStatus()})
	})
	m.HandleFunc("POST /workspace", s.workspaceDecision)
	m.HandleFunc("POST /invite", func(w http.ResponseWriter, r *http.Request) {
		// Clients send either an empty POST or an empty JSON object.
		if r.ContentLength != 0 && !body(w, r, &struct{}{}) {
			return
		}
		link := s.public + "/#pair=" + s.p.inviteNew()
		png, err := qrcode.Encode(link, qrcode.Medium, 256)
		if err != nil {
			problem(w, 500, "二维码生成失败")
			return
		}
		send(w, 200, map[string]string{"link": link, "image": "data:image/png;base64," + base64.StdEncoding.EncodeToString(png)})
	})
	m.HandleFunc("POST /decision", func(w http.ResponseWriter, r *http.Request) {
		var b struct {
			ID             string
			Approve        bool
			Prompt, Manage bool
		}
		if !body(w, r, &b) {
			return
		}
		if err := s.p.decideWithPermissions(b.ID, b.Approve, b.Prompt, b.Manage); err != nil {
			problem(w, 409, "确认失败，请刷新后重试")
			return
		}
		send(w, 200, true)
	})
	m.HandleFunc("POST /revoke", func(w http.ResponseWriter, r *http.Request) {
		var b struct{ ID string }
		if !body(w, r, &b) {
			return
		}
		s.writeMu.Lock()
		defer s.writeMu.Unlock()
		if err := s.p.revoke(b.ID); err != nil {
			problem(w, 409, "撤销失败，请刷新后重试")
			return
		}
		s.dropDeviceWriters(b.ID)
		s.stopInactiveWriters()
		send(w, 200, true)
	})
	m.HandleFunc("POST /prompt-permission", s.promptPermission)
	m.HandleFunc("POST /management", s.managementPermission)
	return secure(m, "http://"+s.adminHost, s.adminHost)
}
func (s *Server) Public() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /{$}", asset("mobile.html", "text/html; charset=utf-8"))
	m.HandleFunc("GET /style.css", asset("style.css", "text/css"))
	m.HandleFunc("GET /mobile.js", asset("mobile.js", "text/javascript"))
	m.HandleFunc("POST /pair/request", func(w http.ResponseWriter, r *http.Request) {
		var b struct{ Invite, Name string }
		if !body(w, r, &b) {
			return
		}
		token, req, ok := s.p.claim(b.Invite, b.Name)
		if !ok {
			problem(w, 403, "邀请已失效，请在电脑上生成新二维码")
			return
		}
		send(w, 200, map[string]string{"ticket": token, "code": req.Code})
	})
	m.HandleFunc("POST /pair/status", func(w http.ResponseWriter, r *http.Request) {
		var b struct{ Ticket string }
		if !body(w, r, &b) {
			return
		}
		if s.p.valid(b.Ticket) {
			http.SetCookie(w, &http.Cookie{Name: cookieName, Value: b.Ticket, Path: "/", Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode, MaxAge: int(lifetime.Seconds())})
			name, _ := os.Hostname()
			info := map[string]string{"status": "paired", "name": name, "os": runtime.GOOS}
			s.addLANInfo(info)
			send(w, 200, info)
			return
		}
		if s.p.waiting(b.Ticket) {
			send(w, 202, map[string]string{"status": "waiting"})
			return
		}
		problem(w, 403, "申请已过期或被拒绝，请重新扫码")
	})
	return s.mobileAPI(m)
}

// The LAN listener starts with an empty mux. Browser assets and pairing
// endpoints are only registered by Public on the loopback Serve backend.
func (s *Server) mobileAPI(m *http.ServeMux) http.Handler {
	m.HandleFunc("GET /orbit/ready", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})
	m.HandleFunc("POST /workspace/claim", s.workspaceClaim)
	m.HandleFunc("POST /workspace/invite", s.receiveInvitation)
	api := http.NewServeMux()
	api.HandleFunc("POST /v1/workspace/invite", s.manageInvitation)
	api.HandleFunc("POST /v1/workspace/quick-prompts", s.quickPromptTransfer)
	api.HandleFunc("GET /v1/access", s.remoteAccess)
	api.HandleFunc("GET /v1/access/policy", s.remoteAccess)
	api.HandleFunc("POST /v1/access", s.remoteAccess)
	api.HandleFunc("GET /v1/workspace", s.workspaceRevision)
	api.HandleFunc("POST /v1/workspace", s.syncWorkspace)
	api.HandleFunc("GET /v1/host", func(w http.ResponseWriter, r *http.Request) {
		name, _ := os.Hostname()
		cookie, _ := r.Cookie(cookieName)
		d, _ := s.p.device(cookie.Value)
		mode := "read-only"
		if d.CanPrompt {
			mode = "prompt"
		}
		push := "0"
		if s.push != nil {
			push = "1"
		}
		agent := "Codex"
		if _, ok := s.archive.(*history.Agents); ok {
			agent = "Codex · Antigravity"
		}
		info := map[string]string{"accountUsage": "1", "addProject": "1", "removeProject": "1", "sessionDefaults": "1", "completionPush": push, "name": name, "os": runtime.GOOS, "conversationIndex": "1", "agent": agent, "mobileProtocol": "2", "createSession": "1", "chatDelivery": "1", "queuedSettings": "1", "multiImage": "1", "chatFiles": "1", "outboxSendNow": "1", "outboxFile": "1", "htmlPreview": "1", "mode": mode, "deviceId": d.ID}
		info["chatAttachmentCount"] = strconv.Itoa(maxChatAttachmentCount)
		info["chatAttachmentBytes"] = strconv.Itoa(media.MaxAttachmentBytes)
		info["chatVideoChunks"] = "1"
		info["chatVideoBytes"] = strconv.Itoa(media.MaxVideoBytes)
		info["chatImageBytes"] = strconv.Itoa(media.MaxBytes)
		info["chatTextBytes"] = strconv.Itoa(maxChatTextBytes)
		info["slashCommands"] = "1"
		info["apiUsage"] = "1"
		info["gitChanges"] = "1"
		info["releaseWhenIdle"] = "1"
		info["writerStatus"] = "1"
		info["writeScope"] = "read"
		if d.CanPrompt {
			info["writeScope"] = digest("orbit-write-v1/" + d.ID + "/" + d.Grant)
		}
		info["workspaceHost"] = s.p.space.hostID
		info["workspaceNames"] = "1"
		info["workspaceOrder"] = "1"
		info["workspaceInvite"] = "1"
		info["quickPromptPull"] = "1"
		info["sessionFastMode"] = "1"
		info["unifiedAccess"] = "1"
		if status := s.p.workspaceStatus(); status["trusted"] == true && status["id"] == d.ID {
			info["workspaceOwner"] = "1"
			info["manageAccess"] = "workspace"
		}
		if d.CanManage {
			info["manageAccess"] = "1"
		}
		if d.CanShare {
			info["workspaceEnroll"] = "1"
		}
		info["pushDetails"] = "1"
		info["archiveCodexSession"] = "1"
		if s.speech != nil && d.CanPrompt {
			info["transcription"] = "1"
			info["speech"] = "1"
		}
		s.addLANInfo(info)
		send(w, 200, info)
	})
	api.HandleFunc("POST /v1/push", s.registerPush)
	api.HandleFunc("POST /v1/transcriptions", s.transcribe)
	api.HandleFunc("POST /v1/speech", s.readAloud)
	api.HandleFunc("GET /v1/usage/{provider}", s.accountUsage)
	api.HandleFunc("POST /v1/usage/codex/reset", s.resetCodexUsage)
	api.HandleFunc("GET /v1/conversations", s.library)
	api.HandleFunc("POST /v1/folders", s.browseFolders)
	api.HandleFunc("POST /v1/projects", s.addProject)
	api.HandleFunc("GET /v1/projects", s.library)
	api.HandleFunc("POST /v1/projects/{id}/remove", s.removeProject)
	api.HandleFunc("POST /v1/projects/{id}/html-preview", s.htmlPreview)
	api.HandleFunc("POST /v1/projects/{id}/git-changes", s.gitChanges)
	api.HandleFunc("GET /v1/projects/{id}/sessions", s.library)
	api.HandleFunc("POST /v1/projects/{id}/sessions", s.createSession)
	api.HandleFunc("GET /v1/sessions/{sid}/events", s.library)
	api.HandleFunc("POST /v1/sessions/{sid}/updates", s.library)
	api.HandleFunc("GET /v1/sessions/{sid}/writer", s.readWriter)
	api.HandleFunc("POST /v1/sessions/{sid}/archive", s.archiveSession)
	api.HandleFunc("POST /v1/sessions/{sid}/takeover", s.takeover)
	api.HandleFunc("POST /v1/sessions/{sid}/prompts", s.prompt)
	api.HandleFunc("POST /v1/sessions/{sid}/video", s.uploadVideo)
	api.HandleFunc("POST /v1/sessions/{sid}/goal", s.controlGoal)
	api.HandleFunc("POST /v1/sessions/{sid}/side", s.sideChat)
	api.HandleFunc("POST /v1/sessions/{sid}/outbox", s.editOutbox)
	api.HandleFunc("POST /v1/sessions/{sid}/outbox/file", s.outboxFile)
	api.HandleFunc("POST /v1/sessions/{sid}/reply-image", s.replyImage)
	api.HandleFunc("POST /v1/sessions/{sid}/stop", s.stopTurn)
	api.HandleFunc("GET /v1/sessions/{sid}/images/{image}", func(w http.ResponseWriter, r *http.Request) {
		data, err := s.media.Read(r.PathValue("sid"), r.PathValue("image"))
		if err != nil {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", http.DetectContentType(data))
		w.Write(data)
	})
	api.HandleFunc("POST /v1/sessions/{sid}/live", s.live)
	api.HandleFunc("POST /v1/sessions/{sid}/permission", s.permissionDecision)
	api.HandleFunc("POST /v1/sessions/{sid}/config", s.configure)
	api.HandleFunc("POST /v1/sessions/{sid}/plugins", s.plugins)
	api.HandleFunc("POST /v1/sessions/{sid}/release", s.release)
	m.Handle("/v1/", requestLog(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := r.Cookie(cookieName)
		if err != nil || !s.p.valid(c.Value) {
			problem(w, 401, "请先配对这台设备")
			return
		}
		api.ServeHTTP(w, r)
	})))
	return secure(m, s.public, "")
}
func (s *Server) library(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 100*time.Second)
	defer cancel()
	id := r.PathValue("sid")
	slots := s.catalogSlots
	if id != "" {
		slots = s.slots
	}
	if !waitForSlot(ctx, slots, w) {
		return
	}
	defer func() { <-slots }()
	if id != "" {
		fresh, empty := s.newSessionState(id)
		if !fresh && empty {
			sessionUnlisted(w)
			return
		}
		if !fresh {
			known, err := s.archive.HasSession(ctx, id)
			if err != nil {
				archiveProblem(w, ctx, "session_lookup", err, "会话目录读取失败")
				return
			}
			if !known {
				sessionUnlisted(w)
				return
			}
		}
		if r.Method == http.MethodPost {
			const updatesBodyLimit = 1 << 20
			var request struct{ Cursor, OutboxVersion string }
			if !readBody(w, r, &request, updatesBodyLimit) {
				return
			}
			batch := history.Batch{Reset: true, Changes: []history.Change{}}
			if !empty {
				var err error
				batch, err = s.archive.Follow(ctx, id, request.Cursor)
				// A read cursor can include many child sessions. Leave room
				// for the envelope and queue version on the next request.
				if err == nil && len(batch.Cursor) > updatesBodyLimit-1024 {
					err = history.ErrHistoryLimit
				}
				if err != nil {
					archiveProblem(w, ctx, "history_sync", err, "消息同步失败")
					return
				}
			}
			// A device may have been revoked while the adapter was reading.
			device, _ := r.Cookie(cookieName)
			d, valid := s.p.device(device.Value)
			if !valid {
				problem(w, 401, "请重新配对这台设备")
				return
			}
			state, ok := s.readWriterState(w, r, d, request.OutboxVersion)
			if !ok {
				return
			}
			send(w, 200, struct {
				history.Batch
				Writer writerStatus `json:"writer"`
			}{batch, state})
			return
		}
		msgs, err := s.archive.Read(ctx, id)
		if err != nil {
			archiveProblem(w, ctx, "history_read", err, "历史读取失败或超出读取上限")
			return
		}
		send(w, 200, msgs)
		return
	}
	var cat *history.Catalog
	var err error
	if dual, ok := s.archive.(*history.Agents); ok && r.URL.Path == "/v1/conversations" {
		cat, err = dual.DisplayCatalog(ctx)
	} else if ok && r.PathValue("id") != "" {
		cat, err = dual.ProjectCatalog(ctx, r.PathValue("id"))
	} else {
		cat, err = s.archive.Catalog(ctx)
	}
	if err != nil {
		archiveProblem(w, ctx, "catalog", err, "项目读取失败，请检查本机适配器和登录状态")
		return
	}
	if r.URL.Path == "/v1/conversations" {
		rows := make([]history.Session, 0, len(cat.Sessions))
		for _, row := range cat.Sessions {
			rows = append(rows, row)
		}
		listed, removed := s.projects.SplitByVisibility(cat.Projects)
		index := map[string]any{"projects": listed, "removedProjects": removed, "sessions": s.includeNewRows(rows, "", cat)}
		if len(cat.UnavailableAgents) > 0 {
			index["unavailableAgents"] = cat.UnavailableAgents
		}
		send(w, 200, index)
		return
	}
	if id := r.PathValue("id"); id != "" {
		// This endpoint returns a bare array and cannot flag a partial listing.
		agent := "Codex"
		if strings.HasPrefix(id, "agy-") {
			agent = "Antigravity"
		}
		if slices.Contains(cat.UnavailableAgents, agent) {
			problem(w, 502, "暂时无法读取 "+agent+" 的对话列表，请稍后重试")
			return
		}
		rows := []history.Session{}
		for _, row := range cat.Sessions {
			if row.Project == id {
				rows = append(rows, row)
			}
		}
		rows = s.includeNewRows(rows, id, cat)
		if len(rows) == 0 && !slices.ContainsFunc(cat.Projects, func(p history.Project) bool { return p.ID == id }) {
			problem(w, 404, "找不到该项目")
			return
		}
		sort.Slice(rows, func(i, j int) bool {
			if rows[i].Updated == rows[j].Updated {
				return rows[i].ID < rows[j].ID
			}
			return strings.Compare(rows[i].Updated, rows[j].Updated) > 0
		})
		send(w, 200, rows)
		return
	}
	listed, _ := s.projects.SplitByVisibility(cat.Projects)
	send(w, 200, listed)
}
