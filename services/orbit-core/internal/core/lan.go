package core

import (
	"crypto/tls"
	"errors"
	"log"
	"net"
	"net/http"
	"net/netip"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/libp2p/zeroconf/v2"
)

// Only the approved pairing response and authenticated host API carry this.
type lanInfo struct{ pin, port, addresses string }

func (s *Server) addLANInfo(info map[string]string) {
	if lan := s.lan.Load(); lan != nil {
		info["lanKey"] = lan.pin
		info["lanPort"] = lan.port
		info["lanAddresses"] = lan.addresses
	}
}

// Preserve the address bits as well as the netmask. A DHCP lease or subnet
// change invalidates that listener without interrupting other interfaces.
type lanBinding struct {
	index int
	local netip.Prefix
}

func lanBindings() (map[lanBinding]net.Interface, error) {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	found := make(map[lanBinding]net.Interface)
	for _, iface := range ifaces {
		const required = net.FlagUp | net.FlagRunning | net.FlagBroadcast | net.FlagMulticast
		if iface.Flags&required != required || iface.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 || !physicalLAN(iface) {
			continue
		}
		addresses, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, address := range addresses {
			prefix, err := netip.ParsePrefix(address.String())
			if err == nil && prefix.Addr().Is4() && prefix.Addr().IsPrivate() && prefix.Bits() > 0 && prefix.Bits() < 32 {
				found[lanBinding{iface.Index, prefix}] = iface
				break // one advertisement per interface
			}
		}
	}
	return found, nil
}

type localListener struct {
	net.Listener
	subnet netip.Prefix
}

func (l localListener) allows(addr netip.Addr) bool {
	addr = addr.Unmap()
	return addr.IsPrivate() && l.subnet.Contains(addr)
}

// Check the actual TCP peer before the TLS handshake. Proxy headers cannot
// extend the LAN boundary to routed networks.
func (l localListener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		if peer, ok := c.RemoteAddr().(*net.TCPAddr); ok && l.allows(peer.AddrPort().Addr()) {
			return c, nil
		}
		_ = c.Close()
	}
}

type lanEndpoint struct {
	server   *http.Server
	mdns     *zeroconf.Server
	done     chan struct{}
	renew    time.Time
	nextMDNS time.Time
}

func (id lanIdentity) listen(binding lanBinding, port int, handler http.Handler) (*lanEndpoint, error) {
	addr := binding.local.Addr()
	cert, err := id.certificate(addr)
	if err != nil {
		return nil, err
	}
	listener, err := net.Listen("tcp4", net.JoinHostPort(addr.String(), strconv.Itoa(port)))
	if err != nil {
		return nil, err
	}
	server := &http.Server{
		Handler: handler, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 15 * time.Second,
		WriteTimeout: 120 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 16 << 10,
		TLSConfig: &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{cert}},
	}
	ep := &lanEndpoint{server: server, done: make(chan struct{}), renew: time.Now().AddDate(0, 11, 0)}
	go func() {
		defer close(ep.done)
		err := server.ServeTLS(localListener{listener, binding.local}, "", "")
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Printf("Orbit LAN: HTTPS listener stopped: %v", err)
		}
	}()
	return ep, nil
}

// ServeLAN runs independently from Serve and the management UI. Failure to
// bind a particular address or join its multicast group is recoverable.
func (s *Server) ServeLAN(port int) {
	if port < 1 || port > 65535 {
		log.Printf("Orbit LAN: invalid port %d, disabled", port)
		return
	}
	id, err := loadLANIdentity(s.p.path + ".lan-key")
	if err != nil {
		log.Printf("Orbit LAN: identity unavailable, disabled: %v", err)
		return
	}
	instance := "Orbit-" + id.pin[:16]
	handler := s.mobileAPI(http.NewServeMux())
	active := make(map[lanBinding]*lanEndpoint)
	tick := time.NewTicker(5 * time.Second)
	defer tick.Stop()
	for ; ; <-tick.C {
		bindings, err := lanBindings()
		if err != nil {
			log.Printf("Orbit LAN: could not read interfaces: %v", err)
		}
		for key, ep := range active {
			if _, present := bindings[key]; present && time.Now().Before(ep.renew) {
				select {
				case <-ep.done:
				default:
					continue
				}
			}
			_ = ep.server.Close()
			if ep.mdns != nil {
				ep.mdns.Shutdown()
			}
			delete(active, key)
		}
		var addresses []string
		for key, iface := range bindings {
			ep := active[key]
			if ep == nil {
				ep, err = id.listen(key, port, handler)
				if err != nil {
					log.Printf("Orbit LAN: HTTPS unavailable on %s: %v", iface.Name, err)
					continue
				}
				active[key] = ep
				log.Printf("Orbit LAN: HTTPS active on %s, port %d", iface.Name, port)
			}
			addresses = append(addresses, key.local.Addr().String())
		}
		// Cached-address connections must not wait for Bonjour permissions.
		slices.Sort(addresses)
		s.lan.Store(&lanInfo{id.pin, strconv.Itoa(port), strings.Join(addresses, ",")})
		for key, ep := range active {
			if ep.mdns == nil && time.Now().After(ep.nextMDNS) {
				iface := bindings[key]
				ip := key.local.Addr().String()
				ep.mdns, err = zeroconf.RegisterProxy(instance, "_orbit-core._tcp", "local", port,
					instance, []string{ip}, []string{"v=1"}, []net.Interface{iface}, zeroconf.TTL(120))
				if err != nil {
					ep.nextMDNS = time.Now().Add(time.Minute)
					log.Printf("Orbit LAN: Bonjour unavailable on %s: %v", iface.Name, err)
				}
			}
		}
	}
}
