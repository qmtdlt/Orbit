//go:build !windows

package core

import (
	"net"
	"os"
	"runtime"
	"strconv"
	"strings"
)

func physicalLAN(iface net.Interface) bool {
	switch runtime.GOOS {
	case "darwin":
		// Infrastructure Wi-Fi and Ethernet use enN, unlike awdl, utun or bridge.
		number, ok := strings.CutPrefix(iface.Name, "en")
		_, err := strconv.ParseUint(number, 10, 32)
		return ok && err == nil
	case "linux":
		_, err := os.Stat("/sys/class/net/" + iface.Name + "/device")
		return err == nil
	}
	return false
}
