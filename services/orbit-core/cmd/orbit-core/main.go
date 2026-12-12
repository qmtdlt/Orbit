// Orbit Core exposes the mobile reader through a loopback Tailscale Serve backend.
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
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/core"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

func main() {
	dir, err := os.UserConfigDir()
	if err != nil {
		log.Fatal(err)
	}
	public := flag.String("public", "", "tailnet HTTPS origin exposed by Tailscale Serve")
	port := flag.Int("port", 47821, "loopback mobile backend port")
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
	if *agy != "off" {
		path := *agy
		if path == "auto" {
			path, _ = exec.LookPath("agy")
			if path == "" {
				home, _ := os.UserHomeDir()
				path, _ = exec.LookPath(filepath.Join(home, ".local", "bin", "agy"))
			}
		}
		if path != "" {
			resolved, err := exec.LookPath(path)
			if err != nil {
				log.Fatal(err)
			}
			archive = history.NewAgents(primary, resolved)
			log.Print("Orbit Core: Antigravity ACP enabled")
		}
	}
	s, err := core.New(archive, *state, *public, host)
	if err != nil {
		log.Fatal(err)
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
	serve := func(l net.Listener, h http.Handler) error {
		return (&http.Server{Handler: h, ReadTimeout: 15 * time.Second, WriteTimeout: 120 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 16 << 10}).Serve(l)
	}
	log.Printf("Orbit Core: device manager http://%s/ ; mobile %s/", host, *public)
	go func() { log.Fatal(serve(pc, s.Admin())) }()
	log.Fatal(serve(user, s.Public()))
}
