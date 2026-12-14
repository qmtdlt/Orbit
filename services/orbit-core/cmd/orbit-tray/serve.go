//go:build (darwin || windows) && cgo

package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"regexp"
	"strings"
	"time"
)

// Inspect background and foreground Serve entries. Never reset or replace a rule.
func mapping(cfg map[string]any, host string) (busy, ours bool) {
	for key, val := range cfg {
		if key == "8443" || strings.HasSuffix(key, ":8443") {
			busy = true
		}
		sub, ok := val.(map[string]any)
		if !ok {
			continue
		}
		if key == host+":8443" {
			handlers, _ := sub["Handlers"].(map[string]any)
			root, _ := handlers["/"].(map[string]any)
			if root["Proxy"] == backend {
				ours = true
			}
		}
		b, o := mapping(sub, host)
		busy, ours = busy || b, ours || o
	}
	return
}

// Only forward a Tailscale Serve enablement URL, never arbitrary CLI output.
var enableURL = regexp.MustCompile(`https://login[.]tailscale[.]com/f/[A-Za-z0-9_/?=&.%-]+`)

type serveOutput struct {
	recent string
	link   chan string
}

func (out *serveOutput) Write(data []byte) (int, error) {
	out.recent += string(data)
	if strings.ContainsAny(out.recent, "\r\n") {
		if url := enableURL.FindString(out.recent); url != "" {
			select {
			case out.link <- url:
			default:
			}
		}
		out.recent = out.recent[strings.LastIndexAny(out.recent, "\r\n")+1:]
	}
	if len(out.recent) > 4096 {
		out.recent = ""
	}
	return len(data), nil
}

func monitor(ctx context.Context, ts, host, codex string, done <-chan struct{}, pipe io.Writer) error {
	cycle, stop := context.WithCancel(ctx)
	var serveDone chan struct{}
	var link string
	var urls chan string
	encoder := json.NewEncoder(pipe)
	notify := func(message string) {
		status.Store(message)
		if message == "服务运行中" {
			message = ""
		}
		_ = encoder.Encode(map[string]string{"message": message, "url": link})
	}
	defer func() {
		stop()
		if serveDone != nil {
			<-serveDone
		}
	}()
	for {
		data, err := query(cycle, ts, "serve", "status", "--json")
		var cfg map[string]any
		delay := 15 * time.Second
		if err != nil || json.Unmarshal(data, &cfg) != nil {
			notify("Core 运行中，无法读取 Tailscale Serve")
		} else if busy, ours := mapping(cfg, host); ours {
			link = ""
			if codex == "" {
				notify("Core 运行中，未找到 Codex CLI")
			} else {
				notify("服务运行中")
			}
		} else if busy {
			notify("Core 运行中，Tailscale 8443 已被占用")
		} else if serveDone == nil {
			cmd := command(cycle, ts, "serve", "--https=8443", backend)
			urls = make(chan string, 1)
			output := &serveOutput{link: urls}
			cmd.Stdout, cmd.Stderr = output, output
			if cmd.Start() == nil {
				ch := make(chan struct{})
				serveDone = ch
				go func() { cmd.Wait(); close(ch) }()
				delay = time.Second
			}
			notify("Core 运行中，等待 Tailscale Serve 授权")
		} else {
			notify("Core 运行中，请检查 Tailscale HTTPS 和 Serve 授权")
		}
		select {
		case <-cycle.Done():
			return cycle.Err()
		case <-done:
			return errors.New("Core 已停止，稍后自动重试")
		case link = <-urls:
			notify("请在 Tailscale 中允许 Serve，再进行首次配对")
		case <-serveDone:
			serveDone = nil
			notify("Core 运行中，请检查 Tailscale Serve 授权")
			select {
			case <-cycle.Done():
				return cycle.Err()
			case <-done:
				return errors.New("Core 已停止，稍后自动重试")
			case <-time.After(20 * time.Second):
			}
		case <-time.After(delay):
		}
	}
}
