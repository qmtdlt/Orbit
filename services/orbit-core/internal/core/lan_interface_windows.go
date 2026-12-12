package core

import (
	"net"

	"golang.org/x/sys/windows"
)

// The interface's display name can be localized or user-defined. Ask Windows
// for the HardwareInterface bit to exclude software bridges and VPN adapters.
func physicalLAN(iface net.Interface) bool {
	row := windows.MibIfRow2{InterfaceIndex: uint32(iface.Index)}
	return windows.GetIfEntry2Ex(windows.MibIfEntryNormalWithoutStatistics, &row) == nil &&
		row.InterfaceAndOperStatusFlags&1 != 0 &&
		(row.Type == windows.IF_TYPE_ETHERNET_CSMACD || row.Type == windows.IF_TYPE_IEEE80211)
}
