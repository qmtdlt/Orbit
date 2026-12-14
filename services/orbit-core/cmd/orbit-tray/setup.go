//go:build (darwin || windows) && cgo

package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"net"
	"net/http"
	"strings"
	"time"
)

// Keep the administrative URL useful even before Tailscale starts at login.
// No pairing tokens or user data are served until Core can form a real HTTPS URL.
func waitForTailnet(ctx context.Context) (string, string, error) {
	var setup *http.Server
	defer func() {
		if setup != nil {
			ready.Store(false)
			setup.Close()
		}
	}()
	for {
		ts, _ := tools()
		message := "请先安装 Tailscale，在本机登录并连接。"
		if ts != "" {
			var st struct {
				BackendState string
				Self         struct{ DNSName string }
			}
			data, err := query(ctx, ts, "status", "--json")
			if err == nil && json.Unmarshal(data, &st) == nil && st.BackendState == "Running" {
				if host := strings.TrimSuffix(st.Self.DNSName, "."); host != "" {
					return ts, host, nil
				}
			}
			message = "等待 Tailscale 连接，请检查登录状态和 MagicDNS。"
		}
		if ctx.Err() != nil {
			return "", "", ctx.Err()
		}
		status.Store(message)
		if setup == nil {
			listener, err := net.Listen("tcp4", "127.0.0.1:47822")
			if err != nil {
				return "", "", errors.New("端口 47822 已占用，请先退出原有 Core")
			}
			setup = &http.Server{Handler: http.HandlerFunc(setupPage), ReadHeaderTimeout: 5 * time.Second, WriteTimeout: 5 * time.Second}
			go setup.Serve(listener)
			pageReady()
		}
		select {
		case <-ctx.Done():
			return "", "", ctx.Err()
		case <-time.After(5 * time.Second):
		}
	}
}

func setupPage(w http.ResponseWriter, r *http.Request) {
	if r.Host != "127.0.0.1:47822" || r.URL.Path != "/" || r.Method != "GET" {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'")
	fmt.Fprintf(w, `<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="refresh" content="6"><title>连接准备 · Orbit Core</title>
<style>body{color-scheme:light dark;background:Canvas;color:CanvasText;font:16px/1.7 system-ui;max-width:32em;margin:15vh auto;padding:24px}h1{font-size:25px}small{opacity:.7}a{color:LinkText}</style>
<small>Orbit Core</small><h1>连接这台电脑</h1><p>%s</p>
<p>第一次配对时，手机和电脑需要加入同一个 Tailscale 网络。连接成功后，这里会自动显示设备管理页面。</p>
<a href="https://tailscale.com/download" target="_blank" rel="noopener noreferrer">下载 Tailscale ↗</a></html>`, html.EscapeString(status.Load().(string)))
}
