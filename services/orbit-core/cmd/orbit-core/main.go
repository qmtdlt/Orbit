// Orbit Core exposes the mobile reader through Tailscale Serve and a LAN TLS API.
// A separate loopback-only listener hosts the PC pairing controls.
package main

import (
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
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
	flag.Parse()
	if flag.NArg() == 0 {
		log.Fatal("supply the ACP adapter executable and arguments after --")
	}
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
	// Only Core should receive this credential. In particular, neither ACP
	// adapters nor their shells should inherit it or switch to API billing.
	if key := os.Getenv("OPENAI_API_KEY"); key != "" {
		if err := os.Unsetenv("OPENAI_API_KEY"); err != nil {
			log.Fatal("failed to isolate the transcription credential")
		}
		s.EnableTranscription(key)
		log.Print("Orbit Core: OpenAI transcription configured")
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
	log.Fatal(serve(user, s.Public()))
}
