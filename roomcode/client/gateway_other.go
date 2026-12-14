//go:build !windows

package client

import "net/netip"

// The game ships on Windows. Non-Windows pathcheck still probes peer
// leases, native IPv6 and reflexive paths, without configuring a gateway.
func defaultGateway(netip.Addr) netip.Addr { return netip.Addr{} }
