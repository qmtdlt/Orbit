// Orbit Core exposes the mobile reader through Tailscale Serve and a LAN TLS API.
// A separate loopback-only listener hosts the PC pairing controls.
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/core"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

func antigravityPath(option string) (string, error) {
	if option == "off" || option == "" {
		return "", nil
	}
	if option != "auto" {
		return exec.LookPath(option)
	}

	candidates := []string{"agy"}
	// A terminal opened before installation can keep its old PATH across Core restarts.
	if runtime.GOOS == "windows" {
		if local := os.Getenv("LOCALAPPDATA"); filepath.IsAbs(local) {
			candidates = append(candidates, filepath.Join(local, "agy", "bin", "agy.exe"))
		}
	}
	if home, err := os.UserHomeDir(); err == nil && filepath.IsAbs(home) {
		candidates = append(candidates, filepath.Join(home, ".local", "bin", "agy"))
	}
	for _, candidate := range candidates {
		if path, err := exec.LookPath(candidate); err == nil {
			return path, nil
		}
	}
	return "", nil
}

// The file may be a private symlink to an existing credential. Never source
// it as shell code or pass an organization credential into a child process.
func usageKey(path string) string {
	key := os.Getenv("OPENAI_ADMIN_KEY")
	if err := os.Unsetenv("OPENAI_ADMIN_KEY"); err != nil {
		log.Fatal("failed to isolate the usage credential")
	}
	if key == "" {
		f, err := os.Open(path)
		if os.IsNotExist(err) {
			return ""
		}
		if err != nil {
			log.Print("Orbit Core: cannot read usage credential")
			return ""
		}
		defer f.Close()
		info, err := f.Stat()
		if err != nil || !info.Mode().IsRegular() || (runtime.GOOS != "windows" && info.Mode().Perm()&0077 != 0) {
			log.Print("Orbit Core: usage credential file must be private")
			return ""
		}
		data, err := io.ReadAll(io.LimitReader(f, 4097))
		if err != nil || len(data) > 4096 {
			return ""
		}
		var ok bool
		key, ok = strings.CutPrefix(strings.TrimSpace(string(data)), "OPENAI_ADMIN_KEY=")
		if !ok {
			log.Print("Orbit Core: expected OPENAI_ADMIN_KEY in usage credential file")
			return ""
		}
	}
	key = strings.TrimSpace(key)
	if !strings.HasPrefix(key, "sk-admin-") || strings.ContainsAny(key, " \r\n\t") {
		log.Print("Orbit Core: invalid usage credential format")
		return ""
	}
	return key
}

func main() {
	dir, err := os.UserConfigDir()
	if err != nil {
		log.Fatal(err)
	}
	public := flag.String("public", "", "tailnet HTTPS origin exposed by Tailscale Serve")
	port := flag.Int("port", 47821, "loopback mobile backend port")
	lanPort := flag.Int("lan-port", 47823, "private LAN HTTPS port (0 disables LAN and Bonjour)")
	admin := flag.Int("admin-port", 47822, "separate PC-only pairing port")
	state := flag.String("state", filepath.Join(dir, "Orbit", "paired-devices.json"), "paired device store")
	agy := flag.String("antigravity", "auto", "agy executable path, auto to discover, or off")
	managed := flag.Bool("managed", false, "report readiness to launcher and exit on stdin EOF")
	flag.Parse()
	if flag.NArg() == 0 {
		log.Fatal("supply the ACP adapter executable and arguments after --")
	}
	adminKey := usageKey(filepath.Join(filepath.Dir(*state), "openai-usage.env"))
	host := fmt.Sprintf("127.0.0.1:%d", *admin)
	primary := &history.Reader{Command: flag.Args()}
	var archive core.Archive = primary
	path, err := antigravityPath(*agy)
	if err != nil {
		log.Fatal(err)
	}
	if path != "" {
		archive = history.NewAgents(primary, path)
		log.Printf("Orbit Core: Antigravity ACP enabled (%s)", path)
	} else if *agy == "auto" {
		log.Print("Orbit Core: agy not found, Antigravity disabled")
	}
	s, err := core.New(archive, *state, *public, host)
	if err != nil {
		log.Fatal(err)
	}
	if *managed {
		go func() {
			decoder := json.NewDecoder(os.Stdin)
			for {
				var notice core.LauncherNotice
				if decoder.Decode(&notice) != nil {
					os.Exit(0)
				}
				s.SetLauncherNotice(notice)
			}
		}()
	}
	if adminKey != "" {
		s.EnableAPIUsage(adminKey)
		log.Print("Orbit Core: OpenAI usage reporting configured")
	}
	// Only Core should receive this credential. In particular, neither ACP
	// adapters nor their shells should inherit it or switch to API billing.
	if key := os.Getenv("OPENAI_API_KEY"); key != "" {
		if err := os.Unsetenv("OPENAI_API_KEY"); err != nil {
			log.Fatal("failed to isolate the speech credential")
		}
		s.EnableSpeech(key)
		log.Print("Orbit Core: OpenAI transcription configured, reply speech enabled")
	}
	user, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", *port))
	if err != nil {
		log.Fatal(err)
	}
	defer user.Close()
	pc, err := net.Listen("tcp4", host)
	if err != nil {
		log.Fatal(err)
	}
	defer pc.Close()
	if *lanPort != 0 {
		go s.ServeLAN(*lanPort)
	}
	serve := func(l net.Listener, h http.Handler) error {
		return (&http.Server{Handler: h, ReadTimeout: 15 * time.Second, WriteTimeout: 120 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 16 << 10}).Serve(l)
	}
	log.Printf("Orbit Core: device manager http://%s/ ; mobile %s/", host, *public)
	go func() { log.Fatal(serve(pc, s.Admin())) }()
	if *managed {
		fmt.Println("orbit-ready")
	}
	log.Fatal(serve(user, s.Public()))
}
