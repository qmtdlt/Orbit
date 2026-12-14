//go:build (darwin || windows) && cgo

// Orbit Core's installed per-user launcher. The CLI remains independently usable.
package main

/*
#cgo darwin LDFLAGS: -framework AppKit -framework ServiceManagement
#cgo windows LDFLAGS: -lshell32 -ladvapi32 -luser32
#include <stdlib.h>
void runTray(void);
*/
import "C"

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync/atomic"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/background"
)

const backend = "http://127.0.0.1:47821"

var status atomic.Value
var restart = make(chan struct{}, 1)
var reveal atomic.Bool
var first bool
var root, marker string
var cancel context.CancelFunc
var stopped = make(chan struct{})

func init() { runtime.LockOSThread() }

//export trayStart
func trayStart() {
	ctx, stop := context.WithCancel(context.Background())
	cancel = stop
	go supervise(ctx)
}

//export trayStatus
func trayStatus() *C.char { return C.CString(status.Load().(string)) }

//export trayRestart
func trayRestart() {
	select {
	case restart <- struct{}{}:
	default:
	}
}

//export trayOpen
func trayOpen() { reveal.Store(true) }

//export trayTick
func trayTick() C.int {
	if !reveal.Swap(false) {
		return 0
	}
	if !ready.Load() {
		return -1
	}
	return 1
}

//export trayStop
func trayStop() {
	if cancel == nil {
		return
	}
	cancel()
	select {
	case <-stopped:
	case <-time.After(4 * time.Second):
	}
}

var ready atomic.Bool

func main() {
	exe, err := os.Executable()
	if err != nil {
		log.Fatal(err)
	}
	root = filepath.Dir(exe)
	if home, e := os.UserHomeDir(); e == nil {
		_ = os.Chdir(home)
	}
	cfg, err := os.UserConfigDir()
	if err != nil {
		log.Fatal(err)
	}
	cfg = filepath.Join(cfg, "Orbit")
	if err := os.MkdirAll(cfg, 0700); err != nil {
		log.Fatal(err)
	}
	marker = filepath.Join(cfg, "tray-opened")
	_, err = os.Stat(marker)
	first = os.IsNotExist(err)
	if f, err := os.OpenFile(filepath.Join(cfg, "launcher.log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600); err == nil {
		defer f.Close()
		log.SetOutput(f)
	}
	status.Store("正在启动 Orbit Core…")
	C.runTray()
	trayStop()
}

func command(ctx context.Context, path string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, path, args...)
	background.Hide(cmd)
	// Only the Core child receives optional API credentials.
	for _, entry := range os.Environ() {
		key, _, _ := strings.Cut(entry, "=")
		if !strings.EqualFold(key, "OPENAI_API_KEY") && !strings.EqualFold(key, "OPENAI_ADMIN_KEY") {
			cmd.Env = append(cmd.Env, entry)
		}
	}
	cmd.WaitDelay = time.Second
	return cmd
}

func pageReady() {
	ready.Store(true)
	if first {
		reveal.Store(true)
		first = false
		_ = os.WriteFile(marker, []byte("1"), 0600)
	}
}

func find(name string, extra ...string) string {
	for _, path := range extra {
		if filepath.IsAbs(path) {
			if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
				return path
			}
		}
	}
	path, _ := exec.LookPath(name)
	return path
}

func tools() (string, string) {
	home, _ := os.UserHomeDir()
	if runtime.GOOS == "darwin" {
		return find("tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"),
			find("codex", os.Getenv("CODEX_PATH"), "/Applications/Codex.app/Contents/Resources/codex",
				filepath.Join(home, "Applications/Codex.app/Contents/Resources/codex"))
	}
	bin := filepath.Join(os.Getenv("LOCALAPPDATA"), "OpenAI", "Codex", "bin")
	var latest string
	var modified time.Time
	paths, _ := filepath.Glob(filepath.Join(bin, "*", "codex.exe"))
	for _, p := range paths {
		if info, e := os.Stat(p); e == nil && info.ModTime().After(modified) {
			latest, modified = p, info.ModTime()
		}
	}
	npm := filepath.Join(os.Getenv("APPDATA"), "npm", "node_modules", "@openai", "codex")
	vendor := filepath.Join("vendor", "x86_64-pc-windows-msvc", "codex", "codex.exe")
	return find("tailscale.exe", filepath.Join(os.Getenv("ProgramFiles"), "Tailscale", "tailscale.exe")),
		find("codex.exe", os.Getenv("CODEX_PATH"), latest, filepath.Join(bin, "codex.exe"),
			filepath.Join(npm, "node_modules", "@openai", "codex-win32-x64", vendor), filepath.Join(npm, vendor))
}

func supervise(ctx context.Context) {
	defer close(stopped)
	home, _ := os.UserHomeDir()
	if runtime.GOOS == "darwin" {
		os.Setenv("PATH", "/opt/homebrew/bin:/usr/local/bin:"+filepath.Join(home, ".local/bin")+":"+os.Getenv("PATH"))
	}
	notified := false
	for ctx.Err() == nil {
		status.Store("正在启动 Orbit Core…")
		cycle, stop := context.WithCancel(ctx)
		done := make(chan error, 1)
		go func() { done <- session(cycle) }()
		select {
		case <-ctx.Done():
			stop()
			<-done
			return
		case <-restart:
			stop()
			<-done
			continue
		case err := <-done:
			stop()
			status.Store(err.Error())
			log.Print(err)
			if first && !notified {
				notified = true
				reveal.Store(true)
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-restart:
		case <-time.After(20 * time.Second):
		}
	}
}

func query(ctx context.Context, ts string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	return command(ctx, ts, args...).Output()
}

func session(ctx context.Context) error {
	ts, host, err := waitForTailnet(ctx)
	if err != nil {
		return err
	}
	_, codex := tools()
	origin := "https://" + host + ":8443"
	suffix, resources := "", filepath.Join(root, "..", "Resources")
	if runtime.GOOS == "windows" {
		suffix, resources = ".exe", root
	}
	// Preflight both ports, but only trust the readiness pipe from our own process.
	for _, port := range []string{"47821", "47822"} {
		l, err := net.Listen("tcp4", "127.0.0.1:"+port)
		if err != nil {
			return fmt.Errorf("端口 %s 已占用，请先退出原有 Core", port)
		}
		l.Close()
	}
	core := command(ctx, filepath.Join(root, "orbit-core"+suffix), "-managed", "-public", origin, "--",
		filepath.Join(root, "node"+suffix), filepath.Join(resources, "codex-acp.mjs"))
	core.Env = os.Environ()
	if codex != "" {
		core.Env = append(core.Env, "CODEX_PATH="+codex)
	}
	core.Stderr = log.Writer()
	pipe, err := core.StdinPipe()
	if err != nil {
		return errors.New("无法连接 Core")
	}
	defer pipe.Close()
	stdout, err := core.StdoutPipe()
	if err != nil || core.Start() != nil {
		return errors.New("无法启动 Core，请检查安装文件")
	}
	done := make(chan struct{})
	initialized := make(chan struct{}, 1)
	go func() {
		reader := bufio.NewReader(stdout)
		if line, _ := reader.ReadString('\n'); strings.TrimSpace(line) == "orbit-ready" {
			initialized <- struct{}{}
		}
		io.Copy(io.Discard, reader)
		core.Wait()
		close(done)
	}()
	defer func() { ready.Store(false); pipe.Close(); <-done }()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-done:
		return errors.New("Core 启动失败，请检查 launcher.log")
	case <-initialized:
	}
	status.Store("管理页已就绪，正在连接 Tailscale…")
	pageReady()
	return monitor(ctx, ts, host, codex, done, pipe)
}
