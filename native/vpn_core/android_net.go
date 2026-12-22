//go:build android

package main

import (
	"net"

	"tailscale.com/net/netmon"
)

func init() {
	netmon.RegisterInterfaceGetter(androidInterfaces)
	netmon.UpdateLastKnownDefaultRouteInterface("wlan0")
}

// androidInterfaces works around Android 11+ (API 30+) SELinux blocking
// Go's netlink RTM_GETLINK inside net.Interfaces() ("netlinkrib: permission denied").
// Userspace tsnet only needs a valid interface list to initialize; we try
// net.Interfaces() first, then fall back to the active outbound IP discovered
// via a non-transmitting UDP dial.
func androidInterfaces() ([]netmon.Interface, error) {
	if ifs, err := net.Interfaces(); err == nil && len(ifs) > 0 {
		out := make([]netmon.Interface, len(ifs))
		for i := range ifs {
			out[i].Interface = &ifs[i]
		}
		return out, nil
	}

	lo := netmon.Interface{
		Interface: &net.Interface{
			Index: 1,
			MTU:   65536,
			Name:  "lo",
			Flags: net.FlagUp | net.FlagLoopback | net.FlagRunning,
		},
		AltAddrs: []net.Addr{
			&net.IPNet{IP: net.IPv4(127, 0, 0, 1), Mask: net.CIDRMask(8, 32)},
			&net.IPNet{IP: net.IPv6loopback, Mask: net.CIDRMask(128, 128)},
		},
	}

	out := []netmon.Interface{lo}

	// Discover the active outbound IPv4 without sending any packet.
	if conn, err := net.Dial("udp4", "1.1.1.1:80"); err == nil {
		localAddr := conn.LocalAddr()
		_ = conn.Close()
		if udpAddr, ok := localAddr.(*net.UDPAddr); ok && udpAddr.IP != nil && !udpAddr.IP.IsLoopback() {
			out = append(out, netmon.Interface{
				Interface: &net.Interface{
					Index: 2,
					MTU:   1500,
					Name:  "wlan0",
					Flags: net.FlagUp | net.FlagBroadcast | net.FlagMulticast | net.FlagRunning,
				},
				AltAddrs: []net.Addr{
					&net.IPNet{IP: udpAddr.IP, Mask: net.CIDRMask(24, 32)},
				},
			})
		}
	}

	return out, nil
}
