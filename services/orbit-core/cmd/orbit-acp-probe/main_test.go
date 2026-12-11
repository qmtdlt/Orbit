package main

import (
	"bufio"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

func TestLocalDirectory(t *testing.T) {
	for _, path := range []string{"/tmp/project", "relative", "/A:relative", `\\server\share`} {
		if got := localDirectory(path); got != path {
			t.Fatalf("changed %q to %q", path, got)
		}
	}
	want := "/C:/work/project"
	if runtime.GOOS == "windows" {
		want = filepath.FromSlash("C:/work/project")
	}
	if got := localDirectory("/C:/work/project"); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// A fresh stdio peer for each case exercises real framing, capability negotiation,
// pagination and cross-session replay without depending on local agent history.
func TestStdioProbe(t *testing.T) {
	for _, mode := range []string{"v1", "v2", "no-list", "repeat-cursor"} {
		t.Run(mode, func(t *testing.T) {
			t.Setenv("ORBIT_TEST_PEER", mode)
			t.Setenv("ORBIT_TEST_CWD", t.TempDir())
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			c, err := acp.Start(ctx, []string{os.Args[0], "-test.run=^TestPeer$"})
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			o := options{version: 2}
			if mode != "no-list" {
				o.restoreKey = key("target")
			}
			r := report{}
			err = run(c, o, &r)
			switch mode {
			case "no-list":
				if err != nil || r.Discovery != "not_advertised" {
					t.Fatalf("%+v %v", r, err)
				}
			case "repeat-cursor":
				if err == nil || r.Restore == "accepted" {
					t.Fatalf("%+v %v", r, err)
				}
			default:
				if err != nil || r.Restore != "accepted" || r.Pages != 2 || r.Sessions != 1 || r.Messages != 1 || r.ReplayComplete != (mode == "v2") {
					t.Fatalf("%+v %v", r, err)
				}
			}
		})
	}
}

func TestPeer(t *testing.T) {
	mode := os.Getenv("ORBIT_TEST_PEER")
	if mode == "" {
		return
	}
	input := bufio.NewScanner(os.Stdin)
	output := json.NewEncoder(os.Stdout)
	for input.Scan() {
		var req struct {
			ID     int
			Method string
			Params map[string]any
		}
		if json.Unmarshal(input.Bytes(), &req) != nil {
			os.Exit(2)
		}
		result := map[string]any{}
		switch req.Method {
		case "initialize":
			result["protocolVersion"] = 1
			if mode == "v2" {
				result["protocolVersion"] = 2
				result["capabilities"] = map[string]any{"session": map[string]any{}}
			} else if mode != "no-list" {
				result["agentCapabilities"] = map[string]any{"loadSession": true, "sessionCapabilities": map[string]any{"list": map[string]any{}}}
			}
		case "session/list":
			if mode == "no-list" {
				os.Exit(3)
			}
			result["sessions"] = []session{{ID: "target", Cwd: os.Getenv("ORBIT_TEST_CWD")}}
			if _, ok := req.Params["cursor"]; !ok || mode == "repeat-cursor" {
				result["nextCursor"] = ""
			}
		case "session/load", "session/resume":
			if req.Params["sessionId"] != "target" || req.Params["cwd"] != os.Getenv("ORBIT_TEST_CWD") {
				os.Exit(4)
			}
			replay, hasReplay := req.Params["replayFrom"].(map[string]any)
			if mode == "v2" && (req.Method != "session/resume" || replay["type"] != "start") {
				os.Exit(5)
			}
			if mode == "v1" && (req.Method != "session/load" || hasReplay) {
				os.Exit(6)
			}
			notify := func(id, kind string) {
				output.Encode(map[string]any{"jsonrpc": "2.0", "method": "session/update", "params": map[string]any{"sessionId": id, "update": map[string]string{"sessionUpdate": kind}}})
			}
			notify("other", "agent_message_chunk")
			notify("target", "user_message_chunk")
			if mode == "v2" {
				notify("target", "replay_complete")
			}
		default:
			os.Exit(7)
		}
		output.Encode(map[string]any{"jsonrpc": "2.0", "id": req.ID, "result": result})
	}
	os.Exit(0)
}
