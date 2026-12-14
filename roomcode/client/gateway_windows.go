package client

import (
	"bytes"
	"net/netip"
	"syscall"
	"unsafe"
)

// Select only the gateway whose interface owns the game's routed source.
func defaultGateway(local netip.Addr) netip.Addr {
	var size uint32
	if syscall.GetAdaptersInfo(nil, &size) != syscall.ERROR_BUFFER_OVERFLOW {
		return netip.Addr{}
	}
	buf := make([]byte, size)
	a := (*syscall.IpAdapterInfo)(unsafe.Pointer(&buf[0]))
	if syscall.GetAdaptersInfo(a, &size) != nil {
		return netip.Addr{}
	}
	for ; a != nil; a = a.Next {
		for ip := &a.IpAddressList; ip != nil; ip = ip.Next {
			if string(bytes.TrimRight(ip.IpAddress.String[:], "\x00")) == local.String() {
				gw, err := netip.ParseAddr(string(bytes.TrimRight(a.GatewayList.IpAddress.String[:], "\x00")))
				if err == nil && gw.Is4() && gw.IsGlobalUnicast() && gw != local {
					return gw
				}
			}
		}
	}
	return netip.Addr{}
}
