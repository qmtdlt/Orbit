// Orbit ACP Probe discovers existing ACP sessions and optionally reopens one.
package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

type features struct {
	Protocol      int    `json:"protocol"`
	List          bool   `json:"list"`
	RestoreMethod string `json:"restoreMethod,omitempty"`
}

func object(raw json.RawMessage) bool { return len(raw) > 0 && raw[0] == '{' }

func initialize(c *acp.Client, version int) (features, error) {
	info := map[string]string{"name": "orbit-acp-probe", "version": "0.1.0"}
	params := map[string]any{"protocolVersion": version}
	if version == 1 {
		params["clientInfo"] = info
		params["clientCapabilities"] = map[string]any{}
	} else {
		params["info"] = info
		params["capabilities"] = map[string]any{}
	}
	var res struct {
		Protocol     int `json:"protocolVersion"`
		Capabilities struct {
			Session json.RawMessage `json:"session"`
		} `json:"capabilities"`
		AgentCapabilities struct {
			Load    bool                                   `json:"loadSession"`
			Session struct{ List, Resume json.RawMessage } `json:"sessionCapabilities"`
		} `json:"agentCapabilities"`
	}
	if err := c.Call("initialize", params, &res, nil); err != nil {
		return features{}, err
	}
	f := features{Protocol: res.Protocol}
	switch {
	case res.Protocol == 1:
		f.List = object(res.AgentCapabilities.Session.List)
		if res.AgentCapabilities.Load {
			f.RestoreMethod = "session/load"
		} else if object(res.AgentCapabilities.Session.Resume) {
			f.RestoreMethod = "session/resume"
		}
	case res.Protocol == 2 && version == 2:
		f.List = object(res.Capabilities.Session)
		if f.List {
			f.RestoreMethod = "session/resume"
		}
	default:
		return f, errors.New("unsupported negotiated protocol")
	}
	return f, nil
}

type session struct {
	ID      string `json:"sessionId"`
	Cwd     string `json:"cwd"`
	Updated string `json:"updatedAt"`
}

func key(id string) string {
	sum := sha256.Sum256([]byte(id))
	return fmt.Sprintf("%x", sum[:8])
}

type candidate struct {
	Key             string `json:"key"`
	Updated         string `json:"updatedAt,omitempty"`
	DirectoryExists bool   `json:"directoryExists"`
}
type report struct {
	Features       features    `json:"features"`
	Discovery      string      `json:"discovery"`
	Pages          int         `json:"pages"`
	Sessions       int         `json:"uniqueSessions"`
	Candidates     []candidate `json:"candidates,omitempty"`
	Restore        string      `json:"restore"`
	Updates        int         `json:"targetUpdates"`
	Messages       int         `json:"targetMessageUpdates"`
	ReplayComplete bool        `json:"replayComplete"`
}

func discover(c *acp.Client, cwd string, r *report) (map[string]session, error) {
	byID := map[string]session{}
	seen := map[string]bool{}
	params := map[string]any{}
	if cwd != "" {
		params["cwd"] = cwd
	}
	for {
		var page struct {
			Sessions []session `json:"sessions"`
			Next     *string   `json:"nextCursor"`
		}
		if err := c.Call("session/list", params, &page, nil); err != nil {
			return nil, err
		}
		if page.Sessions == nil {
			return nil, errors.New("session/list missing sessions")
		}
		r.Pages++
		for _, s := range page.Sessions {
			if s.ID == "" {
				return nil, errors.New("list entry missing sessionId")
			}
			s.Cwd = localDirectory(s.Cwd)
			byID[s.ID] = s
		}
		r.Sessions = len(byID)
		if page.Next == nil {
			break
		}
		if seen[*page.Next] {
			return nil, errors.New("repeated pagination cursor")
		}
		seen[*page.Next] = true
		params["cursor"] = *page.Next
	}
	return byID, nil
}

// agy on Windows lists drive paths as /C:/project. Only strip the extra
// slash from a drive-rooted path; relative, UNC and Unix paths keep their meaning.
func localDirectory(dir string) string {
	if runtime.GOOS == "windows" && len(dir) >= 4 && dir[0] == '/' && dir[2] == ':' &&
		(dir[3] == '/' || dir[3] == '\\') && (dir[1] >= 'A' && dir[1] <= 'Z' || dir[1] >= 'a' && dir[1] <= 'z') {
		return filepath.FromSlash(dir[1:])
	}
	return dir
}

func dirExists(dir string) bool {
	if !filepath.IsAbs(dir) {
		return false
	}
	st, err := os.Stat(dir)
	return err == nil && st.IsDir()
}

func restore(c *acp.Client, s session, r *report) error {
	if r.Features.RestoreMethod == "" {
		return errors.New("restore not advertised")
	}
	if !dirExists(s.Cwd) {
		return errors.New("original working directory unavailable")
	}
	params := map[string]any{"sessionId": s.ID, "cwd": s.Cwd, "mcpServers": []any{}}
	if r.Features.Protocol == 2 {
		params["replayFrom"] = map[string]string{"type": "start"}
	}
	observe := func(method string, raw json.RawMessage) {
		if method != "session/update" {
			return
		}
		var update struct {
			ID     string `json:"sessionId"`
			Update struct {
				Kind string `json:"sessionUpdate"`
			} `json:"update"`
		}
		if json.Unmarshal(raw, &update) != nil || update.ID != s.ID {
			return
		}
		r.Updates++
		switch update.Update.Kind {
		case "user_message_chunk", "agent_message_chunk", "session_message":
			r.Messages++
		case "replay_complete":
			r.ReplayComplete = true
		}
	}
	var result struct {
		ID *string `json:"sessionId"`
	}
	if err := c.Call(r.Features.RestoreMethod, params, &result, observe); err != nil {
		return err
	}
	if result.ID != nil && *result.ID != s.ID {
		return errors.New("restore returned a different session id")
	}
	r.Restore = "accepted"
	return nil
}

type options struct {
	version                  int
	cwd, restoreKey, knownID string
	candidates               bool
}

func run(c *acp.Client, o options, r *report) error {
	f, err := initialize(c, o.version)
	if err != nil {
		return fmt.Errorf("initialize: %w", err)
	}
	r.Features = f
	if o.knownID != "" {
		r.Restore = "attempted"
		return restore(c, session{ID: o.knownID, Cwd: o.cwd}, r)
	}
	if !f.List {
		r.Discovery = "not_advertised"
		if o.restoreKey != "" {
			return errors.New("discovery required for candidate lookup")
		}
		return nil
	}
	r.Discovery = "attempted"
	sessions, err := discover(c, o.cwd, r)
	if err != nil {
		return fmt.Errorf("session/list: %w", err)
	}
	r.Discovery = "completed"
	var selected *session
	for _, s := range sessions {
		k := key(s.ID)
		if o.candidates {
			updated, _ := time.Parse(time.RFC3339Nano, s.Updated)
			item := candidate{Key: k, DirectoryExists: dirExists(s.Cwd)}
			if !updated.IsZero() {
				item.Updated = updated.UTC().Format(time.RFC3339)
			}
			r.Candidates = append(r.Candidates, item)
		}
		if k == o.restoreKey {
			if selected != nil {
				return errors.New("ambiguous candidate key")
			}
			copy := s
			selected = &copy
		}
	}
	sort.Slice(r.Candidates, func(i, j int) bool { return r.Candidates[i].Key < r.Candidates[j].Key })
	if o.restoreKey == "" {
		return nil
	}
	if selected == nil {
		return errors.New("candidate missing from current listing")
	}
	r.Restore = "attempted"
	return restore(c, *selected, r)
}

func main() {
	var o options
	var known bool
	flag.IntVar(&o.version, "protocol", 2, "highest ACP major to request (1 or 2)")
	flag.StringVar(&o.cwd, "cwd", "", "filter by original project directory")
	flag.BoolVar(&o.candidates, "candidates", false, "include local selection keys, timestamps and directory availability")
	flag.Func("restore", "restore one explicitly selected candidate key", func(value string) error {
		o.restoreKey = strings.TrimSpace(value)
		if o.restoreKey == "" {
			return errors.New("copy a key from the -candidates list")
		}
		return nil
	})
	flag.BoolVar(&known, "known-id", false, "use ORBIT_SESSION_ID and -cwd directly, skipping discovery")
	timeout := flag.Duration("timeout", 90*time.Second, "deadline for the complete run")
	flag.Usage = func() {
		fmt.Fprintln(os.Stderr, "orbit-acp-probe [flags] -- executable [args...]")
		flag.PrintDefaults()
	}
	flag.Parse()
	if known {
		o.knownID = os.Getenv("ORBIT_SESSION_ID")
	}
	if flag.NArg() == 0 || *timeout <= 0 || (o.version != 1 && o.version != 2) || (known && (o.knownID == "" || o.cwd == "" || o.restoreKey != "")) {
		flag.Usage()
		os.Exit(2)
	}
	if o.cwd != "" {
		abs, err := filepath.Abs(o.cwd)
		if err != nil {
			fmt.Fprintln(os.Stderr, "invalid project directory")
			os.Exit(2)
		}
		o.cwd = abs
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	ctx, cancel := context.WithTimeout(ctx, *timeout)
	defer cancel()
	r := report{Discovery: "not_attempted", Restore: "not_attempted"}
	c, err := acp.Start(ctx, flag.Args())
	if err == nil {
		err = run(c, o, &r)
		c.Close()
	} else {
		err = errors.New("could not start agent executable")
	}
	json.NewEncoder(os.Stdout).Encode(r)
	if ctx.Err() != nil {
		err = ctx.Err()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
